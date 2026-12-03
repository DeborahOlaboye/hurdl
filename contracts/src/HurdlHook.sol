// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/base/BaseHook.sol";
import {CurrencySettler} from "@openzeppelin/uniswap-hooks/utils/CurrencySettler.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {IDepositGate} from "./interfaces/IDepositGate.sol";
import {IHurdlHook} from "./interfaces/IHurdlHook.sol";
import {AlphaLedger} from "./libraries/AlphaLedger.sol";
import {TwapOracle} from "./libraries/TwapOracle.sol";
import {Valuation} from "./libraries/Valuation.sol";

/// @title Hurdl
/// @notice A Uniswap v4 hook that runs a curated liquidity vault for one pool and pays its
/// curator only for beating HODL.
///
/// Depositors receive ERC-20 shares in a concentrated position the hook owns. A manager moves
/// the range, inside five guardrails the hook enforces on every rebalance. The manager's
/// performance fee is a share of the rise in an excess-return index, E = vault value / value
/// of the tokens depositors would hold had they never deposited, above its high-water mark.
/// A sentinel can only reduce risk, every configuration change waits behind a timelock, and
/// withdrawing never depends on the oracle, the gate, a freeze or the manager.
///
/// @dev Shares are issued and redeemed pro rata against the position's liquidity and the
/// vault's idle balances, so no price, spot or reference, enters share accounting. Prices enter
/// in exactly two places: the alpha ledger and the guardrails. Both use the hook's own TWAP.
contract HurdlHook is BaseHook, IUnlockCallback, IHurdlHook, ERC20, Ownable2Step, ReentrancyGuardTransient {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;
    using CurrencySettler for Currency;
    using SafeERC20 for IERC20;
    using SafeCast for uint256;
    using SafeCast for int256;
    using TwapOracle for TwapOracle.State;

    // ---------------------------------------------------------------------------------------
    // Types
    // ---------------------------------------------------------------------------------------

    /// @notice Everything a curator's mandate is made of. Changes wait behind the timelock.
    struct Config {
        /// Moves the range and receives performance-fee shares.
        address manager;
        /// May pull liquidity out and freeze the manager; may veto queued changes.
        address sentinel;
        /// Optional allowlist for deposits and share transfers. Zero disables it.
        address depositGate;
        /// Share of excess return paid to the manager, in basis points.
        uint16 performanceFeeBps;
        /// Rounding slack allowed on top of the fee budget in G3, in basis points of NAV.
        uint16 rebalanceCostToleranceBps;
        /// G1: narrowest range the manager may set, in ticks.
        uint24 minWidth;
        /// G4: how far a new range's centre may sit from the reference tick, before the
        /// allowance of a quarter of the range's width that wide ranges get.
        uint24 maxCenterDeviation;
        /// Deposits and rebalances only run while spot is this close to the reference tick.
        uint24 maxSpotDeviation;
        /// G2: minimum seconds between rebalances.
        uint32 minRebalanceInterval;
        /// TWAP window for the reference price, in seconds.
        uint32 twapWindow;
        /// How long a de-risk freezes the manager, in seconds.
        uint32 freezeDuration;
    }

    /// @notice Hook construction parameters, bundled to keep the constructor readable.
    struct InitParams {
        IPoolManager poolManager;
        Currency currency0;
        Currency currency1;
        uint24 fee;
        int24 tickSpacing;
        int24 initialTickLower;
        int24 initialTickUpper;
        address owner;
        uint32 timelockDelay;
        string name;
        string symbol;
        Config config;
    }

    /// @notice A manager rebalance: the new range, plus an optional swap to re-ratio balances.
    struct RebalanceParams {
        int24 tickLower;
        int24 tickUpper;
        /// v4 sign convention: negative is exact input, positive exact output, zero skips.
        int256 swapAmountSpecified;
        bool zeroForOne;
        uint160 sqrtPriceLimitX96;
    }

    enum Action {
        Deposit,
        Withdraw,
        Rebalance,
        DeRisk,
        Checkpoint
    }

    // ---------------------------------------------------------------------------------------
    // Constants and immutables
    // ---------------------------------------------------------------------------------------

    uint16 public constant MAX_PERFORMANCE_FEE_BPS = 3_000;
    uint16 public constant MAX_COST_TOLERANCE_BPS = 50;
    uint32 public constant MAX_REBALANCE_INTERVAL = 30 days;
    uint32 public constant MIN_TWAP_WINDOW = 60;
    uint32 public constant MAX_TWAP_WINDOW = 1 days;
    uint32 public constant MAX_FREEZE = 7 days;
    uint32 public constant MAX_TIMELOCK = 14 days;
    /// @notice Shares minted to a dead address on the first deposit, so supply never returns to
    /// zero and the first depositor cannot set an extreme share price for the next one.
    uint256 public constant MINIMUM_SHARES = 1_000;
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;
    bytes32 internal constant SALT = bytes32(0);
    /// @dev The TWAP window is split into this many observation intervals; see TwapOracle.
    uint32 internal constant OBSERVATIONS_PER_WINDOW = 48;

    Currency public immutable currency0;
    Currency public immutable currency1;
    uint24 public immutable fee;
    int24 public immutable tickSpacing;
    PoolId public immutable poolId;
    uint32 public immutable timelockDelay;

    // ---------------------------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------------------------

    bool public poolInitialized;

    int24 public tickLower;
    int24 public tickUpper;
    uint128 public liquidity;

    /// @notice Tokens the vault holds outside the position. Tracked, not read from balanceOf,
    /// so tokens sent to the hook directly cannot move the share price.
    uint256 public idle0;
    uint256 public idle1;

    /// @notice The HODL benchmark, in token units.
    uint256 public basket0;
    uint256 public basket1;

    /// @notice High-water mark of the alpha index, 1e18-scaled.
    uint256 public highWaterMark = AlphaLedger.ONE;

    /// @notice Value, in token1 at the reference price, of fees collected since the last
    /// rebalance. G3 lets a rebalance spend at most this.
    uint256 public feeBudget;

    uint64 public lastRebalance;
    uint64 public frozenUntil;

    Config internal _config;
    Config internal _pendingConfig;
    uint64 public pendingConfigEta;

    TwapOracle.State internal _oracle;

    // ---------------------------------------------------------------------------------------
    // Events and errors
    // ---------------------------------------------------------------------------------------

    event Deposited(address indexed sender, address indexed to, uint256 shares, uint256 amount0, uint256 amount1);
    event Withdrawn(
        address indexed owner, address indexed to, uint256 shares, uint256 amount0, uint256 amount1, bool feeSettled
    );
    event FeesCollected(uint256 amount0, uint256 amount1, uint256 value);
    event Checkpointed(uint256 nav, uint256 hodl, uint256 alphaIndex, uint256 highWaterMark, uint256 feeShares);
    /// @notice The performance fee was not settled because the reference price was still
    /// catching up with a move.
    event FeeDeferred(int24 spotTick, int24 referenceTick);
    event Rebalanced(
        int24 oldTickLower,
        int24 oldTickUpper,
        int24 newTickLower,
        int24 newTickUpper,
        uint128 liquidity,
        uint256 cost,
        uint256 allowance
    );
    event DeRisked(address indexed sentinel, uint64 frozenUntil);
    event ManagerFrozen(uint64 until);
    event ManagerUnfrozen();
    event ConfigProposed(Config config, uint64 eta);
    event ConfigExecuted(Config config);
    event ConfigCancelled(address indexed by);
    event SentinelInitialized(address indexed sentinel);

    error PoolNotInitialized();
    error PoolAlreadyInitialized();
    error WrongPool();
    error OnlyOwnerMayInitialize();
    error NativeCurrencyUnsupported();
    error InvalidConfig();
    error InvalidRange();
    error ReferenceUnavailable();
    error SpotDeviatesFromReference(int24 spotTick, int24 referenceTick);
    error NotManager();
    error NotSentinel();
    error ManagerIsFrozen(uint64 until);
    error RangeTooNarrow(uint256 width, uint256 minWidth);
    error RebalanceTooSoon(uint64 nextAllowed);
    error RangeOffCenter(int24 center, int24 referenceTick);
    error RebalanceTooCostly(uint256 cost, uint256 allowance);
    error InsufficientIdle();
    error Slippage();
    error ZeroShares();
    error NothingToDeposit();
    error GateRejected(address account);
    error NoPendingConfig();
    error TimelockActive(uint64 eta);
    error SentinelAlreadySet();

    // ---------------------------------------------------------------------------------------
    // Construction
    // ---------------------------------------------------------------------------------------

    constructor(InitParams memory p)
        BaseHook(p.poolManager)
        ERC20(p.name, p.symbol)
        Ownable(p.owner)
    {
        if (p.currency0.isAddressZero() || p.currency1.isAddressZero()) revert NativeCurrencyUnsupported();
        if (Currency.unwrap(p.currency0) >= Currency.unwrap(p.currency1)) revert WrongPool();
        if (p.timelockDelay > MAX_TIMELOCK) revert InvalidConfig();

        currency0 = p.currency0;
        currency1 = p.currency1;
        fee = p.fee;
        tickSpacing = p.tickSpacing;
        timelockDelay = p.timelockDelay;
        poolId = PoolKey(p.currency0, p.currency1, p.fee, p.tickSpacing, IHooks(address(this))).toId();

        _validateConfig(p.config);
        _validateTicks(p.initialTickLower, p.initialTickUpper, p.tickSpacing);
        if (uint256(int256(p.initialTickUpper) - int256(p.initialTickLower)) < p.config.minWidth) {
            revert RangeTooNarrow(uint256(int256(p.initialTickUpper) - int256(p.initialTickLower)), p.config.minWidth);
        }
        _config = p.config;
        tickLower = p.initialTickLower;
        tickUpper = p.initialTickUpper;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: false,
            afterInitialize: true,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: false,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: false,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // ---------------------------------------------------------------------------------------
    // Hook callbacks
    // ---------------------------------------------------------------------------------------

    /// @dev G5 starts here: the hook serves exactly one pool, fixed at construction, and only
    /// the owner may create it, so nobody can open it at an off-market price.
    function _afterInitialize(address sender, PoolKey calldata key, uint160, int24)
        internal
        override
        returns (bytes4)
    {
        if (poolInitialized) revert PoolAlreadyInitialized();
        if (PoolId.unwrap(key.toId()) != PoolId.unwrap(poolId)) revert WrongPool();
        if (sender != owner()) revert OnlyOwnerMayInitialize();
        poolInitialized = true;
        _oracle.initialize(uint32(block.timestamp));
        return IHooks.afterInitialize.selector;
    }

    /// @dev Records the pre-swap tick for the TWAP. The hook's own swaps skip this callback
    /// (v4 never calls a hook for actions it takes itself), which is why every vault action
    /// writes an observation explicitly before it can move the price.
    function _beforeSwap(address, PoolKey calldata, SwapParams calldata, bytes calldata)
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        _observe();
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    // ---------------------------------------------------------------------------------------
    // Depositors
    // ---------------------------------------------------------------------------------------

    /// @notice Deposit up to the given amounts for vault shares.
    /// @dev Tokens are taken in the vault's current mix: a pro-rata slice of the position plus
    /// the same slice of idle balances. The first deposit sets the mix from the initial range.
    function deposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares, address to)
        external
        nonReentrant
        returns (uint256 shares, uint256 amount0, uint256 amount1)
    {
        if (!poolInitialized) revert PoolNotInitialized();
        _checkGate(msg.sender);
        _checkGate(to);
        bytes memory result =
            poolManager.unlock(abi.encode(Action.Deposit, abi.encode(msg.sender, to, amount0Max, amount1Max)));
        (shares, amount0, amount1) = abi.decode(result, (uint256, uint256, uint256));
        if (shares < minShares) revert Slippage();
    }

    /// @notice Redeem shares for a pro-rata slice of the position and idle balances.
    /// @dev Cannot be blocked by the vault. It does not consult the gate, the freeze or the
    /// manager. If the reference price is unavailable it skips settling the performance fee
    /// instead of reverting: an exit always ranks above collecting a fee.
    function withdraw(uint256 shares, uint256 amount0Min, uint256 amount1Min, address to)
        external
        nonReentrant
        returns (uint256 amount0, uint256 amount1)
    {
        if (shares == 0) revert ZeroShares();
        bytes memory result = poolManager.unlock(abi.encode(Action.Withdraw, abi.encode(msg.sender, to, shares)));
        (amount0, amount1) = abi.decode(result, (uint256, uint256));
        if (amount0 < amount0Min || amount1 < amount1Min) revert Slippage();
    }

    // ---------------------------------------------------------------------------------------
    // Manager
    // ---------------------------------------------------------------------------------------

    /// @notice Move the vault's liquidity to a new range, optionally swapping to re-ratio.
    function rebalance(RebalanceParams calldata params) external nonReentrant {
        if (msg.sender != _config.manager) revert NotManager();
        if (block.timestamp < frozenUntil) revert ManagerIsFrozen(frozenUntil);
        uint64 nextAllowed = lastRebalance + _config.minRebalanceInterval;
        if (lastRebalance != 0 && block.timestamp < nextAllowed) revert RebalanceTooSoon(nextAllowed);
        poolManager.unlock(abi.encode(Action.Rebalance, abi.encode(params)));
    }

    // ---------------------------------------------------------------------------------------
    // Sentinel
    // ---------------------------------------------------------------------------------------

    /// @inheritdoc IHurdlHook
    function deRisk() external nonReentrant {
        if (msg.sender != _config.sentinel) revert NotSentinel();
        poolManager.unlock(abi.encode(Action.DeRisk, bytes("")));
    }

    /// @notice Freeze the manager without moving liquidity.
    function freezeManager(uint32 duration) external {
        if (msg.sender != _config.sentinel) revert NotSentinel();
        if (duration > MAX_FREEZE) revert InvalidConfig();
        _freezeFor(duration);
    }

    // ---------------------------------------------------------------------------------------
    // Anyone
    // ---------------------------------------------------------------------------------------

    /// @inheritdoc IHurdlHook
    function checkpoint() external nonReentrant returns (bool ok) {
        if (!poolInitialized) return false;
        ok = abi.decode(poolManager.unlock(abi.encode(Action.Checkpoint, bytes(""))), (bool));
    }

    /// @notice Apply a queued configuration once its timelock has passed.
    function executeConfig() external {
        uint64 eta = pendingConfigEta;
        if (eta == 0) revert NoPendingConfig();
        if (block.timestamp < eta) revert TimelockActive(eta);
        _config = _pendingConfig;
        delete _pendingConfig;
        pendingConfigEta = 0;
        emit ConfigExecuted(_config);
    }

    // ---------------------------------------------------------------------------------------
    // Owner
    // ---------------------------------------------------------------------------------------

    /// @notice Queue a new configuration. Depositors can exit before it takes effect.
    function proposeConfig(Config calldata config_) external onlyOwner {
        _validateConfig(config_);
        _pendingConfig = config_;
        uint64 eta = uint64(block.timestamp) + timelockDelay;
        pendingConfigEta = eta;
        emit ConfigProposed(config_, eta);
    }

    /// @notice Drop a queued configuration. The sentinel can veto too.
    function cancelConfig() external {
        if (msg.sender != owner() && msg.sender != _config.sentinel) revert NotSentinel();
        if (pendingConfigEta == 0) revert NoPendingConfig();
        delete _pendingConfig;
        pendingConfigEta = 0;
        emit ConfigCancelled(msg.sender);
    }

    /// @notice One-time assignment of the sentinel when the vault launches without one.
    /// @dev Exempt from the timelock because the sentinel can only reduce risk, and the
    /// sentinel is usually a contract deployed after the hook. Later changes are timelocked.
    function initSentinel(address sentinel) external onlyOwner {
        if (_config.sentinel != address(0)) revert SentinelAlreadySet();
        if (sentinel == address(0)) revert InvalidConfig();
        _config.sentinel = sentinel;
        emit SentinelInitialized(sentinel);
    }

    /// @notice Lift a freeze early.
    function unfreezeManager() external onlyOwner {
        frozenUntil = 0;
        emit ManagerUnfrozen();
    }

    // ---------------------------------------------------------------------------------------
    // Unlock callback
    // ---------------------------------------------------------------------------------------

    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        (Action action, bytes memory args) = abi.decode(data, (Action, bytes));
        if (action == Action.Deposit) return _deposit(args);
        if (action == Action.Withdraw) return _withdraw(args);
        if (action == Action.Rebalance) return _rebalance(args);
        if (action == Action.DeRisk) return _deRisk();
        return _checkpoint();
    }

    function _deposit(bytes memory args) internal returns (bytes memory) {
        (address payer, address to, uint256 amount0Max, uint256 amount1Max) =
            abi.decode(args, (address, address, uint256, uint256));

        _observe();
        (bool ok, int24 refTick) = _reference();
        if (!ok) revert ReferenceUnavailable();
        (uint160 sqrtSpot, int24 spotTick,,) = poolManager.getSlot0(poolId);
        _checkDeviation(spotTick, refTick);
        uint160 sqrtRef = TickMath.getSqrtPriceAtTick(refTick);

        _collectFees(true, sqrtRef);
        _crystallize(sqrtRef, refTick);

        uint256 supply = totalSupply();
        uint256 shares;
        uint256 amount0;
        uint256 amount1;

        if (supply == 0) {
            uint128 dL = LiquidityAmounts.getLiquidityForAmounts(
                sqrtSpot,
                TickMath.getSqrtPriceAtTick(tickLower),
                TickMath.getSqrtPriceAtTick(tickUpper),
                _minus2(amount0Max),
                _minus2(amount1Max)
            );
            if (dL <= MINIMUM_SHARES) revert NothingToDeposit();
            (amount0, amount1) = _addLiquidity(dL);
            liquidity = dL;
            shares = uint256(dL) - MINIMUM_SHARES;

            // The opening basket is the deposit itself, scaled so E starts at exactly 1.
            uint256 nav = _navValue(sqrtRef);
            uint256 depositValue = Valuation.value(amount0, amount1, sqrtRef);
            basket0 = AlphaLedger.basketForDeposit(amount0, depositValue, nav);
            basket1 = AlphaLedger.basketForDeposit(amount1, depositValue, nav);
            highWaterMark = AlphaLedger.ONE;
            _mint(DEAD, MINIMUM_SHARES);
        } else {
            uint256 need0;
            uint256 need1;
            {
                (uint256 p0, uint256 p1) = Valuation.amountsForLiquidity(
                    sqrtSpot, TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickUpper), liquidity, true
                );
                need0 = p0 + idle0;
                need1 = p1 + idle1;
            }
            if (need0 == 0 && need1 == 0) revert NothingToDeposit();
            shares = type(uint256).max;
            if (need0 > 0) shares = FullMath.mulDiv(_minus2(amount0Max), supply, need0);
            if (need1 > 0) shares = _min(shares, FullMath.mulDiv(_minus2(amount1Max), supply, need1));
            if (shares == 0) revert ZeroShares();

            uint128 dL = FullMath.mulDivRoundingUp(liquidity, shares, supply).toUint128();
            uint256 in0 = FullMath.mulDivRoundingUp(idle0, shares, supply);
            uint256 in1 = FullMath.mulDivRoundingUp(idle1, shares, supply);
            (uint256 owe0, uint256 owe1) = _addLiquidity(dL);
            amount0 = owe0 + in0;
            amount1 = owe1 + in1;
            if (amount0 > amount0Max || amount1 > amount1Max) revert Slippage();

            // Equalization: credit the deposit's own token mix to the basket, scaled so the
            // basket grows by the same factor as NAV. E is unchanged for everyone.
            uint256 target = FullMath.mulDivRoundingUp(_hodlValue(sqrtRef), shares, supply);
            uint256 depositValue = Valuation.value(amount0, amount1, sqrtRef);
            basket0 += AlphaLedger.basketForDeposit(amount0, depositValue, target);
            basket1 += AlphaLedger.basketForDeposit(amount1, depositValue, target);

            liquidity += dL;
            idle0 += in0;
            idle1 += in1;
        }

        if (amount0 > 0) IERC20(Currency.unwrap(currency0)).safeTransferFrom(payer, address(this), amount0);
        if (amount1 > 0) IERC20(Currency.unwrap(currency1)).safeTransferFrom(payer, address(this), amount1);
        _settleDeltas();
        _mint(to, shares);

        emit Deposited(payer, to, shares, amount0, amount1);
        return abi.encode(shares, amount0, amount1);
    }

    function _withdraw(bytes memory args) internal returns (bytes memory) {
        (address holder, address to, uint256 shares) = abi.decode(args, (address, address, uint256));

        _observe();
        (bool ok, int24 refTick) = _reference();
        uint160 sqrtRef = ok ? TickMath.getSqrtPriceAtTick(refTick) : 0;
        _collectFees(ok, sqrtRef);
        if (ok) _crystallize(sqrtRef, refTick);

        uint256 supply = totalSupply();
        uint128 dL = FullMath.mulDiv(liquidity, shares, supply).toUint128();
        uint256 out0 = FullMath.mulDiv(idle0, shares, supply);
        uint256 out1 = FullMath.mulDiv(idle1, shares, supply);
        basket0 -= FullMath.mulDiv(basket0, shares, supply);
        basket1 -= FullMath.mulDiv(basket1, shares, supply);
        idle0 -= out0;
        idle1 -= out1;

        _burn(holder, shares);

        (uint256 r0, uint256 r1) = _removeLiquidity(dL);
        liquidity -= dL;
        _settleDeltas();

        uint256 amount0 = r0 + out0;
        uint256 amount1 = r1 + out1;
        if (amount0 > 0) IERC20(Currency.unwrap(currency0)).safeTransfer(to, amount0);
        if (amount1 > 0) IERC20(Currency.unwrap(currency1)).safeTransfer(to, amount1);

        emit Withdrawn(holder, to, shares, amount0, amount1, ok);
        return abi.encode(amount0, amount1);
    }

    function _rebalance(bytes memory args) internal returns (bytes memory) {
        RebalanceParams memory p = abi.decode(args, (RebalanceParams));

        _observe();
        (bool ok, int24 refTick) = _reference();
        if (!ok) revert ReferenceUnavailable();
        {
            (, int24 spotTick,,) = poolManager.getSlot0(poolId);
            _checkDeviation(spotTick, refTick);
        }
        _checkRebalanceRange(p.tickLower, p.tickUpper, refTick);
        uint160 sqrtRef = TickMath.getSqrtPriceAtTick(refTick);

        _collectFees(true, sqrtRef);
        _crystallize(sqrtRef, refTick);
        uint256 navBefore = _navValue(sqrtRef);

        int24 oldLower = tickLower;
        int24 oldUpper = tickUpper;
        uint256 i0 = idle0;
        uint256 i1 = idle1;

        if (liquidity > 0) {
            (uint256 r0, uint256 r1) = _removeLiquidity(liquidity);
            i0 += r0;
            i1 += r1;
            liquidity = 0;
        }

        if (p.swapAmountSpecified != 0) {
            BalanceDelta swapDelta = poolManager.swap(
                _poolKey(),
                SwapParams({
                    zeroForOne: p.zeroForOne,
                    amountSpecified: p.swapAmountSpecified,
                    sqrtPriceLimitX96: p.sqrtPriceLimitX96
                }),
                ""
            );
            i0 = _applyDelta(i0, swapDelta.amount0());
            i1 = _applyDelta(i1, swapDelta.amount1());
            // The manager's own swap may not drag spot away from the reference either.
            (, int24 postTick,,) = poolManager.getSlot0(poolId);
            _checkDeviation(postTick, refTick);
        }

        tickLower = p.tickLower;
        tickUpper = p.tickUpper;
        {
            (uint160 sqrtSpot,,,) = poolManager.getSlot0(poolId);
            uint128 newL = LiquidityAmounts.getLiquidityForAmounts(
                sqrtSpot,
                TickMath.getSqrtPriceAtTick(p.tickLower),
                TickMath.getSqrtPriceAtTick(p.tickUpper),
                _minus2(i0),
                _minus2(i1)
            );
            if (newL > 0) {
                (uint256 o0, uint256 o1) = _addLiquidity(newL);
                i0 -= o0;
                i1 -= o1;
                liquidity = newL;
            }
        }
        idle0 = i0;
        idle1 = i1;

        // G3: the move may cost no more than the fees earned since the last one.
        uint256 navAfter = _navValue(sqrtRef);
        uint256 cost = navBefore > navAfter ? navBefore - navAfter : 0;
        uint256 allowance = feeBudget + FullMath.mulDiv(navBefore, _config.rebalanceCostToleranceBps, AlphaLedger.BPS);
        if (cost > allowance) revert RebalanceTooCostly(cost, allowance);
        feeBudget = 0;
        lastRebalance = uint64(block.timestamp);

        _settleDeltas();
        emit Rebalanced(oldLower, oldUpper, p.tickLower, p.tickUpper, liquidity, cost, allowance);
        return "";
    }

    function _deRisk() internal returns (bytes memory) {
        _observe();
        (bool ok, int24 refTick) = _reference();
        uint160 sqrtRef = ok ? TickMath.getSqrtPriceAtTick(refTick) : 0;
        _collectFees(ok, sqrtRef);
        if (ok) _crystallize(sqrtRef, refTick);

        if (liquidity > 0) {
            (uint256 r0, uint256 r1) = _removeLiquidity(liquidity);
            idle0 += r0;
            idle1 += r1;
            liquidity = 0;
        }
        _settleDeltas();
        _freezeFor(_config.freezeDuration);
        emit DeRisked(msg.sender, frozenUntil);
        return "";
    }

    function _checkpoint() internal returns (bytes memory) {
        _observe();
        (bool ok, int24 refTick) = _reference();
        uint160 sqrtRef = ok ? TickMath.getSqrtPriceAtTick(refTick) : 0;
        _collectFees(ok, sqrtRef);
        if (ok) _crystallize(sqrtRef, refTick);
        _settleDeltas();
        return abi.encode(ok);
    }

    // ---------------------------------------------------------------------------------------
    // Ledger internals
    // ---------------------------------------------------------------------------------------

    /// @dev Pokes the position so accrued swap fees land in idle balances. When the reference
    /// is available their value is added to the G3 fee budget; when it is not, the budget is
    /// left alone, which only makes the next rebalance stricter.
    function _collectFees(bool refOk, uint160 sqrtRef) internal {
        if (liquidity == 0) return;
        (BalanceDelta delta,) = poolManager.modifyLiquidity(
            _poolKey(), ModifyLiquidityParams({tickLower: tickLower, tickUpper: tickUpper, liquidityDelta: 0, salt: SALT}), ""
        );
        uint256 f0 = uint256(int256(delta.amount0()));
        uint256 f1 = uint256(int256(delta.amount1()));
        if (f0 == 0 && f1 == 0) return;
        idle0 += f0;
        idle1 += f1;
        uint256 v = refOk ? Valuation.value(f0, f1, sqrtRef) : 0;
        feeBudget += v;
        emit FeesCollected(f0, f1, v);
    }

    /// @dev Settles the performance fee at the current index. See AlphaLedger.
    ///
    /// Skipped while spot is more than a quarter of the deviation guard away from the
    /// reference. Right after a sharp move the reference lags, and liquidity that just traded
    /// at the new price is valued at the old one, so the vault briefly looks ahead of holding
    /// when it is behind. Settling then would pay the curator for a gain that disappears once
    /// the reference catches up. The fee is settled at the next accrual after it has.
    function _crystallize(uint160 sqrtRef, int24 refTick) internal {
        uint256 supply = totalSupply();
        if (supply == 0) return;
        (, int24 spotTick,,) = poolManager.getSlot0(poolId);
        if (_absDiff(spotTick, refTick) > _config.maxSpotDeviation / 4) {
            emit FeeDeferred(spotTick, refTick);
            return;
        }
        uint256 nav = _navValue(sqrtRef);
        uint256 hodl = _hodlValue(sqrtRef);
        uint256 e = AlphaLedger.index(nav, hodl);
        (uint256 feeShares, uint256 newMark) =
            AlphaLedger.performanceFee(e, highWaterMark, _config.performanceFeeBps, nav, hodl, supply);
        if (feeShares > 0) {
            basket0 = AlphaLedger.scaleBasket(basket0, e, newMark);
            basket1 = AlphaLedger.scaleBasket(basket1, e, newMark);
            _mint(_config.manager, feeShares);
        }
        highWaterMark = newMark;
        emit Checkpointed(nav, hodl, e, newMark, feeShares);
    }

    function _navValue(uint160 sqrtRef) internal view returns (uint256) {
        (uint256 a0, uint256 a1) = Valuation.amountsForLiquidity(
            sqrtRef, TickMath.getSqrtPriceAtTick(tickLower), TickMath.getSqrtPriceAtTick(tickUpper), liquidity
        );
        return Valuation.value(a0 + idle0, a1 + idle1, sqrtRef);
    }

    function _hodlValue(uint160 sqrtRef) internal view returns (uint256) {
        return Valuation.value(basket0, basket1, sqrtRef);
    }

    // ---------------------------------------------------------------------------------------
    // Pool internals
    // ---------------------------------------------------------------------------------------

    function _poolKey() internal view returns (PoolKey memory) {
        return PoolKey(currency0, currency1, fee, tickSpacing, IHooks(address(this)));
    }

    function _addLiquidity(uint128 dL) internal returns (uint256 owe0, uint256 owe1) {
        if (dL == 0) return (0, 0);
        (BalanceDelta delta,) = poolManager.modifyLiquidity(
            _poolKey(),
            ModifyLiquidityParams({
                tickLower: tickLower,
                tickUpper: tickUpper,
                liquidityDelta: int256(uint256(dL)),
                salt: SALT
            }),
            ""
        );
        owe0 = uint256(-int256(delta.amount0()));
        owe1 = uint256(-int256(delta.amount1()));
    }

    function _removeLiquidity(uint128 dL) internal returns (uint256 out0, uint256 out1) {
        if (dL == 0) return (0, 0);
        (BalanceDelta delta,) = poolManager.modifyLiquidity(
            _poolKey(),
            ModifyLiquidityParams({
                tickLower: tickLower,
                tickUpper: tickUpper,
                liquidityDelta: -int256(uint256(dL)),
                salt: SALT
            }),
            ""
        );
        out0 = uint256(int256(delta.amount0()));
        out1 = uint256(int256(delta.amount1()));
    }

    /// @dev Clears whatever the hook owes or is owed after an action, in either direction.
    function _settleDeltas() internal {
        _settle(currency0);
        _settle(currency1);
    }

    function _settle(Currency currency) internal {
        int256 delta = poolManager.currencyDelta(address(this), currency);
        if (delta < 0) currency.settle(poolManager, address(this), uint256(-delta), false);
        else if (delta > 0) currency.take(poolManager, address(this), uint256(delta), false);
    }

    function _observe() internal {
        (, int24 tick,,) = poolManager.getSlot0(poolId);
        _oracle.write(uint32(block.timestamp), tick, _config.twapWindow / OBSERVATIONS_PER_WINDOW);
    }

    function _reference() internal view returns (bool ok, int24 refTick) {
        if (!poolInitialized) return (false, 0);
        (, int24 tick,,) = poolManager.getSlot0(poolId);
        return _oracle.twap(uint32(block.timestamp), tick, _config.twapWindow);
    }

    // ---------------------------------------------------------------------------------------
    // Guardrails and validation
    // ---------------------------------------------------------------------------------------

    function _checkDeviation(int24 spotTick, int24 refTick) internal view {
        if (_absDiff(spotTick, refTick) > _config.maxSpotDeviation) {
            revert SpotDeviatesFromReference(spotTick, refTick);
        }
    }

    /// @dev G1 (width) and G4 (centre). G2 is checked before unlocking, G3 after the move, and
    /// G5 holds by construction: the hook can only ever address its own pool.
    function _checkRebalanceRange(int24 lower, int24 upper, int24 refTick) internal view {
        _validateTicks(lower, upper, tickSpacing);
        uint256 width = uint256(int256(upper) - int256(lower));
        if (width < _config.minWidth) revert RangeTooNarrow(width, _config.minWidth);
        if (refTick < lower || refTick >= upper) revert RangeOffCenter(int24((int256(lower) + upper) / 2), refTick);
        int24 center = int24((int256(lower) + int256(upper)) / 2);
        if (_absDiff(center, refTick) > uint256(_config.maxCenterDeviation) + width / 4) {
            revert RangeOffCenter(center, refTick);
        }
    }

    function _validateTicks(int24 lower, int24 upper, int24 spacing) internal pure {
        if (lower >= upper) revert InvalidRange();
        if (lower % spacing != 0 || upper % spacing != 0) revert InvalidRange();
        if (lower < TickMath.minUsableTick(spacing) || upper > TickMath.maxUsableTick(spacing)) revert InvalidRange();
    }

    function _validateConfig(Config memory c) internal pure {
        if (c.manager == address(0)) revert InvalidConfig();
        if (c.performanceFeeBps > MAX_PERFORMANCE_FEE_BPS) revert InvalidConfig();
        if (c.rebalanceCostToleranceBps > MAX_COST_TOLERANCE_BPS) revert InvalidConfig();
        if (c.minWidth == 0 || c.maxCenterDeviation == 0 || c.maxSpotDeviation == 0) revert InvalidConfig();
        if (c.minRebalanceInterval > MAX_REBALANCE_INTERVAL) revert InvalidConfig();
        if (c.twapWindow < MIN_TWAP_WINDOW || c.twapWindow > MAX_TWAP_WINDOW) revert InvalidConfig();
        if (c.freezeDuration > MAX_FREEZE) revert InvalidConfig();
    }

    function _checkGate(address account) internal view {
        address gate = _config.depositGate;
        if (gate != address(0) && !IDepositGate(gate).isAllowed(account)) revert GateRejected(account);
    }

    function _freezeFor(uint32 duration) internal {
        uint64 until = uint64(block.timestamp) + duration;
        if (until > frozenUntil) frozenUntil = until;
        emit ManagerFrozen(frozenUntil);
    }

    /// @dev Share transfers respect the gate, so a gated vault's shares cannot be passed to
    /// someone the gate would have refused. Mints and burns are exempt: deposits are checked
    /// up front, fee shares go to the manager, and burns are exits.
    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0)) _checkGate(to);
        super._update(from, to, value);
    }

    // ---------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------

    function poolKey() external view returns (PoolKey memory) {
        return _poolKey();
    }

    function config() external view returns (Config memory) {
        return _config;
    }

    function pendingConfig() external view returns (Config memory, uint64 eta) {
        return (_pendingConfig, pendingConfigEta);
    }

    function referenceTick() external view returns (bool ok, int24 tick) {
        return _reference();
    }

    /// @inheritdoc IHurdlHook
    function spotTwapDeviation() external view returns (bool ok, uint256 deviationTicks) {
        int24 refTick;
        (ok, refTick) = _reference();
        if (!ok) return (false, 0);
        (, int24 spotTick,,) = poolManager.getSlot0(poolId);
        deviationTicks = _absDiff(spotTick, refTick);
    }

    // ---------------------------------------------------------------------------------------
    // Small helpers
    // ---------------------------------------------------------------------------------------

    function _applyDelta(uint256 balance, int128 delta) internal pure returns (uint256) {
        if (delta >= 0) return balance + uint256(int256(delta));
        uint256 spend = uint256(-int256(delta));
        if (spend > balance) revert InsufficientIdle();
        return balance - spend;
    }

    /// @dev Liquidity maths rounds what the pool takes up by a wei; leaving two wei of headroom
    /// keeps an add from asking for more than the caller offered.
    function _minus2(uint256 x) internal pure returns (uint256) {
        return x > 2 ? x - 2 : 0;
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

    function _absDiff(int24 a, int24 b) internal pure returns (uint256) {
        int256 d = int256(a) - int256(b);
        return uint256(d >= 0 ? d : -d);
    }
}

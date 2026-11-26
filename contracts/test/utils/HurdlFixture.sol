// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {HurdlHook} from "../../src/HurdlHook.sol";
import {HurdlLens} from "../../src/periphery/HurdlLens.sol";

/// @notice Shared setup: a fresh PoolManager, a Hurdl vault at a mined hook address, its pool
/// opened at 1:1, a third-party LP so swaps have depth beyond the vault, and funded depositors.
abstract contract HurdlFixture is Test, Deployers {
    using StateLibrary for IPoolManager;

    HurdlHook internal hook;
    HurdlLens internal lens;

    address internal manager_ = makeAddr("manager");
    address internal sentinel = makeAddr("sentinel");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal trader = makeAddr("trader");

    uint24 internal constant POOL_FEE = 3000;
    int24 internal constant SPACING = 60;
    int24 internal constant INITIAL_LOWER = -1200;
    int24 internal constant INITIAL_UPPER = 1200;
    uint32 internal constant TWAP_WINDOW = 600;
    uint32 internal constant TIMELOCK = 1 days;
    uint256 internal constant EXTERNAL_LIQUIDITY = 1e21;

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        hook = _deployHook(defaultConfig());
        lens = new HurdlLens();

        key = PoolKey(currency0, currency1, POOL_FEE, SPACING, IHooks(address(hook)));
        manager.initialize(key, SQRT_PRICE_1_1);

        // Third-party liquidity: the pool is open to other LPs, and the vault's re-ratio
        // swaps need depth that is not the vault's own.
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(SPACING),
                tickUpper: TickMath.maxUsableTick(SPACING),
                liquidityDelta: int256(EXTERNAL_LIQUIDITY),
                salt: 0
            }),
            ""
        );

        _fund(alice);
        _fund(bob);
        _fund(trader);

        // Let the oracle build a full window of history.
        vm.warp(vm.getBlockTimestamp() + TWAP_WINDOW);
    }

    function defaultConfig() internal view returns (HurdlHook.Config memory) {
        return HurdlHook.Config({
            manager: manager_,
            sentinel: sentinel,
            depositGate: address(0),
            performanceFeeBps: 2000,
            rebalanceCostToleranceBps: 2,
            minWidth: 600,
            maxCenterDeviation: 300,
            maxSpotDeviation: 200,
            minRebalanceInterval: 1 hours,
            twapWindow: TWAP_WINDOW,
            freezeDuration: 1 days
        });
    }

    function _deployHook(HurdlHook.Config memory cfg) internal returns (HurdlHook) {
        return _deployHookWithTimelock(cfg, TIMELOCK);
    }

    /// @dev Each deployment gets a distinct name so its init code, and so its mined address,
    /// differs from earlier ones in the same test.
    uint256 private _deployCount;

    function _deployHookWithTimelock(HurdlHook.Config memory cfg, uint32 timelock) internal returns (HurdlHook h) {
        HurdlHook.InitParams memory p = HurdlHook.InitParams({
            poolManager: manager,
            currency0: currency0,
            currency1: currency1,
            fee: POOL_FEE,
            tickSpacing: SPACING,
            initialTickLower: INITIAL_LOWER,
            initialTickUpper: INITIAL_UPPER,
            owner: address(this),
            timelockDelay: timelock,
            name: string.concat("Hurdl Vault Share ", vm.toString(_deployCount++)),
            symbol: "HRDL",
            config: cfg
        });
        uint160 flags = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);
        (address expected, bytes32 salt) =
            HookMiner.find(address(this), flags, type(HurdlHook).creationCode, abi.encode(p));
        h = new HurdlHook{salt: salt}(p);
        require(address(h) == expected, "hook address mismatch");
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).mint(who, 1e27);
        MockERC20(Currency.unwrap(currency1)).mint(who, 1e27);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();
    }

    function _deposit(address who, uint256 amount) internal returns (uint256 shares) {
        vm.prank(who);
        (shares,,) = hook.deposit(amount, amount, 0, who);
    }

    /// @dev Exact-input swap from `trader` with no price limit beyond the tick bounds.
    function _swap(bool zeroForOne, uint256 amountIn) internal {
        vm.prank(trader);
        swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    /// @dev Swap until the pool reaches `sqrtTarget`, using a large budget and a price limit.
    function _swapTo(uint160 sqrtTarget) internal {
        (uint160 sqrtNow,,,) = manager.getSlot0(key.toId());
        if (sqrtTarget == sqrtNow) return;
        bool zeroForOne = sqrtTarget < sqrtNow;
        vm.prank(trader);
        swapRouter.swap(
            key,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(1e30), sqrtPriceLimitX96: sqrtTarget}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    /// @dev Round trips that leave the price roughly where it started and pay swap fees.
    function _churn(uint256 rounds, uint256 size) internal {
        for (uint256 i = 0; i < rounds; i++) {
            _swap(true, size);
            _swap(false, size);
            vm.warp(vm.getBlockTimestamp() + 13);
        }
    }

    function _spotTick() internal view returns (int24 tick) {
        (, tick,,) = manager.getSlot0(key.toId());
    }

    function _balance0(address who) internal view returns (uint256) {
        return MockERC20(Currency.unwrap(currency0)).balanceOf(who);
    }

    function _balance1(address who) internal view returns (uint256) {
        return MockERC20(Currency.unwrap(currency1)).balanceOf(who);
    }
}

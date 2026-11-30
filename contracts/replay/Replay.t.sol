// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console2} from "forge-std/Test.sol";
import {Deployers} from "@uniswap/v4-core/test/utils/Deployers.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {HurdlHook} from "../src/HurdlHook.sol";
import {HurdlLens} from "../src/periphery/HurdlLens.sol";
import {Valuation} from "../src/libraries/Valuation.sol";

/// @notice Replays a real Unichain ETH/USDC swap tape through three Hurdl vaults and measures
/// what each would pay its manager under a vault-value (NAV) high-water mark versus Hurdl's
/// alpha mark.
///
/// Each vault gets its own pool with identical third-party liquidity. Every 5-minute step:
///   1. A trade moves the pool to the step's closing tick. This is the informed flow that
///      costs LPs divergence loss.
///   2. Round-trip trades add the rest of the step's real volume, scaled so the pool earns the
///      same fees per unit of in-range liquidity as the real pool did.
///   3. One minute later each manager acts.
/// Every hour each vault checkpoints and its NAV, HODL value, alpha index and supply are
/// recorded. Both fee rules are then applied at 20% to that same gross series.
///
///   FOUNDRY_PROFILE=replay forge test -vv
contract ReplayTest is Test, Deployers {
    using StateLibrary for IPoolManager;

    enum Kind {
        PassiveWide,
        NaiveActive,
        HurdlGuarded
    }

    struct Vault {
        string name;
        Kind kind;
        HurdlHook hook;
        PoolKey key;
        int24 halfWidth;
        uint256 rebalances;
        uint256 blockedSpot;
        uint256 blockedCost;
        uint256 blockedSoon;
        uint256 blockedOther;
        uint256 blockedCostBpsSum;
    }

    struct Point {
        uint256 step;
        uint256 nav;
        uint256 hodl;
        uint256 alphaIndex;
        uint256 supply;
        int24 tick;
    }

    struct Step {
        int24 tick;
        uint256 volume0;
        uint256 liquidity;
    }

    uint24 constant FEE = 500;
    int24 constant SPACING = 10;
    uint256 constant STEP_SECONDS = 300;
    uint256 constant CHECKPOINT_EVERY = 12; // hourly
    uint256 constant PERF_FEE_BPS = 2000;
    uint256 constant DEPOSIT_ETH = 100e18;
    /// Third-party full-range liquidity in each replay pool, in USDC. Re-ratio swaps trade against
    /// it, so it sets their price impact; at this depth results have converged. EXT_USDC overrides it.
    uint256 internal EXTERNAL_VALUE_USDC = vm.envOr("EXT_USDC", uint256(5_000_000_000)) * 1e6;

    string constant TAPE = "replay/tape-unichain-eth-usdc.csv";
    /// REPLAY_MIRROR=true reflects the price path around its starting tick: the same real
    /// volatility and volume, with a rising market in place of the falling one.
    bool internal mirror;

    Step[] internal tape;
    uint256 constant VAULTS = 4;
    Vault[VAULTS] internal vaults;
    mapping(uint256 => Point[]) internal series;
    HurdlLens internal lens;
    address internal trader = makeAddr("trader");
    address internal depositor = makeAddr("depositor");
    address internal managerAddr = makeAddr("manager");

    function setUp() public {
        _loadTape();
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();
        lens = new HurdlLens();
        _fund(trader);
        _fund(depositor);

        vaults[0] = _newVault("Passive wide (+/-20%)", Kind.PassiveWide, 1820, _permissive());
        vaults[1] = _newVault("Naive re-centring (+/-3%)", Kind.NaiveActive, 300, _permissive());
        vaults[2] = _newVault("Hurdl-guarded re-centring (+/-3%), 2 bp cost slack", Kind.HurdlGuarded, 300, _guarded(2));
        vaults[3] = _newVault("Hurdl-guarded re-centring (+/-3%), 10 bp cost slack", Kind.HurdlGuarded, 300, _guarded(10));
    }

    function test_replay() public {
        uint256 n = tape.length;
        for (uint256 i = 1; i < n; i++) {
            vm.warp(vm.getBlockTimestamp() + STEP_SECONDS - 61);
            for (uint256 v = 0; v < VAULTS; v++) {
                _market(vaults[v].key, tape[i]);
            }
            vm.warp(vm.getBlockTimestamp() + 61);
            for (uint256 v = 0; v < VAULTS; v++) {
                _manage(vaults[v]);
                if (i % CHECKPOINT_EVERY == 0 || i == n - 1) _record(v, i);
            }
        }
        _report();
    }

    // ------------------------------------------------------------------ market

    function _market(PoolKey memory key_, Step memory s) internal {
        // 1. Informed flow: move to the closing tick.
        uint256 moved = _swapTo(key_, TickMath.getSqrtPriceAtTick(s.tick));

        // 2. Uninformed flow: the rest of the real volume, scaled to this pool's depth.
        if (s.liquidity == 0 || s.volume0 == 0) return;
        uint128 ours = manager.getLiquidity(key_.toId());
        uint256 target = FullMath.mulDiv(s.volume0, ours, s.liquidity);
        if (target <= moved) return;
        uint256 leg = (target - moved) / 2;
        if (leg < 1e12) return;
        BalanceDelta d = _swapExact(key_, true, leg);
        _swapExact(key_, false, uint256(int256(d.amount1())));
    }

    // ------------------------------------------------------------------ managers

    function _manage(Vault storage v) internal {
        if (v.kind == Kind.PassiveWide) return;
        HurdlHook h = v.hook;
        (, int24 spot,,) = manager.getSlot0(v.key.toId());
        if (spot >= h.tickLower() && spot < h.tickUpper()) return; // still in range

        (bool ok, int24 refTick) = h.referenceTick();
        if (!ok) return;
        // The naive manager chases spot. The guarded one is held to the reference price.
        int24 anchor = v.kind == Kind.NaiveActive ? spot : refTick;
        int24 center = _align(anchor);
        int24 lower = center - v.halfWidth;
        int24 upper = center + v.halfWidth;

        (bool zeroForOne, uint256 amountIn) = _reRatio(h, lower, upper);
        HurdlHook.RebalanceParams memory p = HurdlHook.RebalanceParams({
            tickLower: lower,
            tickUpper: upper,
            swapAmountSpecified: -int256(amountIn),
            zeroForOne: zeroForOne,
            sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });

        // A blocked manager waits and tries again next step. Moving the range without the swap
        // is not a real alternative: a vault that left its range holds one token, so a centred
        // range would get almost no liquidity and the rest would sit idle.
        vm.prank(managerAddr);
        try h.rebalance(p) {
            v.rebalances++;
        } catch (bytes memory err) {
            bytes4 sel = bytes4(err);
            if (sel == HurdlHook.SpotDeviatesFromReference.selector) v.blockedSpot++;
            else if (sel == HurdlHook.RebalanceTooCostly.selector) {
                v.blockedCost++;
                (uint256 cost,) = abi.decode(_args(err), (uint256, uint256));
                v.blockedCostBpsSum += cost * 10_000 / lens.snapshot(h).nav;
            }
            else if (sel == HurdlHook.RebalanceTooSoon.selector) v.blockedSoon++;
            else v.blockedOther++;
        }
    }

    /// The swap that puts the vault's holdings in the new range's ratio at the current price,
    /// ignoring price impact. Any remainder stays idle.
    function _reRatio(HurdlHook h, int24 lower, int24 upper) internal view returns (bool zeroForOne, uint256 amountIn) {
        (uint160 sqrtP,,,) = manager.getSlot0(h.poolId());
        (uint256 x, uint256 y) = _holdingsAtSpot(h, sqrtP);
        (uint256 ux, uint256 uy) = Valuation.amountsForLiquidity(
            sqrtP, TickMath.getSqrtPriceAtTick(lower), TickMath.getSqrtPriceAtTick(upper), 1e18
        );
        uint256 total = Valuation.value(x, y, sqrtP);
        uint256 unitValue = Valuation.value(ux, uy, sqrtP);
        if (unitValue == 0) return (false, 0);
        uint256 yTarget = FullMath.mulDiv(total, uy, unitValue);
        if (y > yTarget) {
            return (false, (y - yTarget) * 999 / 1000);
        }
        uint256 xTarget = FullMath.mulDiv(total, ux, unitValue);
        return (true, x > xTarget ? (x - xTarget) * 999 / 1000 : 0);
    }

    function _holdingsAtSpot(HurdlHook h, uint160 sqrtP) internal view returns (uint256 x, uint256 y) {
        (uint256 p0, uint256 p1) = Valuation.amountsForLiquidity(
            sqrtP, TickMath.getSqrtPriceAtTick(h.tickLower()), TickMath.getSqrtPriceAtTick(h.tickUpper()), h.liquidity()
        );
        (uint256 f0, uint256 f1) = lens.pendingFees(h);
        x = p0 + h.idle0() + f0;
        y = p1 + h.idle1() + f1;
    }

    // ------------------------------------------------------------------ recording and fees

    function _record(uint256 v, uint256 step) internal {
        HurdlHook h = vaults[v].hook;
        h.checkpoint();
        HurdlLens.Snapshot memory s = lens.snapshot(h);
        (, int24 tick,,) = manager.getSlot0(h.poolId());
        series[v].push(Point(step, s.nav, s.hodl, s.alphaIndex, s.totalSupply, tick));
    }

    struct Result {
        uint256 navFee;
        uint256 alphaFee;
        int256 vaultReturnBps;
        int256 hodlReturnBps;
        int256 excessBps;
    }

    function _fees(uint256 v) internal view returns (Result memory r) {
        Point[] storage pts = series[v];
        uint256 nav0 = pts[0].nav;
        uint256 navHwm = FullMath.mulDiv(pts[0].nav, 1e18, pts[0].supply);
        uint256 eHwm = pts[0].alphaIndex;
        for (uint256 i = 1; i < pts.length; i++) {
            Point storage p = pts[i];
            uint256 nps = FullMath.mulDiv(p.nav, 1e18, p.supply);
            if (nps > navHwm) {
                uint256 feeIdx = (nps - navHwm) * PERF_FEE_BPS / 10_000;
                r.navFee += FullMath.mulDiv(feeIdx, p.supply, 1e18);
                navHwm = nps - feeIdx;
            }
            if (p.alphaIndex > eHwm) {
                uint256 feeIdx = (p.alphaIndex - eHwm) * PERF_FEE_BPS / 10_000;
                r.alphaFee += FullMath.mulDiv(feeIdx, p.hodl, 1e18);
                eHwm = p.alphaIndex - feeIdx;
            }
        }
        Point storage last = pts[pts.length - 1];
        r.vaultReturnBps = (int256(last.nav) - int256(nav0)) * 10_000 / int256(nav0);
        r.hodlReturnBps = (int256(last.hodl) - int256(pts[0].hodl)) * 10_000 / int256(pts[0].hodl);
        r.excessBps = (int256(last.alphaIndex) - 1e18) * 10_000 / 1e18;
    }

    function _report() internal {
        string memory md = string.concat(
            "| Strategy | Vault return | HODL return | Excess vs HODL | Fee, NAV mark | Fee, alpha mark | Rebalances | Blocked attempts: spot / cost / too soon / other |\n",
            "|---|---|---|---|---|---|---|---|\n"
        );
        string memory csv = "strategy,step,tick,nav,hodl,alpha_index,supply\n";
        for (uint256 v = 0; v < VAULTS; v++) {
            Vault storage vt = vaults[v];
            Result memory r = _fees(v);
            uint256 nav0 = series[v][0].nav;
            md = string.concat(
                md,
                "| ",
                vt.name,
                " | ",
                _bps(r.vaultReturnBps),
                " | ",
                _bps(r.hodlReturnBps),
                " | ",
                _bps(r.excessBps),
                " | ",
                _bps(int256(r.navFee * 10_000 / nav0)),
                " | ",
                _bps(int256(r.alphaFee * 10_000 / nav0)),
                " | ",
                vm.toString(vt.rebalances),
                " | ",
                string.concat(
                    vm.toString(vt.blockedSpot),
                    " / ",
                    vm.toString(vt.blockedCost),
                    " / ",
                    vm.toString(vt.blockedSoon),
                    " / ",
                    vm.toString(vt.blockedOther)
                ),
                " |\n"
            );
            console2.log(vt.name);
            console2.log("  vault return bps ", r.vaultReturnBps);
            console2.log("  hodl return bps  ", r.hodlReturnBps);
            console2.log("  excess bps       ", r.excessBps);
            console2.log("  NAV-mark fee bps ", r.navFee * 10_000 / nav0);
            console2.log("  alpha-mark fee bps", r.alphaFee * 10_000 / nav0);
            console2.log("  rebalances       ", vt.rebalances);
            if (vt.blockedCost > 0) {
                console2.log("  mean blocked cost, bps of NAV", vt.blockedCostBpsSum / vt.blockedCost);
            }
            for (uint256 i = 0; i < series[v].length; i++) {
                Point storage p = series[v][i];
                csv = string.concat(
                    csv,
                    string.concat(vm.toString(v), ",", vm.toString(p.step), ",", vm.toString(p.tick), ","),
                    string.concat(vm.toString(p.nav), ",", vm.toString(p.hodl), ",", vm.toString(p.alphaIndex), ","),
                    string.concat(vm.toString(p.supply), "\n")
                );
            }
        }
        int24 t0 = tape[0].tick;
        int24 t1 = tape[tape.length - 1].tick;
        string memory header = string.concat(
            mirror ? "Mirrored tape (the real path reflected upward): " : "Real tape: ",
            vm.toString(tape.length),
            " five-minute steps of the Unichain ETH/USDC 0.05% v4 pool. Start tick ",
            vm.toString(t0),
            ", end tick ",
            vm.toString(t1),
            ". Fees are 20% performance fees applied hourly, as a share of starting capital.\n\n"
        );
        // Sensitivity runs print to the console only, so they cannot replace the published results.
        if (EXTERNAL_VALUE_USDC != 5_000_000_000e6) return;
        string memory mode = mirror ? "mirrored" : "real";
        vm.writeFile(string.concat("replay/results-", mode, ".md"), string.concat(header, md));
        vm.writeFile(string.concat("replay/series-", mode, ".csv"), csv);
    }

    // ------------------------------------------------------------------ setup helpers

    function _permissive() internal view returns (HurdlHook.Config memory) {
        return HurdlHook.Config({
            manager: managerAddr,
            sentinel: address(0),
            depositGate: address(0),
            performanceFeeBps: 0,
            rebalanceCostToleranceBps: 50,
            minWidth: 20,
            maxCenterDeviation: 8_000_000,
            maxSpotDeviation: 8_000_000,
            minRebalanceInterval: 0,
            twapWindow: 60,
            freezeDuration: 0
        });
    }

    function _guarded(uint16 costSlackBps) internal view returns (HurdlHook.Config memory) {
        return HurdlHook.Config({
            manager: managerAddr,
            sentinel: address(0),
            depositGate: address(0),
            performanceFeeBps: 0,
            rebalanceCostToleranceBps: costSlackBps,
            minWidth: 600,
            maxCenterDeviation: 300,
            maxSpotDeviation: 200,
            minRebalanceInterval: 1 hours,
            twapWindow: 10 minutes,
            freezeDuration: 1 hours
        });
    }

    uint256 private _nonce;

    function _newVault(string memory name, Kind kind, int24 halfWidth, HurdlHook.Config memory cfg)
        internal
        returns (Vault memory v)
    {
        int24 start = _align(tape[0].tick);
        HurdlHook.InitParams memory p = HurdlHook.InitParams({
            poolManager: manager,
            currency0: currency0,
            currency1: currency1,
            fee: FEE,
            tickSpacing: SPACING,
            initialTickLower: start - halfWidth,
            initialTickUpper: start + halfWidth,
            owner: address(this),
            timelockDelay: 0,
            name: string.concat("replay ", vm.toString(_nonce++)),
            symbol: "R",
            config: cfg
        });
        (, bytes32 salt) = HookMiner.find(
            address(this),
            uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG),
            type(HurdlHook).creationCode,
            abi.encode(p)
        );
        v.hook = new HurdlHook{salt: salt}(p);
        v.name = name;
        v.kind = kind;
        v.halfWidth = halfWidth;
        v.key = PoolKey(currency0, currency1, FEE, SPACING, IHooks(address(v.hook)));

        uint160 sqrtStart = TickMath.getSqrtPriceAtTick(tape[0].tick);
        manager.initialize(v.key, sqrtStart);

        // Third-party depth: full range, sized by value. A full-range position is worth
        // 2 * L * sqrt(P) in token1, so L = value / (2 * sqrt(P)).
        uint256 lExt = FullMath.mulDiv(EXTERNAL_VALUE_USDC, 1 << 96, 2 * uint256(sqrtStart));
        modifyLiquidityRouter.modifyLiquidity(
            v.key,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(SPACING),
                tickUpper: TickMath.maxUsableTick(SPACING),
                liquidityDelta: int256(lExt),
                salt: 0
            }),
            ""
        );

        vm.warp(vm.getBlockTimestamp() + cfg.twapWindow);
        vm.startPrank(depositor);
        MockERC20(Currency.unwrap(currency0)).approve(address(v.hook), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(v.hook), type(uint256).max);
        v.hook.deposit(DEPOSIT_ETH, 1e30, 0, depositor);
        vm.stopPrank();
    }

    function _loadTape() internal {
        mirror = vm.envOr("REPLAY_MIRROR", false);
        string memory header = vm.readLine(TAPE);
        require(bytes(header).length > 0, "empty tape");
        while (true) {
            string memory line = vm.readLine(TAPE);
            if (bytes(line).length == 0) break;
            string[] memory f = vm.split(line, ",");
            tape.push(Step({tick: int24(vm.parseInt(f[2])), volume0: vm.parseUint(f[3]), liquidity: vm.parseUint(f[4])}));
        }
        if (mirror) {
            int24 t0 = tape[0].tick;
            for (uint256 i = 0; i < tape.length; i++) {
                tape[i].tick = 2 * t0 - tape[i].tick;
            }
        }
        vm.closeFile(TAPE);
    }

    function _fund(address who) internal {
        MockERC20(Currency.unwrap(currency0)).mint(who, 1e36);
        MockERC20(Currency.unwrap(currency1)).mint(who, 1e36);
        vm.startPrank(who);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();
    }

    function _swapTo(PoolKey memory key_, uint160 target) internal returns (uint256 moved0) {
        (uint160 sqrtNow,,,) = manager.getSlot0(key_.toId());
        if (target == sqrtNow) return 0;
        bool zeroForOne = target < sqrtNow;
        vm.prank(trader);
        BalanceDelta d = swapRouter.swap(
            key_,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(1e40), sqrtPriceLimitX96: target}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        int128 a0 = d.amount0();
        moved0 = uint256(int256(a0 >= 0 ? a0 : -a0));
    }

    function _swapExact(PoolKey memory key_, bool zeroForOne, uint256 amountIn) internal returns (BalanceDelta d) {
        vm.prank(trader);
        d = swapRouter.swap(
            key_,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amountIn),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    /// Strips the 4-byte selector from revert data, leaving the ABI-encoded arguments.
    function _args(bytes memory err) internal pure returns (bytes memory out) {
        out = new bytes(err.length - 4);
        for (uint256 i = 0; i < out.length; i++) {
            out[i] = err[i + 4];
        }
    }

    function _align(int24 tick) internal pure returns (int24) {
        int24 c = tick / SPACING;
        if (tick < 0 && tick % SPACING != 0) c--;
        return c * SPACING;
    }

    function _bps(int256 b) internal pure returns (string memory) {
        string memory sign = b < 0 ? "-" : "";
        uint256 a = uint256(b < 0 ? -b : b);
        string memory frac = vm.toString(a % 100);
        if (a % 100 < 10) frac = string.concat("0", frac);
        return string.concat(sign, vm.toString(a / 100), ".", frac, "%");
    }
}

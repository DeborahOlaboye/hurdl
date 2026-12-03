// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {HurdlHook} from "../src/HurdlHook.sol";
import {HurdlLens} from "../src/periphery/HurdlLens.sol";
import {AllowlistGate} from "../src/gates/AllowlistGate.sol";
import {HurdlFixture} from "./utils/HurdlFixture.sol";

contract HurdlHookTest is HurdlFixture {
    using StateLibrary for IPoolManager;

    // ------------------------------------------------------------------ deposits

    function test_firstDeposit_mintsSharesAndOpensBasketAtIndexOne() public {
        uint256 shares = _deposit(alice, 100e18);

        assertGt(shares, 0);
        assertEq(hook.balanceOf(alice), shares);
        assertEq(hook.totalSupply(), shares + hook.MINIMUM_SHARES());
        assertGt(hook.liquidity(), 0);

        HurdlLens.Snapshot memory s = lens.snapshot(hook);
        assertTrue(s.referenceOk);
        assertApproxEqRel(s.alphaIndex, 1e18, 1e9, "index starts at one");
        assertEq(hook.highWaterMark(), 1e18);
    }

    function test_secondDeposit_isProRataAndLeavesIndexUnchanged() public {
        _deposit(alice, 100e18);
        _churn(10, 5e18);
        hook.checkpoint();
        uint256 indexBefore = lens.snapshot(hook).alphaIndex;

        uint256 supplyBefore = hook.totalSupply();
        uint128 liqBefore = hook.liquidity();
        uint256 shares = _deposit(bob, 50e18);

        assertApproxEqRel(
            uint256(hook.liquidity()) * 1e18 / liqBefore,
            (supplyBefore + shares) * 1e18 / supplyBefore,
            1e12,
            "liquidity grows with supply"
        );
        assertApproxEqRel(lens.snapshot(hook).alphaIndex, indexBefore, 1e9, "equalization keeps the index");
    }

    function test_deposit_respectsMaximums() public {
        _deposit(alice, 100e18);
        uint256 before0 = _balance0(bob);
        uint256 before1 = _balance1(bob);
        vm.prank(bob);
        (, uint256 a0, uint256 a1) = hook.deposit(3e18, 7e18, 0, bob);
        assertLe(a0, 3e18);
        assertLe(a1, 7e18);
        assertEq(before0 - _balance0(bob), a0);
        assertEq(before1 - _balance1(bob), a1);
    }

    function test_deposit_revertsBelowMinShares() public {
        vm.prank(alice);
        vm.expectRevert(HurdlHook.Slippage.selector);
        hook.deposit(1e18, 1e18, type(uint256).max, alice);
    }

    function test_donationDoesNotMoveSharePrice() public {
        _deposit(alice, 100e18);
        (uint256 expected,,) = lens.previewDeposit(hook, 10e18, 10e18);

        MockERC20(Currency.unwrap(currency0)).transfer(address(hook), 50e18);
        MockERC20(Currency.unwrap(currency1)).transfer(address(hook), 50e18);

        uint256 shares = _deposit(bob, 10e18);
        assertApproxEqRel(shares, expected, 1e12);
    }

    // ------------------------------------------------------------------ withdrawals

    function test_withdraw_returnsProRataSlice() public {
        vm.prank(alice);
        (uint256 shares, uint256 paid0, uint256 paid1) = hook.deposit(100e18, 100e18, 0, alice);

        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(shares / 2, 0, 0, alice);

        assertApproxEqRel(out0, paid0 / 2, 1e14);
        assertApproxEqRel(out1, paid1 / 2, 1e14);
        assertEq(hook.balanceOf(alice), shares - shares / 2);
    }

    function test_withdraw_worksWhileManagerFrozenAndAfterDeRisk() public {
        uint256 shares = _deposit(alice, 100e18);
        vm.prank(sentinel);
        hook.deRisk();
        assertEq(hook.liquidity(), 0);

        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(shares, 0, 0, alice);
        assertGt(out0 + out1, 0);
        assertEq(hook.balanceOf(alice), 0);
    }

    function test_withdraw_isNotBlockedByGate() public {
        AllowlistGate gate = new AllowlistGate(address(this));
        address[] memory list = new address[](1);
        list[0] = alice;
        gate.setAllowed(list, true);
        _setConfig(_withGate(defaultConfig(), address(gate)));

        uint256 shares = _deposit(alice, 10e18);
        gate.setAllowed(list, false);

        vm.prank(alice);
        hook.withdraw(shares, 0, 0, alice);
        assertEq(hook.balanceOf(alice), 0);
    }

    // ------------------------------------------------------------------ the alpha fee

    function test_swapFees_raiseIndex_andPayManagerInShares() public {
        _deposit(alice, 100e18);
        _churn(20, 10e18);

        assertTrue(hook.checkpoint());

        uint256 feeShares = hook.balanceOf(manager_);
        assertGt(feeShares, 0, "manager earned a fee");
        assertGt(hook.highWaterMark(), 1e18, "mark moved up");

        HurdlLens.Snapshot memory s = lens.snapshot(hook);
        assertApproxEqRel(s.alphaIndex, hook.highWaterMark(), 1e9, "holders sit at the new mark");
    }

    function test_feeIsChargedOnce() public {
        _deposit(alice, 100e18);
        _churn(20, 10e18);
        hook.checkpoint();
        uint256 afterFirst = hook.balanceOf(manager_);

        hook.checkpoint();
        hook.checkpoint();
        assertEq(hook.balanceOf(manager_), afterFirst, "no new alpha, no new fee");
    }

    /// The core claim. The price of token0 rises, so the vault's value in token1 rises, and a
    /// NAV high-water mark would pay the manager. The vault lagged holding, so Hurdl pays zero.
    function test_noFee_whenVaultRisesButLagsHodl() public {
        _deposit(alice, 1000e18);
        uint256 navBefore = lens.snapshot(hook).nav;

        // Push the price up about 5% and let the reference catch up.
        _swapTo(TickMath.getSqrtPriceAtTick(500));
        vm.warp(vm.getBlockTimestamp() + TWAP_WINDOW + 1);

        hook.checkpoint();
        HurdlLens.Snapshot memory s = lens.snapshot(hook);

        assertGt(s.nav, navBefore, "vault value rose in token1");
        assertLt(s.alphaIndex, 1e18, "but it lagged plain holding");
        assertEq(hook.balanceOf(manager_), 0, "so the manager earns nothing");
    }

    /// Found by rehearsing the live demo. Right after a sharp move the lagging reference values
    /// the vault as if it were ahead of holding. The fee must not be settled on that.
    function test_noFeeWhileReferenceLagsASharpMove() public {
        _deposit(alice, 1000e18);
        hook.checkpoint();
        uint256 markBefore = hook.highWaterMark();

        _swapTo(TickMath.getSqrtPriceAtTick(400));
        vm.warp(vm.getBlockTimestamp() + 1);
        HurdlLens.Snapshot memory lagged = lens.snapshot(hook);
        assertGt(lagged.alphaIndex, markBefore, "the lagging reference flatters the vault");

        vm.expectEmit(address(hook));
        emit HurdlHook.FeeDeferred(_spotTick(), lagged.referenceTick);
        hook.checkpoint();
        vm.prank(sentinel);
        hook.deRisk();
        assertEq(hook.balanceOf(manager_), 0, "no fee on the artifact");
        assertEq(hook.highWaterMark(), markBefore, "mark untouched");

        // Once the reference has caught up, the true index is below the mark: still no fee.
        vm.warp(vm.getBlockTimestamp() + TWAP_WINDOW + 1);
        hook.checkpoint();
        assertLt(lens.snapshot(hook).alphaIndex, markBefore, "the vault really lagged holding");
        assertEq(hook.balanceOf(manager_), 0);
        assertEq(hook.highWaterMark(), markBefore);
    }

    // ------------------------------------------------------------------ rebalancing guardrails

    function test_rebalance_succeedsInsideGuardrails() public {
        _deposit(alice, 100e18);
        _rebalance(-600, 600, 0, false);
        assertEq(hook.tickLower(), -600);
        assertEq(hook.tickUpper(), 600);
        assertGt(hook.liquidity(), 0);
        assertEq(hook.lastRebalance(), block.timestamp);
    }

    function test_rebalance_onlyManager() public {
        _deposit(alice, 100e18);
        vm.prank(alice);
        vm.expectRevert(HurdlHook.NotManager.selector);
        hook.rebalance(_params(-600, 600, 0, false));
    }

    function test_G1_rejectsNarrowRange() public {
        _deposit(alice, 100e18);
        vm.prank(manager_);
        vm.expectRevert(abi.encodeWithSelector(HurdlHook.RangeTooNarrow.selector, 480, 600));
        hook.rebalance(_params(-240, 240, 0, false));
    }

    function test_G2_rejectsRebalanceTooSoon() public {
        _deposit(alice, 100e18);
        _rebalance(-600, 600, 0, false);
        vm.prank(manager_);
        vm.expectRevert(
            abi.encodeWithSelector(HurdlHook.RebalanceTooSoon.selector, uint64(block.timestamp + 1 hours))
        );
        hook.rebalance(_params(-1200, 1200, 0, false));

        vm.warp(vm.getBlockTimestamp() + 1 hours);
        _rebalance(-1200, 1200, 0, false);
    }

    function test_G3_rejectsSwapThatFeesHaveNotPaidFor() public {
        _deposit(alice, 100e18);
        vm.prank(manager_);
        vm.expectPartialRevert(HurdlHook.RebalanceTooCostly.selector);
        hook.rebalance(_params(-1200, 1200, -5e18, true));
    }

    function test_G3_allowsTheSameSwapOnceFeesCoverIt() public {
        _deposit(alice, 100e18);
        _churn(10, 10e18);
        vm.warp(vm.getBlockTimestamp() + TWAP_WINDOW);
        _rebalance(-1200, 1200, -5e18, true);
        assertEq(hook.feeBudget(), 0, "budget spent");
    }

    function test_G4_rejectsRangeThatExcludesReference() public {
        _deposit(alice, 100e18);
        vm.prank(manager_);
        vm.expectPartialRevert(HurdlHook.RangeOffCenter.selector);
        hook.rebalance(_params(600, 1800, 0, false));
    }

    function test_G4_rejectsLopsidedRange() public {
        _deposit(alice, 100e18);
        // Contains the reference, but its centre (780) is beyond 300 + 1800/4 = 750 ticks away.
        vm.prank(manager_);
        vm.expectPartialRevert(HurdlHook.RangeOffCenter.selector);
        hook.rebalance(_params(-120, 1680, 0, false));
    }

    function test_rebalance_rejectedWhileSpotIsPushed() public {
        _deposit(alice, 100e18);
        _swapTo(TickMath.getSqrtPriceAtTick(500));
        vm.prank(manager_);
        vm.expectPartialRevert(HurdlHook.SpotDeviatesFromReference.selector);
        hook.rebalance(_params(-600, 600, 0, false));
    }

    function test_G5_hookServesOnlyItsOwnPool() public {
        // A different fee tier with the same hook is a different pool. The hook refuses it.
        PoolKey memory other = PoolKey(currency0, currency1, 500, 10, IHooks(address(hook)));
        vm.expectRevert();
        manager.initialize(other, SQRT_PRICE_1_1);
    }

    function test_poolCanOnlyBeOpenedByOwner() public {
        HurdlHook fresh = _deployHook(defaultConfig());
        PoolKey memory k = PoolKey(currency0, currency1, POOL_FEE, SPACING, IHooks(address(fresh)));
        vm.prank(alice);
        vm.expectRevert();
        manager.initialize(k, SQRT_PRICE_1_1);

        manager.initialize(k, SQRT_PRICE_1_1);
        assertTrue(fresh.poolInitialized());
    }

    // ------------------------------------------------------------------ sentinel

    function test_deRisk_pullsLiquidityAndFreezesManager() public {
        _deposit(alice, 100e18);
        vm.prank(sentinel);
        hook.deRisk();

        assertEq(hook.liquidity(), 0);
        assertGt(hook.idle0() + hook.idle1(), 0);
        assertEq(hook.frozenUntil(), block.timestamp + 1 days);

        vm.prank(manager_);
        vm.expectPartialRevert(HurdlHook.ManagerIsFrozen.selector);
        hook.rebalance(_params(-600, 600, 0, false));
    }

    function test_deRisk_onlySentinel() public {
        vm.prank(manager_);
        vm.expectRevert(HurdlHook.NotSentinel.selector);
        hook.deRisk();
    }

    function test_managerRedeploysAfterFreeze() public {
        _deposit(alice, 100e18);
        vm.prank(sentinel);
        hook.deRisk();
        vm.warp(vm.getBlockTimestamp() + 1 days);
        _rebalance(-1200, 1200, 0, false);
        assertGt(hook.liquidity(), 0);
    }

    function test_freezeIsBounded() public {
        vm.prank(sentinel);
        vm.expectRevert(HurdlHook.InvalidConfig.selector);
        hook.freezeManager(8 days);
    }

    // ------------------------------------------------------------------ timelock

    function test_configChange_waitsForTimelock() public {
        HurdlHook.Config memory c = defaultConfig();
        c.performanceFeeBps = 1000;
        hook.proposeConfig(c);

        vm.expectPartialRevert(HurdlHook.TimelockActive.selector);
        hook.executeConfig();

        vm.warp(vm.getBlockTimestamp() + TIMELOCK);
        hook.executeConfig();
        assertEq(hook.config().performanceFeeBps, 1000);
    }

    function test_sentinelCanVetoQueuedChange() public {
        HurdlHook.Config memory c = defaultConfig();
        c.manager = alice;
        hook.proposeConfig(c);

        vm.prank(sentinel);
        hook.cancelConfig();

        vm.warp(vm.getBlockTimestamp() + TIMELOCK);
        vm.expectRevert(HurdlHook.NoPendingConfig.selector);
        hook.executeConfig();
        assertEq(hook.config().manager, manager_);
    }

    function test_configBoundsEnforced() public {
        HurdlHook.Config memory c = defaultConfig();
        c.performanceFeeBps = 3001;
        vm.expectRevert(HurdlHook.InvalidConfig.selector);
        hook.proposeConfig(c);
    }

    function test_onlyOwnerProposes() public {
        HurdlHook.Config memory c = defaultConfig();
        vm.prank(manager_);
        vm.expectRevert();
        hook.proposeConfig(c);
    }

    function test_initSentinel_onlyOnce() public {
        HurdlHook.Config memory c = defaultConfig();
        c.sentinel = address(0);
        HurdlHook fresh = _deployHook(c);
        fresh.initSentinel(bob);
        assertEq(fresh.config().sentinel, bob);
        vm.expectRevert(HurdlHook.SentinelAlreadySet.selector);
        fresh.initSentinel(alice);
    }

    // ------------------------------------------------------------------ gate

    function test_gate_blocksDepositsAndShareTransfersToOutsiders() public {
        AllowlistGate gate = new AllowlistGate(address(this));
        address[] memory list = new address[](1);
        list[0] = alice;
        gate.setAllowed(list, true);
        _setConfig(_withGate(defaultConfig(), address(gate)));

        uint256 shares = _deposit(alice, 10e18);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(HurdlHook.GateRejected.selector, bob));
        hook.deposit(1e18, 1e18, 0, bob);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(HurdlHook.GateRejected.selector, bob));
        hook.transfer(bob, shares / 2);
    }

    // ------------------------------------------------------------------ helpers

    function _params(int24 lower, int24 upper, int256 swapAmount, bool zeroForOne)
        internal
        pure
        returns (HurdlHook.RebalanceParams memory)
    {
        return HurdlHook.RebalanceParams({
            tickLower: lower,
            tickUpper: upper,
            swapAmountSpecified: swapAmount,
            zeroForOne: zeroForOne,
            sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
        });
    }

    function _rebalance(int24 lower, int24 upper, int256 swapAmount, bool zeroForOne) internal {
        vm.prank(manager_);
        hook.rebalance(_params(lower, upper, swapAmount, zeroForOne));
    }

    function _withGate(HurdlHook.Config memory c, address gate) internal pure returns (HurdlHook.Config memory) {
        c.depositGate = gate;
        return c;
    }

    function _setConfig(HurdlHook.Config memory c) internal {
        hook.proposeConfig(c);
        vm.warp(vm.getBlockTimestamp() + TIMELOCK);
        hook.executeConfig();
    }
}

/// @notice A vault with no timelock, so the reference window can be widened past the oracle's
/// history in one block. That is the one situation in which the reference is unavailable.
contract HurdlHookReferenceOutageTest is HurdlFixture {
    function setUp() public override {
        super.setUp();
        // Swap the fixture's hook for one without a timelock.
        hook = _deployHookWithTimelock(defaultConfig(), 0);
        key = PoolKey(currency0, currency1, POOL_FEE, SPACING, IHooks(address(hook)));
        manager.initialize(key, SQRT_PRICE_1_1);
        _fund(alice);
        _fund(trader);
        vm.warp(vm.getBlockTimestamp() + TWAP_WINDOW);
    }

    function test_withdrawSucceeds_whenReferenceUnavailable() public {
        uint256 shares = _deposit(alice, 100e18);

        HurdlHook.Config memory c = defaultConfig();
        c.twapWindow = 1 days;
        hook.proposeConfig(c);
        hook.executeConfig();
        (bool ok,) = hook.referenceTick();
        assertFalse(ok, "history is shorter than the new window");

        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(shares, 0, 0, alice);
        assertGt(out0 + out1, 0, "exit still works");

        vm.prank(bob);
        vm.expectRevert(HurdlHook.ReferenceUnavailable.selector);
        hook.deposit(1e18, 1e18, 0, bob);
    }
}

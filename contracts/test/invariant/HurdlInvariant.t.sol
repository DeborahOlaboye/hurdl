// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {HurdlHook} from "../../src/HurdlHook.sol";
import {HurdlFixture} from "../utils/HurdlFixture.sol";

/// @notice Drives the vault with random deposits, withdrawals, swaps, rebalances, de-risks,
/// checkpoints and time jumps. Calls that a guardrail rejects simply fail; the point is the
/// state every successful call leaves behind.
contract HurdlHandler is Test {
    using StateLibrary for IPoolManager;

    HurdlHook public immutable hook;
    IPoolManager public immutable pm;
    PoolSwapTest public immutable router;
    PoolKey public key;
    address public immutable manager_;
    address public immutable sentinel;
    address[] public actors;

    uint256 public withdrawCalls;
    uint256 public withdrawFailures;

    /// Rebalances the handler attempted, and how many the hook accepted. A guardrail rejecting
    /// a random range is expected; a suite where none ever succeeds would not test rebalancing.
    uint256 public rebalanceCalls;
    uint256 public rebalanceSuccesses;
    mapping(bytes4 => uint256) public rebalanceRejections;
    bytes4[] public rejectionReasons;

    constructor(
        HurdlHook hook_,
        IPoolManager pm_,
        PoolSwapTest router_,
        PoolKey memory key_,
        address managerAddr,
        address sentinel_,
        address[] memory actors_
    ) {
        hook = hook_;
        pm = pm_;
        router = router_;
        key = key_;
        manager_ = managerAddr;
        sentinel = sentinel_;
        actors = actors_;
    }

    function deposit(uint256 actorSeed, uint256 amount) external {
        address a = actors[actorSeed % actors.length];
        amount = bound(amount, 1e9, 1e22);
        vm.prank(a);
        try hook.deposit(amount, amount, 0, a) {} catch {}
    }

    /// Withdrawals are the one call that must not fail for vault-side reasons.
    function withdraw(uint256 actorSeed, uint256 fraction) external {
        address a = actors[actorSeed % actors.length];
        uint256 bal = hook.balanceOf(a);
        if (bal == 0) return;
        uint256 shares = bound(fraction, 1, bal);
        withdrawCalls++;
        vm.prank(a);
        try hook.withdraw(shares, 0, 0, a) {}
        catch {
            withdrawFailures++;
        }
    }

    function swap(bool zeroForOne, uint256 amount) external {
        amount = bound(amount, 1e12, 2e19);
        vm.prank(actors[0]);
        try router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        ) {} catch {}
    }

    function rebalance(int24 halfWidthSeed, int24 offsetSeed, uint256 swapSeed, bool zeroForOne) external {
        // A curator waits out a freeze or the cooldown before trying, as a real one would.
        // Without this, random de-risks keep the curator frozen for most of each run and the
        // rebalance path is barely exercised.
        uint64 frozen = hook.frozenUntil();
        if (block.timestamp < frozen) vm.warp(frozen);
        uint64 last = hook.lastRebalance();
        uint64 next = last + hook.config().minRebalanceInterval;
        if (last != 0 && block.timestamp < next) vm.warp(next);

        (bool ok, int24 refTick) = hook.referenceTick();
        if (!ok) return;
        int24 spacing = 60;
        int24 half = int24(bound(int256(halfWidthSeed), 5, 40)) * spacing;
        int24 center = (refTick / spacing) * spacing + int24(bound(int256(offsetSeed), -3, 3)) * spacing;
        int256 swapAmount = -int256(bound(swapSeed, 0, 3e18));
        rebalanceCalls++;
        vm.prank(manager_);
        try hook.rebalance(
            HurdlHook.RebalanceParams({
                tickLower: center - half,
                tickUpper: center + half,
                swapAmountSpecified: swapAmount,
                zeroForOne: zeroForOne,
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            })
        ) {
            rebalanceSuccesses++;
        } catch (bytes memory reason) {
            bytes4 sel = reason.length >= 4 ? bytes4(reason) : bytes4(0);
            if (rebalanceRejections[sel] == 0) rejectionReasons.push(sel);
            rebalanceRejections[sel]++;
        }
    }

    function rejectionReasonCount() external view returns (uint256) {
        return rejectionReasons.length;
    }

    function deRisk() external {
        vm.prank(sentinel);
        try hook.deRisk() {} catch {}
    }

    function checkpoint() external {
        hook.checkpoint();
    }

    function warp(uint256 secondsSeed) external {
        vm.warp(vm.getBlockTimestamp() + bound(secondsSeed, 1, 2 hours));
    }
}

contract HurdlInvariantTest is HurdlFixture {
    using StateLibrary for IPoolManager;

    HurdlHandler internal handler;

    function setUp() public override {
        super.setUp();
        address[] memory actors = new address[](3);
        actors[0] = trader;
        actors[1] = alice;
        actors[2] = bob;
        handler = new HurdlHandler(hook, manager, swapRouter, key, manager_, sentinel, actors);
        // The handler pranks actors, so it needs no balances of its own; seed the vault once.
        _deposit(alice, 100e18);
        targetContract(address(handler));
    }

    /// The hook holds at least the tokens its books say are idle. If this broke, a withdrawal
    /// could be promised tokens the hook does not have.
    function invariant_tokensBackIdleBalances() public view {
        assertGe(MockERC20(Currency.unwrap(currency0)).balanceOf(address(hook)), hook.idle0());
        assertGe(MockERC20(Currency.unwrap(currency1)).balanceOf(address(hook)), hook.idle1());
    }

    /// The position the hook believes it has is the one the PoolManager records.
    function invariant_bookedLiquidityMatchesPool() public view {
        uint128 recorded = manager.getPositionLiquidity(
            key.toId(),
            keccak256(abi.encodePacked(address(hook), hook.tickLower(), hook.tickUpper(), bytes32(0)))
        );
        assertEq(recorded, hook.liquidity());
    }

    /// Withdrawals never failed for any reason other than the caller's own inputs.
    function invariant_withdrawalsNeverFail() public view {
        assertEq(handler.withdrawFailures(), 0);
    }

    /// Supply never falls to zero once the vault has opened, so no one can reset the share price.
    function invariant_supplyFloor() public view {
        assertGe(hook.totalSupply(), hook.MINIMUM_SHARES());
    }

    /// The high-water mark only rises.
    uint256 internal lastMark = 1e18;

    function invariant_markIsMonotonic() public {
        uint256 mark = hook.highWaterMark();
        assertGe(mark, lastMark);
        lastMark = mark;
    }

    /// Runs after the campaign. Fails if no random rebalance was accepted, since the invariants
    /// would then say nothing about rebalancing, and logs why the rejected ones failed.
    function afterInvariant() public view {
        console.log("rebalance calls", handler.rebalanceCalls(), "accepted", handler.rebalanceSuccesses());
        if (handler.rebalanceCalls() > 0) assertGt(handler.rebalanceSuccesses(), 0, "no rebalance was ever accepted");
        for (uint256 i = 0; i < handler.rejectionReasonCount(); i++) {
            bytes4 sel = handler.rejectionReasons(i);
            console.logBytes4(sel);
            console.log("  rejected", handler.rebalanceRejections(sel));
        }
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {HurdlHook} from "../src/HurdlHook.sol";
import {HurdlFixture} from "./utils/HurdlFixture.sol";

/// @dev HurdlCallback compiles with 0.8.29+, so this 0.8.26 test reaches it through an
/// interface and deploys it from its build artifact instead of importing it.
interface IHurdlCallback {
    function checkpoint(address sender) external;
    function deRisk(address sender, int24 fromTick, int24 toTick, uint256 moveTicks) external;
}

/// @notice The real callback contract, wired as a real vault's sentinel, driven the way the
/// Reactive callback proxy drives it.
contract HurdlSentinelIntegrationTest is HurdlFixture {
    address constant PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;
    address constant REACTIVE = address(0xEAC7);

    IHurdlCallback internal callback;

    function setUp() public override {
        super.setUp();
        HurdlHook.Config memory c = defaultConfig();
        c.sentinel = address(0);
        hook = _deployHook(c);
        key = PoolKey(currency0, currency1, POOL_FEE, SPACING, IHooks(address(hook)));
        manager.initialize(key, SQRT_PRICE_1_1);
        _fund(alice);
        _fund(trader);
        vm.warp(vm.getBlockTimestamp() + TWAP_WINDOW);

        callback = IHurdlCallback(
            deployCode("HurdlCallback.sol:HurdlCallback", abi.encode(PROXY, REACTIVE, address(hook), uint256(150)))
        );
        hook.initSentinel(address(callback));
        _deposit(alice, 100e18);
    }

    function test_cronCallbackCheckpointsTheVault() public {
        _churn(10, 5e18);
        vm.prank(PROXY);
        callback.checkpoint(REACTIVE);
        assertGt(hook.balanceOf(manager_), 0, "fee settled through the callback");
    }

    function test_confirmedMovePullsLiquidity() public {
        _swapTo(TickMath.getSqrtPriceAtTick(-400));
        vm.prank(PROXY);
        callback.deRisk(REACTIVE, 0, -400, 400);
        assertEq(hook.liquidity(), 0);
        assertGt(hook.frozenUntil(), block.timestamp);
    }

    function test_staleSignalIsIgnored() public {
        // The move happened and reverted before the callback landed.
        _swapTo(TickMath.getSqrtPriceAtTick(-400));
        _swapTo(TickMath.getSqrtPriceAtTick(0));
        vm.prank(PROXY);
        callback.deRisk(REACTIVE, 0, -400, 400);
        assertGt(hook.liquidity(), 0, "liquidity stays put");
    }
}

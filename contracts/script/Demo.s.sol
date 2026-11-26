// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";

import {HurdlHook} from "../src/HurdlHook.sol";
import {HurdlLens} from "../src/periphery/HurdlLens.sol";

/// @notice Drives the deployed demo vault. Each entry point is one step of the walkthrough:
///
/// Amounts are given in tETH and tUSD, whichever of the two the pool sorted first.
///
///   forge script script/Demo.s.sol --sig "deposit(uint256,uint256)" 10e18 30000e18 ...
///   forge script script/Demo.s.sol --sig "trade(uint256,uint256)" 6 1e18 ...
///   forge script script/Demo.s.sol --sig "checkpoint()" ...
///   forge script script/Demo.s.sol --sig "rebalance(int24)" 600 ...
///   forge script script/Demo.s.sol --sig "push(int24)" -250 ...
///   forge script script/Demo.s.sol --sig "status()" ...
contract Demo is Script {
    using StateLibrary for IPoolManager;

    HurdlHook internal hook;
    HurdlLens internal lens;
    PoolSwapTest internal router;
    PoolKey internal key;
    bool internal ethIsToken0;

    function setUp() public {
        string memory json =
            vm.readFile(string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json"));
        hook = HurdlHook(vm.parseJsonAddress(json, ".hook"));
        lens = HurdlLens(vm.parseJsonAddress(json, ".lens"));
        router = PoolSwapTest(vm.parseJsonAddress(json, ".swapRouter"));
        key = hook.poolKey();
        ethIsToken0 = Currency.unwrap(key.currency0) == vm.parseJsonAddress(json, ".tETH");
    }

    /// Deposit at most `maxEth` tETH and `maxUsd` tUSD; the vault takes its current mix.
    function deposit(uint256 maxEth, uint256 maxUsd) external {
        (uint256 max0, uint256 max1) = ethIsToken0 ? (maxEth, maxUsd) : (maxUsd, maxEth);
        vm.startBroadcast();
        (uint256 shares, uint256 a0, uint256 a1) = hook.deposit(max0, max1, 0, msg.sender);
        vm.stopBroadcast();
        (uint256 paidEth, uint256 paidUsd) = ethIsToken0 ? (a0, a1) : (a1, a0);
        console2.log("shares  ", shares);
        console2.log("paid tETH", paidEth);
        console2.log("paid tUSD", paidUsd);
    }

    /// `rounds` round trips: sell `ethSize` tETH, then buy back about the same amount. Each
    /// leg pays the pool fee, most of which goes to the vault.
    function trade(uint256 rounds, uint256 ethSize) external {
        vm.startBroadcast();
        for (uint256 i = 0; i < rounds; i++) {
            if (ethIsToken0) {
                _swapExactIn(true, ethSize);
                _swapExactIn(false, _token1For(ethSize));
            } else {
                _swapExactIn(false, ethSize);
                _swapExactIn(true, _token0For(ethSize));
            }
        }
        vm.stopBroadcast();
    }

    function checkpoint() external {
        vm.startBroadcast();
        bool ok = hook.checkpoint();
        vm.stopBroadcast();
        console2.log("reference ok", ok);
    }

    /// Re-centre the vault on the reference tick with half-width `halfWidth`.
    function rebalance(int24 halfWidth) external {
        (bool ok, int24 refTick) = hook.referenceTick();
        require(ok, "reference not ready");
        int24 spacing = key.tickSpacing;
        int24 center = (refTick / spacing) * spacing;
        vm.startBroadcast();
        hook.rebalance(
            HurdlHook.RebalanceParams({
                tickLower: center - halfWidth,
                tickUpper: center + halfWidth,
                swapAmountSpecified: 0,
                zeroForOne: false,
                sqrtPriceLimitX96: 0
            })
        );
        vm.stopBroadcast();
    }

    /// Move the price by `ticks` in one trade, to exercise the de-risk path.
    function push(int24 ticks) external {
        (, int24 tick,,) = hook.poolManager().getSlot0(hook.poolId());
        uint160 target = TickMath.getSqrtPriceAtTick(tick + ticks);
        bool zeroForOne = ticks < 0;
        vm.startBroadcast();
        router.swap(
            key,
            SwapParams({zeroForOne: zeroForOne, amountSpecified: -int256(1e30), sqrtPriceLimitX96: target}),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        vm.stopBroadcast();
    }

    function status() external view {
        HurdlLens.Snapshot memory s = lens.snapshot(hook);
        console2.log("reference ok   ", s.referenceOk);
        console2.log("reference tick ", s.referenceTick);
        console2.log("spot tick      ", s.spotTick);
        console2.log("range lower    ", s.tickLower);
        console2.log("range upper    ", s.tickUpper);
        console2.log("liquidity      ", s.liquidity);
        console2.log("values are in  ", ethIsToken0 ? "tUSD" : "tETH");
        console2.log("nav            ", s.nav);
        console2.log("hodl           ", s.hodl);
        console2.log("alpha index    ", s.alphaIndex);
        console2.log("high-water mark", s.highWaterMark);
        console2.log("fee budget     ", s.feeBudget);
        console2.log("total supply   ", s.totalSupply);
        console2.log("manager shares ", hook.balanceOf(hook.config().manager));
        console2.log("frozen until   ", s.frozenUntil);
    }

    function _swapExactIn(bool zeroForOne, uint256 amount) internal {
        router.swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -int256(amount),
                sqrtPriceLimitX96: zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
    }

    /// token1 worth `amount0` of token0 at the current price, so round trips end near the start.
    function _token1For(uint256 amount0) internal view returns (uint256) {
        (uint160 sqrtP,,,) = hook.poolManager().getSlot0(hook.poolId());
        return FullMath.mulDiv(FullMath.mulDiv(amount0, sqrtP, 1 << 96), sqrtP, 1 << 96);
    }

    /// token0 worth `amount1` of token1 at the current price.
    function _token0For(uint256 amount1) internal view returns (uint256) {
        (uint160 sqrtP,,,) = hook.poolManager().getSlot0(hook.poolId());
        return FullMath.mulDiv(FullMath.mulDiv(amount1, 1 << 96, sqrtP), 1 << 96, sqrtP);
    }
}

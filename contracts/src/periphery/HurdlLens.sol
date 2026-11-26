// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {HurdlHook} from "../HurdlHook.sol";
import {AlphaLedger} from "../libraries/AlphaLedger.sol";
import {Valuation} from "../libraries/Valuation.sol";

/// @notice Read-only views over a Hurdl vault, for frontends, keepers and the replay harness.
/// @dev Lives outside the hook to keep the hook under the 24 KB contract size limit. Nothing
/// here is trusted by the hook; it only reads public state.
contract HurdlLens {
    using StateLibrary for IPoolManager;

    struct Snapshot {
        bool referenceOk;
        int24 referenceTick;
        int24 spotTick;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        /// Idle balances plus fees accrued in the position but not yet collected.
        uint256 holdings0;
        uint256 holdings1;
        uint256 basket0;
        uint256 basket1;
        /// Vault and basket value in token1 at the reference price.
        uint256 nav;
        uint256 hodl;
        uint256 alphaIndex;
        uint256 highWaterMark;
        uint256 feeBudget;
        uint256 totalSupply;
        uint64 lastRebalance;
        uint64 frozenUntil;
    }

    /// @notice The vault valued at the reference price, including uncollected fees.
    function snapshot(HurdlHook hook) external view returns (Snapshot memory s) {
        IPoolManager pm = hook.poolManager();
        PoolId id = hook.poolId();
        (s.referenceOk, s.referenceTick) = hook.referenceTick();
        (, s.spotTick,,) = pm.getSlot0(id);
        s.tickLower = hook.tickLower();
        s.tickUpper = hook.tickUpper();
        s.liquidity = hook.liquidity();
        (uint256 p0, uint256 p1) = pendingFees(hook);
        s.holdings0 = hook.idle0() + p0;
        s.holdings1 = hook.idle1() + p1;
        s.basket0 = hook.basket0();
        s.basket1 = hook.basket1();
        s.highWaterMark = hook.highWaterMark();
        s.feeBudget = hook.feeBudget();
        s.totalSupply = hook.totalSupply();
        s.lastRebalance = hook.lastRebalance();
        s.frozenUntil = hook.frozenUntil();
        if (s.referenceOk) {
            uint160 sqrtRef = TickMath.getSqrtPriceAtTick(s.referenceTick);
            (uint256 a0, uint256 a1) = Valuation.amountsForLiquidity(
                sqrtRef, TickMath.getSqrtPriceAtTick(s.tickLower), TickMath.getSqrtPriceAtTick(s.tickUpper), s.liquidity
            );
            s.nav = Valuation.value(a0 + s.holdings0, a1 + s.holdings1, sqrtRef);
            s.hodl = Valuation.value(s.basket0, s.basket1, sqrtRef);
            s.alphaIndex = AlphaLedger.index(s.nav, s.hodl);
        }
    }

    /// @notice Fees the position has earned since it was last touched.
    function pendingFees(HurdlHook hook) public view returns (uint256 f0, uint256 f1) {
        uint128 liq = hook.liquidity();
        if (liq == 0) return (0, 0);
        IPoolManager pm = hook.poolManager();
        PoolId id = hook.poolId();
        int24 lower = hook.tickLower();
        int24 upper = hook.tickUpper();
        (, uint256 last0, uint256 last1) = pm.getPositionInfo(id, address(hook), lower, upper, bytes32(0));
        (uint256 inside0, uint256 inside1) = pm.getFeeGrowthInside(id, lower, upper);
        unchecked {
            f0 = FullMath.mulDiv(inside0 - last0, liq, FixedPoint128.Q128);
            f1 = FullMath.mulDiv(inside1 - last1, liq, FixedPoint128.Q128);
        }
    }

    /// @notice Estimate of what `deposit` would take and mint at the current spot price.
    /// @dev Ignores the performance fee a deposit settles first, so the real share count can be
    /// slightly lower. Pass a `minShares` with some slack.
    function previewDeposit(HurdlHook hook, uint256 amount0Max, uint256 amount1Max)
        external
        view
        returns (uint256 shares, uint256 amount0, uint256 amount1)
    {
        (uint160 sqrtSpot,,,) = hook.poolManager().getSlot0(hook.poolId());
        uint160 sqrtA = TickMath.getSqrtPriceAtTick(hook.tickLower());
        uint160 sqrtB = TickMath.getSqrtPriceAtTick(hook.tickUpper());
        uint256 supply = hook.totalSupply();
        if (supply == 0) {
            uint128 dL = LiquidityAmounts.getLiquidityForAmounts(
                sqrtSpot, sqrtA, sqrtB, _minus2(amount0Max), _minus2(amount1Max)
            );
            if (dL <= hook.MINIMUM_SHARES()) return (0, 0, 0);
            (amount0, amount1) = Valuation.amountsForLiquidity(sqrtSpot, sqrtA, sqrtB, dL);
            return (uint256(dL) - hook.MINIMUM_SHARES(), amount0 + 1, amount1 + 1);
        }
        (uint256 p0, uint256 p1) = Valuation.amountsForLiquidity(sqrtSpot, sqrtA, sqrtB, hook.liquidity(), true);
        uint256 need0 = p0 + hook.idle0();
        uint256 need1 = p1 + hook.idle1();
        shares = type(uint256).max;
        if (need0 > 0) shares = FullMath.mulDiv(_minus2(amount0Max), supply, need0);
        if (need1 > 0) {
            uint256 s1 = FullMath.mulDiv(_minus2(amount1Max), supply, need1);
            if (s1 < shares) shares = s1;
        }
        if (shares == type(uint256).max) return (0, 0, 0);
        amount0 = FullMath.mulDivRoundingUp(need0, shares, supply) + 1;
        amount1 = FullMath.mulDivRoundingUp(need1, shares, supply) + 1;
    }

    function _minus2(uint256 x) private pure returns (uint256) {
        return x > 2 ? x - 2 : 0;
    }
}

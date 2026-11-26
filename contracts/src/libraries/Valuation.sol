// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";

/// @notice Prices token amounts and liquidity positions at a chosen price.
/// @dev Every valuation in Hurdl goes through here with the *reference* price, never the
/// pool's spot price. That is the whole defence against the Gamma-style attack where a
/// manipulated spot price makes a vault misvalue its own holdings: whatever spot does inside
/// a transaction, the numbers below do not move.
library Valuation {
    uint256 internal constant Q96 = 0x1000000000000000000000000;

    /// @notice Token amounts a position of `liquidity` in [sqrtA, sqrtB] would hold if the pool
    /// sat at `sqrtPriceX96`. Rounds down, so a valuation never credits more than exists.
    function amountsForLiquidity(uint160 sqrtPriceX96, uint160 sqrtA, uint160 sqrtB, uint128 liquidity)
        internal
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        return amountsForLiquidity(sqrtPriceX96, sqrtA, sqrtB, liquidity, false);
    }

    /// @notice As above, with a choice of rounding. Round up when sizing what a depositor must
    /// pay, which is how the PoolManager charges for added liquidity.
    function amountsForLiquidity(uint160 sqrtPriceX96, uint160 sqrtA, uint160 sqrtB, uint128 liquidity, bool roundUp)
        internal
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        if (liquidity == 0) return (0, 0);
        if (sqrtA > sqrtB) (sqrtA, sqrtB) = (sqrtB, sqrtA);

        if (sqrtPriceX96 <= sqrtA) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtA, sqrtB, liquidity, roundUp);
        } else if (sqrtPriceX96 < sqrtB) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrtPriceX96, sqrtB, liquidity, roundUp);
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtA, sqrtPriceX96, liquidity, roundUp);
        } else {
            amount1 = SqrtPriceMath.getAmount1Delta(sqrtA, sqrtB, liquidity, roundUp);
        }
    }

    /// @notice Value of `amount0` of token0 expressed in token1, at `sqrtPriceX96`.
    /// @dev price = sqrtP^2 / 2^192. Squaring first would overflow for large prices, so the
    /// division by 2^96 happens twice, each time inside a 512-bit mulDiv.
    function token0InToken1(uint256 amount0, uint160 sqrtPriceX96) internal pure returns (uint256) {
        if (amount0 == 0) return 0;
        return FullMath.mulDiv(FullMath.mulDiv(amount0, sqrtPriceX96, Q96), sqrtPriceX96, Q96);
    }

    /// @notice Value of a pair of token amounts, in token1 units, at `sqrtPriceX96`.
    function value(uint256 amount0, uint256 amount1, uint160 sqrtPriceX96) internal pure returns (uint256) {
        return token0InToken1(amount0, sqrtPriceX96) + amount1;
    }
}

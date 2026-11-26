// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

/// @notice The arithmetic behind paying a curator for alpha instead of beta.
///
/// The vault keeps a HODL basket: the tokens its depositors would hold had they never
/// deposited. Both the vault and the basket are valued at the same reference price, and their
/// ratio is the excess-return index
///
///     E = NAV / HODL            (1e18 = exactly matched holding)
///
/// Price moves change NAV and HODL together, so beta largely cancels. What moves E is what the
/// manager is responsible for: swap fees earned, minus divergence loss, minus rebalancing
/// losses. The performance fee is a share of E's rise above its high-water mark and nothing
/// else. A vault that gained 30% in a rally while lagging plain holding pays its manager
/// zero here, where a NAV-based high-water mark would pay out on the full 30%.
library AlphaLedger {
    uint256 internal constant ONE = 1e18;
    uint256 internal constant BPS = 10_000;

    /// @notice E = nav / hodl, scaled by 1e18. An empty basket reads as exactly matched.
    function index(uint256 nav, uint256 hodl) internal pure returns (uint256) {
        if (hodl == 0) return ONE;
        return FullMath.mulDiv(nav, ONE, hodl);
    }

    /// @notice Fee owed when the index has risen above its high-water mark.
    /// @param e Current gross index.
    /// @param hwm High-water mark (an index level, 1e18-scaled).
    /// @param feeBps Share of excess return paid to the manager.
    /// @param nav Vault value at the reference price.
    /// @param hodl Basket value at the same price.
    /// @param supply Share supply before the fee is minted.
    /// @return feeShares Shares to mint to the manager. Rounded down, in holders' favour.
    /// @return eNet The new high-water mark. When shares are minted it is the index holders
    /// are left at after paying; otherwise it is the unchanged mark, or `e` at a zero fee rate.
    ///
    /// @dev The fee is paid by minting shares, so no tokens are sold and the position is never
    /// touched to pay it. The excess value is X = (E - hwm) * HODL and the fee is
    /// F = feeBps * X. Minting s = supply * F / (NAV - F) shares hands the manager exactly F.
    /// Holders are then worth NAV - F = HODL * eNet, with eNet = E - feeBps * (E - hwm).
    function performanceFee(uint256 e, uint256 hwm, uint256 feeBps, uint256 nav, uint256 hodl, uint256 supply)
        internal
        pure
        returns (uint256 feeShares, uint256 eNet)
    {
        if (e <= hwm || supply == 0) return (0, hwm);
        // A zero fee rate still moves the mark, so switching a fee on later cannot reach
        // back and charge for gains made while it was off.
        if (feeBps == 0) return (0, e);

        uint256 feeIndex = FullMath.mulDiv(e - hwm, feeBps, BPS);
        uint256 feeValue = FullMath.mulDiv(feeIndex, hodl, ONE);
        // Dust: leave the mark where it is so the excess is charged once it is worth a share.
        if (feeValue == 0 || feeValue >= nav) return (0, hwm);

        feeShares = FullMath.mulDiv(supply, feeValue, nav - feeValue);
        if (feeShares == 0) return (0, hwm);
        eNet = e - feeIndex;
    }

    /// @notice Scale a basket amount after a fee mint, so the manager's new shares carry a
    /// benchmark at the post-fee index instead of riding on holders' benchmark.
    /// @dev Without this, total NAV and total HODL are unchanged by the mint, E stays at its
    /// pre-fee level, and the next checkpoint would charge the same excess again.
    /// Rounds up: a slightly larger basket can only lower E and the next fee.
    function scaleBasket(uint256 amount, uint256 e, uint256 eNet) internal pure returns (uint256) {
        if (eNet == 0 || e <= eNet) return amount;
        return FullMath.mulDivRoundingUp(amount, e, eNet);
    }

    /// @notice Basket units credited for a deposit, so that a new depositor neither inherits
    /// nor dilutes the index everyone else is at.
    /// @dev This is hedge-fund equalization. The deposit's own token mix is used as its
    /// benchmark, scaled so its value at the reference price equals the new shares' pro-rata
    /// slice of the existing basket: targetValue = hodl * newShares / supply. NAV and HODL then
    /// grow by the same factor and E is unchanged.
    /// @param amount The deposited amount of one token.
    /// @param depositValue Value of the full deposit (both tokens) at the reference price.
    /// @param targetValue hodl * shares / supply, rounded up.
    function basketForDeposit(uint256 amount, uint256 depositValue, uint256 targetValue)
        internal
        pure
        returns (uint256)
    {
        if (amount == 0 || depositValue == 0) return 0;
        return FullMath.mulDivRoundingUp(amount, targetValue, depositValue);
    }
}

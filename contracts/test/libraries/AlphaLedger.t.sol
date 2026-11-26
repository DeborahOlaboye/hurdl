// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AlphaLedger} from "../../src/libraries/AlphaLedger.sol";

contract AlphaLedgerTest is Test {
    uint256 constant ONE = 1e18;

    function test_index_matchedHoldingIsOne() public pure {
        assertEq(AlphaLedger.index(123e18, 123e18), ONE);
        assertEq(AlphaLedger.index(0, 0), ONE);
    }

    /// Worked example: vault 110, basket 100, so E = 1.10 against a mark of 1.00. A 20% fee on
    /// the 0.10 excess is 0.02 of the basket, i.e. 2 tokens of value.
    function test_performanceFee_workedExample() public pure {
        (uint256 feeShares, uint256 eNet) = AlphaLedger.performanceFee(1.1e18, ONE, 2000, 110e18, 100e18, 100e18);
        assertEq(eNet, 1.08e18);
        // Manager's slice of the vault after the mint is worth exactly the 2-token fee.
        uint256 managerValue = feeShares * 110e18 / (100e18 + feeShares);
        assertApproxEqAbs(managerValue, 2e18, 1e3);
    }

    function test_performanceFee_nothingBelowMark() public pure {
        (uint256 feeShares, uint256 mark) = AlphaLedger.performanceFee(0.97e18, ONE, 2000, 97e18, 100e18, 100e18);
        assertEq(feeShares, 0);
        assertEq(mark, ONE, "mark does not fall");
    }

    function test_performanceFee_zeroRateStillMovesMark() public pure {
        (uint256 feeShares, uint256 mark) = AlphaLedger.performanceFee(1.05e18, ONE, 0, 105e18, 100e18, 100e18);
        assertEq(feeShares, 0);
        assertEq(mark, 1.05e18);
    }

    /// After the fee is minted and the basket scaled, holders and the manager both sit at the
    /// post-fee index, which is the new mark. Nothing is charged twice and nothing is lost.
    function testFuzz_feeLeavesEveryoneAtNewMark(uint256 hodl, uint256 gain, uint256 feeBps, uint256 supply)
        public
        pure
    {
        hodl = bound(hodl, 1e12, 1e30);
        gain = bound(gain, 1e15, 5e18); // index between 1.001 and 6
        feeBps = bound(feeBps, 1, 3000);
        supply = bound(supply, 1e12, 1e30);

        uint256 e = ONE + gain;
        uint256 nav = hodl * e / ONE;
        e = AlphaLedger.index(nav, hodl);

        (uint256 feeShares, uint256 eNet) = AlphaLedger.performanceFee(e, ONE, feeBps, nav, hodl, supply);
        if (feeShares == 0) return;

        // Holders' slice of the vault, against their unscaled basket, is at eNet.
        uint256 holdersValue = nav * supply / (supply + feeShares);
        assertApproxEqRel(holdersValue * ONE / hodl, eNet, 1e12);

        // The whole vault against the scaled basket is at eNet too, so the next checkpoint
        // sees no excess.
        uint256 scaledHodl = AlphaLedger.scaleBasket(hodl, e, eNet);
        assertLe(AlphaLedger.index(nav, scaledHodl), eNet);
        assertApproxEqRel(AlphaLedger.index(nav, scaledHodl), eNet, 1e12);
    }

    function testFuzz_depositEqualizationPreservesIndex(uint256 hodl, uint256 nav, uint256 supply, uint256 newShares)
        public
        pure
    {
        hodl = bound(hodl, 1e15, 1e30);
        nav = bound(nav, hodl / 2, hodl * 3);
        supply = bound(supply, 1e15, 1e30);
        newShares = bound(newShares, 1, supply * 10);

        uint256 e = AlphaLedger.index(nav, hodl);
        uint256 depositValue = nav * newShares / supply; // pro-rata entry
        uint256 target = hodl * newShares / supply + 1;
        // A one-token deposit: its basket credit is its value scaled to the target.
        uint256 credit = AlphaLedger.basketForDeposit(depositValue, depositValue, target);

        uint256 eAfter = AlphaLedger.index(nav + depositValue, hodl + credit);
        assertApproxEqRel(eAfter, e, 1e12);
    }
}

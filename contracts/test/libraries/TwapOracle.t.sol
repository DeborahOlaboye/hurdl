// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TwapOracle} from "../../src/libraries/TwapOracle.sol";

contract OracleHarness {
    using TwapOracle for TwapOracle.State;

    TwapOracle.State internal s;

    function initialize(uint32 t) external {
        s.initialize(t);
    }

    function write(uint32 t, int24 tick, uint32 spacing) external {
        s.write(t, tick, spacing);
    }

    function twap(uint32 t, int24 currentTick, uint32 window) external view returns (bool, int24) {
        return s.twap(t, currentTick, window);
    }

    function count() external view returns (uint16) {
        return s.count;
    }
}

contract TwapOracleTest is Test {
    OracleHarness internal o;

    function setUp() public {
        o = new OracleHarness();
        o.initialize(1000);
    }

    function test_unavailableUntilWindowCovered() public view {
        (bool ok,) = o.twap(1500, 10, 600);
        assertFalse(ok);
        (ok,) = o.twap(1600, 10, 600);
        assertTrue(ok);
    }

    function test_constantTick() public view {
        (bool ok, int24 t) = o.twap(5000, -200, 600);
        assertTrue(ok);
        assertEq(t, -200);
    }

    /// Tick 0 held for 300s, then 100 for 300s: the 600s mean is 50.
    function test_meanOfTwoSegments() public {
        o.write(1300, 0, 1); // 0 held from 1000 to 1300
        (bool ok, int24 t) = o.twap(1600, 100, 600); // 100 held from 1300 to 1600
        assertTrue(ok);
        assertEq(t, 50);
    }

    /// A price pushed inside the current block cannot move the average: it is not yet
    /// part of any recorded interval, and the read uses it only from the last observation.
    function test_sameSecondPushHasNoWeight() public {
        o.write(1600, 0, 1);
        (, int24 t) = o.twap(1600, 50_000, 600);
        assertEq(t, 0);
    }

    function test_roundsTowardNegativeInfinity() public {
        o.write(1300, -1, 1);
        (, int24 t) = o.twap(1600, 0, 600); // mean -0.5
        assertEq(t, -1);
    }

    function test_spacingSkipsDenseWrites() public {
        for (uint32 i = 1; i <= 20; i++) {
            o.write(1000 + i, int24(int32(i)), 12);
        }
        assertEq(o.count(), 2, "one write per 12 seconds");
    }

    function test_ringWrapsAndStillCoversWindowAtSpacing() public {
        uint32 window = 600;
        uint32 spacing = window / 48;
        uint32 t = 1000;
        for (uint256 i = 0; i < 200; i++) {
            t += spacing;
            o.write(t, 7, spacing);
        }
        (bool ok, int24 mean) = o.twap(t, 7, 600);
        assertTrue(ok, "64 slots at window/48 spacing always cover the window");
        assertEq(mean, 7);
    }
}

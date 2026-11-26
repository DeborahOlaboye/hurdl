// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice A small time-weighted average tick oracle kept by the hook for its own pool.
///
/// The hook writes an observation before the first swap it sees in a new interval, recording
/// the tick that prevailed *since the previous observation*. That ordering matters: a swap
/// that moves the price in this block cannot influence the cumulative already pinned for this
/// block, so a manipulator has to hold a price across block boundaries, against arbitrage,
/// for a meaningful share of the window before the average moves.
///
/// Observations are spaced at least `minSpacing` seconds apart. Without spacing, anyone could
/// swap dust every block and push the oldest observation inside the window, which would make
/// the reference unavailable and stall deposits and rebalances. The cost of spacing is that a
/// price held for a single block just before a write is weighted by up to `minSpacing` instead
/// of one second; with the window at 48 spacings, one block can move the average by at most
/// about 1/48 of the distance it was pushed.
library TwapOracle {
    uint16 internal constant CARDINALITY = 64;

    struct Observation {
        uint32 timestamp;
        int56 tickCumulative;
    }

    struct State {
        Observation[CARDINALITY] observations;
        uint16 index;
        uint16 count;
    }

    error OracleAlreadyInitialized();

    function initialize(State storage self, uint32 time) internal {
        if (self.count != 0) revert OracleAlreadyInitialized();
        self.observations[0] = Observation({timestamp: time, tickCumulative: 0});
        self.index = 0;
        self.count = 1;
    }

    /// @notice Records `tick` as the tick that held from the last observation until `time`.
    /// @dev No-op if the last observation is younger than `minSpacing`, or from this second.
    function write(State storage self, uint32 time, int24 tick, uint32 minSpacing) internal {
        uint16 idx = self.index;
        Observation memory last = self.observations[idx];
        if (time <= last.timestamp) return;
        if (time - last.timestamp < minSpacing) return;

        uint16 next = (idx + 1) % CARDINALITY;
        self.observations[next] = Observation({
            timestamp: time,
            tickCumulative: last.tickCumulative + int56(tick) * int56(uint56(time - last.timestamp))
        });
        self.index = next;
        if (self.count < CARDINALITY) self.count++;
    }

    /// @notice Arithmetic-mean tick over the last `window` seconds.
    /// @param currentTick The pool's tick now, used for the stretch since the last observation.
    /// @return ok False when the history does not yet cover the full window.
    /// @return twapTick Mean tick, rounded toward negative infinity like Uniswap v3's oracle.
    function twap(State storage self, uint32 time, int24 currentTick, uint32 window)
        internal
        view
        returns (bool ok, int24 twapTick)
    {
        if (window == 0 || self.count == 0) return (false, 0);
        if (time < window) return (false, 0);

        Observation memory latest = self.observations[self.index];
        int56 cumNow = latest.tickCumulative + int56(currentTick) * int56(uint56(time - latest.timestamp));

        uint32 target = time - window;
        int56 cumTarget;
        bool found;

        // Walk back from the newest observation to the first one at or before `target`.
        // `after_` is the observation immediately newer than the one being inspected; the
        // stretch between them had a constant tick, so interpolation inside it is exact.
        Observation memory after_ = Observation({timestamp: time, tickCumulative: cumNow});
        uint16 idx = self.index;
        for (uint16 i = 0; i < self.count; i++) {
            Observation memory o = self.observations[idx];
            if (o.timestamp <= target) {
                if (after_.timestamp == o.timestamp) {
                    cumTarget = o.tickCumulative;
                } else {
                    int56 span = int56(uint56(after_.timestamp - o.timestamp));
                    int56 into = int56(uint56(target - o.timestamp));
                    cumTarget = o.tickCumulative + ((after_.tickCumulative - o.tickCumulative) * into) / span;
                }
                found = true;
                break;
            }
            after_ = o;
            idx = idx == 0 ? CARDINALITY - 1 : idx - 1;
        }
        if (!found) return (false, 0);

        int56 delta = cumNow - cumTarget;
        int56 w = int56(uint56(window));
        int56 mean = delta / w;
        if (delta < 0 && delta % w != 0) mean--;
        return (true, int24(mean));
    }
}

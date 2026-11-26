/**
 * Results of the replay harness (contracts/replay), as a share of starting capital.
 * Source: contracts/replay/results-mirrored.md and results-real.md.
 */
export type Tape = "mirrored" | "real";

export interface ReplayRow {
  name: string;
  vault: number;
  hodl: number;
  excess: number;
  navFee: number;
  alphaFee: number;
}

export const REPLAY: Record<Tape, ReplayRow[]> = {
  mirrored: [
    { name: "Passive wide ±20%", vault: 4.46, hodl: 2.9, excess: 1.51, navFee: 1.39, alphaFee: 0.38 },
    { name: "Naive re-centring ±3%", vault: -1.92, hodl: 2.85, excess: -4.64, navFee: 2.01, alphaFee: 0.15 },
    { name: "Hurdl-guarded ±3%", vault: 4.33, hodl: 2.94, excess: 1.33, navFee: 1.79, alphaFee: 0.5 },
  ],
  real: [
    { name: "Passive wide ±20%", vault: -1.43, hodl: -2.76, excess: 1.36, navFee: 0.42, alphaFee: 0.33 },
    { name: "Naive re-centring ±3%", vault: -4.52, hodl: -2.71, excess: -1.84, navFee: 0.06, alphaFee: 0.1 },
    { name: "Hurdl-guarded ±3%", vault: -6.94, hodl: -2.79, excess: -4.26, navFee: 0.02, alphaFee: 0.09 },
  ],
};

export const TAKEAWAY: Record<Tape, { head: string; body: string }> = {
  mirrored: {
    head: "A NAV mark pays for the rally. Hurdl doesn’t.",
    body: "The naive manager lagged holding by 4.64% and would still collect 2.01% of capital under a NAV mark. Under Hurdl’s alpha mark: 0.15% — about one thirteenth.",
  },
  real: {
    head: "Neither rule is cheaper by construction.",
    body: "In a falling week a NAV mark rarely fires, and the alpha mark charged the naive manager slightly more. The alpha mark is the one that tracks what the manager controls.",
  },
};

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
    { name: "Naive re-centring ±3%", vault: 0.39, hodl: 2.85, excess: -2.38, navFee: 1.94, alphaFee: 0.14 },
    { name: "Hurdl-guarded ±3%", vault: 0.49, hodl: 2.94, excess: -2.39, navFee: 1.68, alphaFee: 0.16 },
  ],
  real: [
    { name: "Passive wide ±20%", vault: -1.43, hodl: -2.76, excess: 1.36, navFee: 0.42, alphaFee: 0.33 },
    { name: "Naive re-centring ±3%", vault: -4.48, hodl: -2.71, excess: -1.8, navFee: 0.02, alphaFee: 0.11 },
    { name: "Hurdl-guarded ±3%", vault: -5.8, hodl: -2.79, excess: -3.1, navFee: 0.02, alphaFee: 0.12 },
  ],
};

export const TAKEAWAY: Record<Tape, { head: string; body: string }> = {
  mirrored: {
    head: "A NAV mark pays for the rally. Hurdl doesn’t.",
    body: "The naive manager lagged holding by 2.38% and would still collect 1.94% of capital under a NAV mark. Under Hurdl’s alpha mark: 0.14% — about one fourteenth.",
  },
  real: {
    head: "Neither rule is cheaper by construction.",
    body: "In a falling week a NAV mark rarely fires, and the alpha mark charged both active managers more. The alpha mark is the one that tracks what the manager controls.",
  },
};

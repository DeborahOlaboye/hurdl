/** Range and price maths for the dashboard. Floats are fine here: the hook re-checks everything. */
export const E18 = 1e18;
export const toNum = (x: bigint) => Number(x) / E18;

/** tUSD per tETH at a tick. tETH is currency0 and both tokens have 18 decimals. */
export const tickToPrice = (tick: number) => Math.pow(1.0001, tick);
export const priceToTick = (price: number) => Math.log(price) / Math.log(1.0001);
export const alignTick = (tick: number, spacing: number) => Math.round(tick / spacing) * spacing;

export const MIN_SQRT_LIMIT = 4295128740n;
export const MAX_SQRT_LIMIT = 1461446703485210103287273052203988822378723970341n;

/** Token amounts of `liquidity` in a tick range, at a tick. */
export function amountsAt(tick: number, lower: number, upper: number, liquidity: number) {
  const s = Math.pow(1.0001, Math.min(Math.max(tick, lower), upper) / 2);
  const a = Math.pow(1.0001, lower / 2);
  const b = Math.pow(1.0001, upper / 2);
  return { eth: liquidity * (1 / s - 1 / b), usd: liquidity * (s - a) };
}

/** Swap that puts holdings (base units) in a new range's ratio at `tick`, ignoring price impact. */
export function reRatioSwap(eth: number, usd: number, tick: number, lower: number, upper: number) {
  const p = tickToPrice(tick);
  const unit = amountsAt(tick, lower, upper, 1);
  const unitValue = unit.eth * p + unit.usd;
  if (!(unitValue > 0)) return { amount: 0n, zeroForOne: false };
  const total = eth * p + usd;
  const usdTarget = (total * unit.usd) / unitValue;
  if (usd > usdTarget) return { amount: BigInt(Math.floor((usd - usdTarget) * 0.999)), zeroForOne: false };
  const ethTarget = (total * unit.eth) / unitValue;
  return { amount: BigInt(Math.floor(Math.max(0, eth - ethTarget) * 0.999)), zeroForOne: true };
}

/** Signed percentage with a true minus sign, as the design formats every return. */
export function pct(n: number, digits = 2): string {
  const sign = n < 0 ? "−" : n > 0 ? "+" : "";
  return sign + Math.abs(n).toFixed(digits) + "%";
}

/** Unsigned percentage, for fees. */
export function feePct(n: number): string {
  return pct(n).replace("+", "");
}

export function usd(n: number): string {
  return "$" + Math.round(n).toLocaleString("en-US");
}

/** Amounts and prices from the vault. They are in tUSD, a test token, so they carry no "$". */
export const amount = (n?: number) =>
  n === undefined || !Number.isFinite(n) ? "—" : (n < 0 ? "−" : "") + Math.abs(n).toLocaleString("en-US", { maximumFractionDigits: Math.abs(n) < 10 ? 2 : 0 });
export const tusd = (n?: number) => (n === undefined || !Number.isFinite(n) ? "—" : `${amount(n)} tUSD`);
export const num = (n: number, d = 2) => n.toLocaleString("en-US", { minimumFractionDigits: d, maximumFractionDigits: d });
export const signedPct = (n: number, d = 2) => (n < 0 ? "−" : "") + Math.abs(n).toFixed(d) + "%";

export function until(seconds: number) {
  const x = Math.max(0, Math.round(seconds));
  if (x < 60) return `${x}s`;
  if (x < 3600) return `${Math.ceil(x / 60)}m`;
  return `${Math.floor(x / 3600)}h ${Math.round((x % 3600) / 60)}m`;
}
export function ago(seconds: number) {
  if (seconds < 60) return "now";
  if (seconds < 3600) return `${Math.floor(seconds / 60)}m`;
  if (seconds < 86400) return `${Math.floor(seconds / 3600)}h`;
  return `${Math.floor(seconds / 86400)}d`;
}

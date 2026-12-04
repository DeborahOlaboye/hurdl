import { useEffect, useState } from "react";
import { parseEther } from "viem";
import s from "./app.module.css";
import { explain, type Call, type VaultCtx } from "./useVault";
import { composition, pendingFee } from "./VaultTab";
import { amount, tusd, num, signedPct } from "./format";
import { ADDR, client, hookAbi, lensAbi, tokenAbi } from "@/lib/chain";
import { tickToPrice, toNum } from "@/lib/math";
import type { Vault } from "@/lib/vault";

const PLENTY = 10n ** 30n;
/** Extra allowance on each token's maximum. Without it, a few wei of rounding dust in the vault
 * leaves a 1% margin of zero and the hook sizes the deposit to zero shares. Only what the vault
 * needs is transferred. */
const DUST = 10n ** 12n;

function parse(x: string): bigint {
  try {
    const v = parseEther(x.trim() as `${number}`);
    return v > 0n ? v : 0n;
  } catch {
    return 0n;
  }
}

export function DepositTab({ ctx, v }: { ctx: VaultCtx; v: Vault }) {
  const [mode, setMode] = useState<"deposit" | "withdraw">("deposit");
  const nav = v.snap.referenceOk ? toNum(v.snap.nav) : undefined;
  const frac = v.snap.totalSupply > 0n ? toNum(v.shares) / toNum(v.snap.totalSupply) : 0;

  return (
    <div className={s.split}>
      <div>
        <div className={s.seg}>
          <button type="button" aria-pressed={mode === "deposit"} className={`${s.segBtn} ${mode === "deposit" ? s.segOn : ""}`} onClick={() => setMode("deposit")}>
            Deposit
          </button>
          <button type="button" aria-pressed={mode === "withdraw"} className={`${s.segBtn} ${mode === "withdraw" ? s.segOn : ""}`} onClick={() => setMode("withdraw")}>
            Withdraw
          </button>
        </div>
        {mode === "deposit" ? <Deposit ctx={ctx} v={v} /> : <Withdraw ctx={ctx} v={v} />}
      </div>
      <div className={s.panel}>
        <div className={s.cell}>
          <div className={s.kicker}>Your position</div>
          {ctx.user ? (
            <>
              <div className={s.pos34}>{nav === undefined ? "—" : tusd(nav * frac)}</div>
              <div className={s.small}>
                {num(toNum(v.shares))} shares · {signedPct(frac * 100, 3)} of vault
              </div>
            </>
          ) : (
            <p>Connect a wallet to see your position.</p>
          )}
        </div>
        <div className={s.cell}>
          <div className={s.b}>Exit is always open</div>
          <p>No pause, oracle outage, gate or freeze blocks a withdrawal. If the reference price is unavailable, the withdrawal skips fee settlement instead of reverting.</p>
        </div>
        <div className={s.cell}>
          <div className={s.b}>Fair entry</div>
          <p>Your tokens join the HODL basket, scaled so it grows by the same factor as the vault. You neither inherit nor dilute the current index.</p>
        </div>
        <div className={s.cell}>
          <div className={s.b}>Rounds toward the vault</div>
          <p>Token requirements round up, withdrawals round down.</p>
        </div>
      </div>
    </div>
  );
}

function Deposit({ ctx, v }: { ctx: VaultCtx; v: Vault }) {
  const [ethIn, setEthIn] = useState("1");
  const [usdIn, setUsdIn] = useState("3000");
  const [preview, setPreview] = useState<{ shares: bigint; eth: bigint; usd: bigint }>();
  const c = composition(v);
  // The vault takes its current mix. Holding almost no tETH, a deposit is sized in tUSD instead.
  const byUsd = v.snap.totalSupply > 0n && c.eth * tickToPrice(v.snap.spotTick) <= 0.001 * (c.usd + 1);
  const amount = parse(byUsd ? usdIn : ethIn);

  useEffect(() => {
    if (amount === 0n) return setPreview(undefined);
    let live = true;
    const id = setTimeout(async () => {
      try {
        const args = byUsd ? ([ADDR.hook, PLENTY, amount] as const) : ([ADDR.hook, amount, PLENTY] as const);
        const [shares, eth, usd] = await client.readContract({ address: ADDR.lens, abi: lensAbi, functionName: "previewDeposit", args });
        if (live) setPreview(shares > 0n ? { shares, eth, usd } : undefined);
      } catch {
        if (live) setPreview(undefined);
      }
    }, 250);
    return () => {
      live = false;
      clearTimeout(id);
    };
  }, [amount, byUsd, v]);

  const value = preview && toNum(preview.eth) * tickToPrice(v.snap.referenceOk ? v.snap.referenceTick : v.snap.spotTick) + toNum(preview.usd);
  const gated = !/^0x0{40}$/.test(v.config.depositGate);
  const wideSpot = v.snap.referenceOk && Math.abs(v.snap.spotTick - v.snap.referenceTick) > v.config.maxSpotDeviation;
  // Headroom for price movement between the preview and the transaction.
  const max0 = preview ? (preview.eth * 101n) / 100n + DUST : 0n;
  const max1 = preview ? (preview.usd * 101n) / 100n + DUST : 0n;
  const short = !!ctx.user && !!preview && (v.ethBal < max0 || v.usdBal < max1);

  const submit = async () => {
    if (!ctx.user || !preview) return ctx.connect();
    try {
      const [a0, a1] = await Promise.all(
        [ADDR.tETH, ADDR.tUSD].map((address) => client.readContract({ address, abi: tokenAbi, functionName: "allowance", args: [ctx.user!, ADDR.hook] })),
      );
      const calls: Call[] = [];
      if (a0 < max0) calls.push({ address: ADDR.tETH, abi: tokenAbi, functionName: "approve", args: [ADDR.hook, max0] });
      if (a1 < max1) calls.push({ address: ADDR.tUSD, abi: tokenAbi, functionName: "approve", args: [ADDR.hook, max1] });
      calls.push({ address: ADDR.hook, abi: hookAbi, functionName: "deposit", args: [max0, max1, (preview.shares * 98n) / 100n, ctx.user] });
      await ctx.send("Deposit", calls);
    } catch (e) {
      ctx.setMessage({ head: "Deposit failed.", text: explain(e) });
    }
  };

  const faucet = () =>
    ctx.send("Test tokens", [
      { address: ADDR.tETH, abi: tokenAbi, functionName: "mint", args: [ctx.user, parseEther("10")] },
      { address: ADDR.tUSD, abi: tokenAbi, functionName: "mint", args: [ctx.user, parseEther("30000")] },
    ]);

  const note = !v.snap.referenceOk
    ? "Deposits wait until the reference price has a full window of history."
    : wideSpot
      ? "Deposits wait while spot is too far from the reference. Withdrawals stay open."
      : short
        ? "Your wallet does not hold enough test tokens for this deposit."
        : byUsd
          ? "The vault holds only tUSD right now, so the deposit is sized in tUSD."
          : "Priced pro rata against position liquidity and idle balances, not spot.";
  const blocked = ctx.busy || (!!ctx.user && (!preview || short || !v.snap.referenceOk || !!wideSpot));

  return (
    <div className={s.form}>
      <label className={s.field}>
        <span className={s.fieldLabel}>{byUsd ? "tUSD" : "tETH"}</span>
        <input
          className={s.input}
          value={byUsd ? usdIn : ethIn}
          inputMode="decimal"
          onChange={(e) => (byUsd ? setUsdIn(e.target.value) : setEthIn(e.target.value))}
        />
      </label>
      <label className={s.field}>
        <span className={s.fieldLabel}>{byUsd ? "tETH" : "tUSD"} · matched to the vault’s token mix</span>
        <input
          className={`${s.input} ${s.inputDash}`}
          readOnly
          value={!preview ? "—" : byUsd ? "None needed: the vault holds no tETH" : num(toNum(preview.usd))}
        />
      </label>
      <div className={s.rule2}>
        <Line label={v.snap.referenceOk ? "Deposit value at reference" : "Deposit value at spot"} value={tusd(value)} />
        <Line label="Shares minted (estimate)" value={preview ? num(toNum(preview.shares)) : "—"} />
        <Line label="Basket grows by" value={preview && v.snap.totalSupply > 0n ? "×" + (1 + toNum(preview.shares) / toNum(v.snap.totalSupply)).toFixed(5) : "—"} />
        <Line label="Deposit gate" value={gated ? "On · checked on-chain" : "Open · no gate set"} />
        {ctx.user && <Line label="Wallet" value={`${num(toNum(v.ethBal), 2)} tETH · ${num(toNum(v.usdBal), 0)} tUSD`} />}
      </div>
      <button type="button" className={s.cta} disabled={blocked} onClick={() => void submit()}>
        {ctx.user ? "Deposit" : "Connect wallet to deposit"} <span>→</span>
      </button>
      <div className={s.small}>{note}</div>
      {ctx.user && (
        <div className={s.chips}>
          <button type="button" className={s.chip} disabled={ctx.busy} onClick={() => void faucet()}>
            Get 10 tETH + 30,000 tUSD (free test tokens)
          </button>
        </div>
      )}
    </div>
  );
}

function Withdraw({ ctx, v }: { ctx: VaultCtx; v: Vault }) {
  const [pctOut, setPct] = useState(25);
  const shares = (v.shares * BigInt(pctOut)) / 100n;
  const c = composition(v);
  const f = v.snap.totalSupply > 0n ? toNum(shares) / toNum(v.snap.totalSupply) : 0;
  const out = { eth: c.eth * f, usd: c.usd * f };
  const floor = (x: number) => BigInt(Math.floor(x * 0.98 * 1e18));

  return (
    <div className={s.form}>
      <div className={s.secHead} style={{ marginBottom: 0 }}>
        <span className={s.fieldLabel}>Share of your position</span>
        <span className={s.pos34}>{pctOut}%</span>
      </div>
      <input className={s.range} type="range" min={1} max={100} value={pctOut} aria-label="Share of your position to withdraw" onChange={(e) => setPct(Number(e.target.value))} />
      <div className={s.chips}>
        {[25, 50, 75, 100].map((p) => (
          <button key={p} type="button" className={s.chip} onClick={() => setPct(p)}>
            {p}%
          </button>
        ))}
      </div>
      <div className={s.rule2}>
        <Line label="Shares burned" value={num(toNum(shares))} />
        <Line label="You receive (estimate)" value={`${num(out.eth, 3)} tETH + ${num(out.usd, 0)} tUSD`} />
        <Line label="Vault fee settled first" value={v.snap.referenceOk ? tusd(pendingFee(v)) : "Skipped · no reference"} />
      </div>
      <button
        type="button"
        className={s.ctaLine}
        disabled={ctx.busy || (!!ctx.user && shares === 0n)}
        onClick={() =>
          ctx.user ? void ctx.send("Withdrawal", [{ address: ADDR.hook, abi: hookAbi, functionName: "withdraw", args: [shares, floor(out.eth), floor(out.usd), ctx.user] }]) : void ctx.connect()
        }
      >
        {ctx.user ? "Withdraw" : "Connect wallet to withdraw"} <span>→</span>
      </button>
      {ctx.user && v.shares === 0n && <div className={s.small}>This wallet holds no vault shares.</div>}
    </div>
  );
}

function Line({ label, value }: { label: string; value: string }) {
  return (
    <div className={s.line}>
      <span className={s.muted}>{label}</span>
      <b>{value}</b>
    </div>
  );
}

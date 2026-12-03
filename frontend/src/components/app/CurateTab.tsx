import { useEffect, useState } from "react";
import { BaseError, ContractFunctionRevertedError } from "viem";
import s from "./app.module.css";
import type { VaultCtx } from "./useVault";
import { composition, priceWindow } from "./VaultTab";
import { amount, tusd, num, signedPct, until } from "./format";
import { ADDR, TICK_SPACING, client, hookAbi } from "@/lib/chain";
import { MAX_SQRT_LIMIT, MIN_SQRT_LIMIT, alignTick, priceToTick, reRatioSwap, tickToPrice, toNum } from "@/lib/math";
import type { Vault } from "@/lib/vault";

type Params = { tickLower: number; tickUpper: number; swapAmountSpecified: bigint; zeroForOne: boolean; sqrtPriceLimitX96: bigint };
type Sim = { ok: boolean; name?: string; args?: readonly unknown[]; params: Params; swapped: boolean };

/** Ask the hook, from the curator's address, whether it would accept this rebalance. */
async function ask(v: Vault, params: Params): Promise<{ ok: boolean; name?: string; args?: readonly unknown[] }> {
  try {
    await client.simulateContract({ address: ADDR.hook, abi: hookAbi, functionName: "rebalance", args: [params], account: v.config.manager });
    return { ok: true };
  } catch (e) {
    const r = e instanceof BaseError ? e.walk((x) => x instanceof ContractFunctionRevertedError) : undefined;
    if (r instanceof ContractFunctionRevertedError && r.data) return { ok: false, name: r.data.errorName, args: r.data.args };
    return { ok: false, name: "Unavailable" };
  }
}

export function CurateTab({ ctx, v }: { ctx: VaultCtx; v: Vault }) {
  const ref = v.snap.referenceOk ? v.snap.referenceTick : v.snap.spotTick;
  const [loIn, setLo] = useState(() => String(Math.round(tickToPrice(ref) * 0.95)));
  const [hiIn, setHi] = useState(() => String(Math.round(tickToPrice(ref) * 1.05)));
  const [sim, setSim] = useState<Sim>();

  const loP = Number(loIn);
  const hiP = Number(hiIn);
  const valid = loP > 0 && hiP > loP && Number.isFinite(hiP);
  const lower = valid ? alignTick(priceToTick(loP), TICK_SPACING) : 0;
  const upper = valid ? alignTick(priceToTick(hiP), TICK_SPACING) : 0;
  const usable = valid && upper > lower;

  useEffect(() => {
    setSim(undefined);
    if (!usable) return;
    let live = true;
    const id = setTimeout(async () => {
      const c = composition(v);
      const swap = reRatioSwap(c.eth * 1e18, c.usd * 1e18, v.snap.spotTick, lower, upper);
      const base = { tickLower: lower, tickUpper: upper, zeroForOne: swap.zeroForOne, sqrtPriceLimitX96: swap.zeroForOne ? MIN_SQRT_LIMIT : MAX_SQRT_LIMIT };
      const withSwap = { ...base, swapAmountSpecified: -swap.amount };
      const first = await ask(v, withSwap);
      let result: Sim = { ...first, params: withSwap, swapped: swap.amount > 0n };
      if (!first.ok && swap.amount > 0n && (first.name === "RebalanceTooCostly" || first.name === "SpotDeviatesFromReference")) {
        const bare = { ...base, swapAmountSpecified: 0n };
        const second = await ask(v, bare);
        if (second.ok) result = { ok: true, params: bare, swapped: false, name: first.name, args: first.args };
      }
      if (live) setSim(result);
    }, 350);
    return () => {
      live = false;
      clearTimeout(id);
    };
  }, [lower, upper, usable, v]);

  const width = upper - lower;
  const center = Math.trunc((lower + upper) / 2);
  const slack = v.config.maxCenterDeviation + Math.floor(width / 4);
  const last = Number(v.snap.lastRebalance);
  const wait = last === 0 ? 0 : last + v.config.minRebalanceInterval - v.now;
  const frozenFor = Number(v.snap.frozenUntil) - v.now;
  const costly = sim?.name === "RebalanceTooCostly";
  const costText = costly && sim?.args ? `${num(toNum(sim.args[0] as bigint))} cost vs ${num(toNum(sim.args[1] as bigint))} tUSD allowed` : "";
  const g3: "Pass" | "Fail" | "—" = !sim ? "—" : sim.ok ? "Pass" : costly ? "Fail" : "—";

  const checks: { id: string; name: string; detail: string; status: "Pass" | "Fail" | "—" }[] = [
    { id: "G1", name: "Minimum range width", detail: usable ? `${width} ticks · minimum ${v.config.minWidth}` : "Enter a range", status: !usable ? "—" : width >= v.config.minWidth ? "Pass" : "Fail" },
    { id: "G2", name: "Minimum time between rebalances", detail: wait > 0 ? `Opens in ${until(wait)} · minimum ${until(v.config.minRebalanceInterval)}` : `Open · minimum ${until(v.config.minRebalanceInterval)}`, status: wait > 0 ? "Fail" : "Pass" },
    {
      id: "G3",
      name: "Cost within fees since last rebalance",
      detail: !sim ? "Asking the hook…" : sim.ok ? (costly ? `Passes without a swap; with one: ${costText}` : "The hook accepts this move") : costly ? costText : "The hook stops at an earlier check",
      status: g3,
    },
    {
      id: "G4",
      name: "Reference inside, centre near it",
      detail: usable ? `Centre ${Math.abs(center - ref)} ticks from reference · max ${slack}` : "Enter a range",
      status: !usable || !v.snap.referenceOk ? "—" : ref >= lower && ref < upper && Math.abs(center - ref) <= slack ? "Pass" : "Fail",
    },
    { id: "G5", name: "Own pool only", detail: "The hook can only address its own pool", status: "Pass" },
  ];
  const passed = checks.filter((c) => c.status === "Pass").length;

  const isCurator = !!ctx.user && ctx.user.toLowerCase() === v.config.manager.toLowerCase();
  const can = isCurator && !!sim?.ok && !ctx.busy;
  const note = !usable
    ? "Enter a lower price below the upper price."
    : frozenFor > 0
      ? `Curator frozen by the sentinel for ${until(frozenFor)}.`
      : sim?.name === "SpotDeviatesFromReference" && !sim.ok
        ? "Blocked by the deviation guard: spot, or the re-ratio swap, is too far from the reference."
        : sim?.ok
          ? `${isCurator ? "" : "Only the curator’s wallet can send this. "}${sim.swapped ? "Includes a swap to the range’s token ratio." : sim.name ? "The swap would be rejected, so this moves the range without one and leaves the excess idle." : "No swap needed."}`
          : isCurator
            ? (sim?.name ?? "Asking the hook…")
            : "Connect the curator’s wallet to rebalance.";

  const w = priceWindow(v, usable ? [loP, hiP] : []);
  return (
    <div className={s.split}>
      <div>
        <div className={s.h22}>Propose a new range</div>
        <p className={s.intro}>The hook removes liquidity, swaps to the new ratio and re-adds it in one unlock. Every limit is checked on-chain.</p>
        <div className={s.pair}>
          <label className={s.field}>
            <span className={s.fieldLabel}>Lower price · tUSD per tETH</span>
            <input className={s.input} value={loIn} inputMode="decimal" onChange={(e) => setLo(e.target.value)} />
          </label>
          <label className={s.field}>
            <span className={s.fieldLabel}>Upper price · tUSD per tETH</span>
            <input className={s.input} value={hiIn} inputMode="decimal" onChange={(e) => setHi(e.target.value)} />
          </label>
        </div>
        <div className={s.chips} style={{ marginTop: 12 }}>
          {[0.02, 0.03, 0.05, 0.1].map((x) => (
            <button
              key={x}
              type="button"
              className={s.chip}
              onClick={() => {
                setLo(String(Math.round(tickToPrice(ref) * (1 - x))));
                setHi(String(Math.round(tickToPrice(ref) * (1 + x))));
              }}
            >
              ±{x * 100}% on ref
            </button>
          ))}
        </div>
        <div className={s.bar} style={{ height: 44, marginTop: 24 }}>
          <div className={s.barFill} style={{ left: w.at(tickToPrice(v.snap.tickLower)), width: w.span(tickToPrice(v.snap.tickLower), tickToPrice(v.snap.tickUpper)), border: "2px dashed var(--fg)" }} />
          {usable && <div className={s.barFill} style={{ top: 8, bottom: 8, left: w.at(tickToPrice(lower)), width: w.span(tickToPrice(lower), tickToPrice(upper)), background: "var(--acc)" }} />}
          {v.snap.referenceOk && <div className={s.tick} style={{ left: w.at(tickToPrice(ref)), background: "var(--fg)" }} />}
        </div>
        <div className={s.axis}>
          <span>{amount(w.lo)}</span>
          <span>Dashed: current · Solid: proposed</span>
          <span>{amount(w.hi)}</span>
        </div>
        <button
          type="button"
          className={s.cta}
          style={{ marginTop: 24 }}
          disabled={!can}
          onClick={() => sim && void ctx.send("Rebalance", [{ address: ADDR.hook, abi: hookAbi, functionName: "rebalance", args: [sim.params] }])}
        >
          {sim && !sim.ok ? "Blocked by the hook" : "Rebalance"} <span>→</span>
        </button>
        <div className={s.small} style={{ marginTop: 8 }}>
          {note}
          {usable && ` Aligned to ${amount(tickToPrice(lower))} – ${amount(tickToPrice(upper))} tUSD.`}
        </div>
      </div>
      <div>
        <div className={s.secHead} style={{ marginBottom: 0 }}>
          <div className={s.h22}>Guardrails</div>
          <div className={`${s.b} ${passed === 5 ? s.accCol : s.accText}`}>{passed} / 5 pass</div>
        </div>
        <div className={s.rule2} style={{ marginTop: 16 }}>
          {checks.map((c) => (
            <div key={c.id} className={s.check}>
              <div className={`${s.checkId} ${c.status === "Fail" ? s.checkFail : ""}`}>{c.id}</div>
              <div>
                <div style={{ fontWeight: 600 }}>{c.name}</div>
                <div className={s.small}>{c.detail}</div>
              </div>
              <div className={`${s.tag} ${c.status === "Fail" ? s.tagFail : c.status === "Pass" ? s.tagPass : ""}`}>{c.status}</div>
            </div>
          ))}
        </div>
        <div className={s.small} style={{ marginTop: 12 }}>
          Deviation guard: spot must sit within {v.config.maxSpotDeviation} ticks (about {signedPct((tickToPrice(v.config.maxSpotDeviation) - 1) * 100, 1)}) of the reference before and after the curator’s swap. G3 allows {v.config.rebalanceCostToleranceBps} bps of vault value on top of the fees earned.
        </div>
      </div>
    </div>
  );
}

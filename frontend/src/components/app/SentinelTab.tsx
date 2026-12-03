import { useState } from "react";
import { isAddress } from "viem";
import s from "./app.module.css";
import type { VaultCtx } from "./useVault";
import { num, until } from "./format";
import { ADDR, LASNA_EXPLORER, POOL_KEY, callbackAbi, hookAbi, swapRouterAbi, tokenAbi } from "@/lib/chain";
import { E18, MAX_SQRT_LIMIT, MIN_SQRT_LIMIT, toNum } from "@/lib/math";
import type { Vault } from "@/lib/vault";

type Config = Vault["config"];
const FIELDS: { key: keyof Config; label: string; show: (c: Config) => string }[] = [
  { key: "performanceFeeBps", label: "Fee rate", show: (c) => `${c.performanceFeeBps / 100}%` },
  { key: "minWidth", label: "G1 min width", show: (c) => `${c.minWidth} ticks` },
  { key: "minRebalanceInterval", label: "G2 cooldown", show: (c) => until(c.minRebalanceInterval) },
  { key: "rebalanceCostToleranceBps", label: "G3 slack", show: (c) => `${c.rebalanceCostToleranceBps} bps` },
  { key: "maxCenterDeviation", label: "G4 centre band", show: (c) => `${c.maxCenterDeviation} ticks` },
  { key: "maxSpotDeviation", label: "Deviation guard", show: (c) => `${c.maxSpotDeviation} ticks` },
  { key: "manager", label: "Curator", show: (c) => short(c.manager) },
  { key: "sentinel", label: "Sentinel", show: (c) => short(c.sentinel) },
  { key: "depositGate", label: "Deposit gate", show: (c) => (/^0x0{40}$/.test(c.depositGate) ? "none" : short(c.depositGate)) },
  { key: "twapWindow", label: "TWAP window", show: (c) => until(c.twapWindow) },
  { key: "freezeDuration", label: "Freeze length", show: (c) => until(c.freezeDuration) },
];
const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`;

const PROPOSALS = {
  fee: { label: "Fee rate", hint: "Percent, 0 to 30", apply: (c: Config, x: string) => whole(x, 100, 0, 3000, (n) => ({ ...c, performanceFeeBps: n })) },
  width: { label: "G1 min width", hint: "Ticks, e.g. 600", apply: (c: Config, x: string) => whole(x, 1, 1, 800_000, (n) => ({ ...c, minWidth: n })) },
  cooldown: { label: "G2 cooldown", hint: "Minutes", apply: (c: Config, x: string) => whole(x, 60, 0, 30 * 86400, (n) => ({ ...c, minRebalanceInterval: n })) },
  slack: { label: "G3 slack", hint: "Basis points, 0 to 50", apply: (c: Config, x: string) => whole(x, 1, 0, 50, (n) => ({ ...c, rebalanceCostToleranceBps: n })) },
  sentinel: { label: "Sentinel", hint: "0x address", apply: (c: Config, x: string) => (isAddress(x.trim()) ? { ...c, sentinel: x.trim() as Config["sentinel"] } : undefined) },
} as const;

function whole(x: string, scale: number, min: number, max: number, make: (n: number) => Config) {
  const n = Math.round(Number(x) * scale);
  return x.trim() !== "" && Number.isFinite(n) && n >= min && n <= max ? make(n) : undefined;
}

export function SentinelTab({ ctx, v }: { ctx: VaultCtx; v: Vault }) {
  const [what, setWhat] = useState<keyof typeof PROPOSALS>("fee");
  const [value, setValue] = useState("");
  const is = (a: string) => !!ctx.user && a.toLowerCase() === ctx.user.toLowerCase();
  const isOwner = is(v.owner);
  const sentinelIsCallback = v.config.sentinel.toLowerCase() === ADDR.callback.toLowerCase();
  const canDeRisk = is(v.cbOwner) && sentinelIsCallback;
  const idle = v.snap.liquidity === 0n;
  const frozenFor = Number(v.snap.frozenUntil) - v.now;
  const r = ctx.reactive;
  const next = PROPOSALS[what].apply(v.config, value);

  const queued = v.pendingEta > 0;
  const wait = v.pendingEta - v.now;
  const changes = queued ? FIELDS.filter((f) => v.config[f.key] !== v.pending[f.key]) : [];

  const push = async (ticks: number) => {
    const zeroForOne = ticks < 0;
    const limit = BigInt(Math.floor(Math.pow(1.0001, (v.snap.spotTick + ticks) / 2) * E18)) * 2n ** 96n / 10n ** 18n;
    const budget = 10n ** 24n;
    const token = zeroForOne ? ADDR.tETH : ADDR.tUSD;
    const frozenBefore = v.snap.frozenUntil;
    const ok = await ctx.send("Sharp move", [
      { address: token, abi: tokenAbi, functionName: "mint", args: [ctx.user, budget] },
      { address: token, abi: tokenAbi, functionName: "approve", args: [ADDR.swapRouter, budget] },
      {
        address: ADDR.swapRouter,
        abi: swapRouterAbi,
        functionName: "swap",
        args: [POOL_KEY, { zeroForOne, amountSpecified: -budget, sqrtPriceLimitX96: limit < MIN_SQRT_LIMIT ? MIN_SQRT_LIMIT : limit > MAX_SQRT_LIMIT ? MAX_SQRT_LIMIT : limit }, { takeClaims: false, settleUsingBurn: false }, "0x"],
      },
    ]);
    if (ok) await ctx.watchDeRisk(frozenBefore);
  };

  return (
    <div className={s.split}>
      <div>
        <div className={s.h22}>Sentinel</div>
        <p className={s.intro}>Can only reduce risk. No power to move funds. {sentinelIsCallback ? "The HurdlCallback contract holds this role." : `Held by ${short(v.config.sentinel)}.`}</p>
        <div className={s.panel}>
          <div className={s.cellRow}>
            <div>
              <div className={s.b}>De-risk</div>
              <div className={s.small}>Pull all liquidity into idle balances and freeze the curator for {until(v.config.freezeDuration)}</div>
            </div>
            <button type="button" className={s.btn} disabled={!canDeRisk || ctx.busy} onClick={() => void ctx.send("De-risk", [{ address: ADDR.callback, abi: callbackAbi, functionName: "ownerDeRisk" }])}>
              {idle ? "Freeze again" : "Pull liquidity"}
            </button>
          </div>
          <div className={s.cellRow}>
            <div>
              <div className={s.b}>Curator freeze</div>
              <div className={s.small}>{frozenFor > 0 ? `Frozen · ${until(frozenFor)} remaining` : "Not frozen"} · only the owner can lift it early</div>
            </div>
            <button type="button" className={s.btnLine} disabled={!isOwner || frozenFor <= 0 || ctx.busy} onClick={() => void ctx.send("Lift freeze", [{ address: ADDR.hook, abi: hookAbi, functionName: "unfreezeManager" }])}>
              Lift freeze
            </button>
          </div>
        </div>
        {!canDeRisk && <div className={s.small} style={{ marginTop: 8 }}>Manual de-risk is limited to the callback contract’s owner. Reactive triggers it automatically.</div>}

        <div className={s.h18} style={{ margin: "32px 0 12px" }}>
          Reactive automation ·{" "}
          <a href={`${LASNA_EXPLORER}/address/${ADDR.reactive}`} target="_blank" rel="noreferrer">
            Lasna
          </a>
        </div>
        <div className={s.rule2}>
          <Row label="Checkpoint schedule" value={r ? r.cron : "—"} />
          <Row label="Checkpoints requested" value={r ? String(r.checkpoints) : "—"} />
          <Row label="De-risks requested" value={r ? String(r.deRisks) : "—"} />
          <Row label="Move detector" value={r ? `${r.threshold} ticks within ${r.window} blocks` : "—"} />
          <Row label="On-chain confirmation" value={`${v.minDev} ticks from reference`} />
          <Row label="Funding" value={r ? `${num(toNum(r.balance))} lREACT · ${num(toNum(r.callbackEth), 4)} ETH` : "—"} />
        </div>
        <div className={s.chips} style={{ marginTop: 16 }}>
          <button type="button" className={s.chip} disabled={!ctx.user || ctx.busy} onClick={() => void push(-400)}>
            Push the price −4% ↓
          </button>
          <button type="button" className={s.chip} disabled={!ctx.user || ctx.busy} onClick={() => void push(400)}>
            Push the price +4% ↑
          </button>
        </div>
        <div className={s.small} style={{ marginTop: 8 }}>A real swap with free test tokens, three wallet confirmations. If the detector fires, the curator is frozen for everyone.</div>
      </div>

      <div>
        <div className={s.h22}>Timelock queue</div>
        <p className={s.intro}>Owner proposals wait {until(v.timelock)} so depositors can leave first. The sentinel role or the owner can cancel one.</p>
        <div className={s.rule2}>
          {!queued && <div className={s.queue}><span className={s.muted}>Nothing queued.</span></div>}
          {queued && (
            <div className={s.queue}>
              <div>
                {changes.length === 0 && <div className={s.b}>No change from the current configuration</div>}
                {changes.map((f) => (
                  <div key={f.key} className={s.b}>
                    {f.label}: {f.show(v.config)} → {f.show(v.pending)}
                  </div>
                ))}
                <div className={s.small}>{wait > 0 ? `Executable in ${until(wait)}` : "Timelock elapsed"}</div>
              </div>
              <div className={s.queueActs}>
                <span className={`${s.tag} ${wait > 0 ? "" : s.tagReady}`}>{wait > 0 ? "Queued" : "Ready"}</span>
                {(isOwner || is(v.config.sentinel)) && (
                  <button type="button" className={s.chip} disabled={ctx.busy} onClick={() => void ctx.send("Cancel", [{ address: ADDR.hook, abi: hookAbi, functionName: "cancelConfig" }])}>
                    {isOwner ? "Cancel" : "Veto"}
                  </button>
                )}
                {wait <= 0 && (
                  <button type="button" className={s.btnDark} disabled={ctx.busy || !ctx.user} onClick={() => void ctx.send("Execute", [{ address: ADDR.hook, abi: hookAbi, functionName: "executeConfig" }])}>
                    Execute
                  </button>
                )}
              </div>
            </div>
          )}
        </div>
        <div className={s.propose}>
          <div>
            <span className={s.b}>New proposal</span> <span className={s.small}>· owner only{queued ? " · replaces the queued one" : ""}</span>
          </div>
          <div className={s.proposeRow}>
            <select className={s.control} value={what} aria-label="Setting to change" onChange={(e) => setWhat(e.target.value as keyof typeof PROPOSALS)}>
              {Object.entries(PROPOSALS).map(([k, p]) => (
                <option key={k} value={k}>
                  {p.label}
                </option>
              ))}
            </select>
            <input className={s.control} value={value} placeholder={PROPOSALS[what].hint} aria-label="New value" onChange={(e) => setValue(e.target.value)} />
          </div>
          <button type="button" className={s.btnDark} disabled={!isOwner || !next || ctx.busy} onClick={() => next && void ctx.send("Proposal", [{ address: ADDR.hook, abi: hookAbi, functionName: "proposeConfig", args: [next] }])}>
            Queue behind timelock <span>→</span>
          </button>
        </div>
      </div>
    </div>
  );
}

function Row({ label, value }: { label: string; value: string }) {
  return (
    <div className={s.line} style={{ fontSize: 14 }}>
      <span className={s.muted}>{label}</span>
      <b>{value}</b>
    </div>
  );
}

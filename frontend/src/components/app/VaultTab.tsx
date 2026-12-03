import s from "./app.module.css";
import type { VaultCtx } from "./useVault";
import { ago, amount, tusd, num, signedPct } from "./format";
import { ADDR, EXPLORER, hookAbi } from "@/lib/chain";
import { amountsAt, tickToPrice, toNum } from "@/lib/math";
import type { Vault, VaultEvent } from "@/lib/vault";

/** Runs of identical events, newest first, so a quiet vault's routine checkpoints take one row. */
function group(events: VaultEvent[]) {
  const out: { first: VaultEvent; count: number; lastTime: number }[] = [];
  for (const ev of events) {
    const prev = out[out.length - 1];
    if (prev && prev.first.kind === ev.kind && prev.first.detail === ev.detail) {
      prev.count++;
      prev.lastTime = ev.time;
    } else out.push({ first: ev, count: 1, lastTime: ev.time });
  }
  return out;
}

export function composition(v: Vault) {
  const a = amountsAt(v.snap.spotTick, v.snap.tickLower, v.snap.tickUpper, Number(v.snap.liquidity));
  return { eth: (a.eth + Number(v.snap.holdings0)) / 1e18, usd: (a.usd + Number(v.snap.holdings1)) / 1e18 };
}

/** Fee a checkpoint would settle now: the fee rate on E's rise above its mark. */
export function pendingFee(v: Vault) {
  const e = toNum(v.snap.alphaIndex) - toNum(v.snap.highWaterMark);
  return Math.max(0, e) * toNum(v.snap.hodl) * (v.config.performanceFeeBps / 10_000);
}

/** A price window for range bars that always contains the range, the spot and the reference. */
export function priceWindow(v: Vault, extra: number[] = []) {
  const xs = [v.snap.tickLower, v.snap.tickUpper, v.snap.spotTick, ...(v.snap.referenceOk ? [v.snap.referenceTick] : [])].map(tickToPrice).concat(extra);
  const lo = Math.min(...xs) * 0.97;
  const hi = Math.max(...xs) * 1.03;
  const at = (p: number) => `${(Math.min(Math.max((p - lo) / (hi - lo), 0), 1) * 100).toFixed(2)}%`;
  const span = (a: number, b: number) => `${(Math.max(0, (Math.min(b, hi) - Math.max(a, lo)) / (hi - lo)) * 100).toFixed(2)}%`;
  return { lo, hi, at, span };
}

export function VaultTab({ ctx, v }: { ctx: VaultCtx; v: Vault }) {
  const ok = v.snap.referenceOk;
  const c = composition(v);
  const nav = ok ? toNum(v.snap.nav) : undefined;
  const hodl = ok ? toNum(v.snap.hodl) : undefined;
  const e = ok ? toNum(v.snap.alphaIndex) : undefined;
  const mark = toNum(v.snap.highWaterMark);
  // Mirrors the hook: no fee is settled while spot is this far from the reference.
  const lagging = ok && Math.abs(v.snap.spotTick - v.snap.referenceTick) > Math.floor(v.config.maxSpotDeviation / 4);
  const idle = v.snap.liquidity === 0n;
  const w = priceWindow(v);
  const lo = tickToPrice(v.snap.tickLower);
  const hi = tickToPrice(v.snap.tickUpper);
  const inRange = v.snap.spotTick >= v.snap.tickLower && v.snap.spotTick < v.snap.tickUpper;

  const pts = [...(ctx.history?.points ?? [])];
  if (nav !== undefined && hodl !== undefined && e !== undefined && v.snap.totalSupply > 0n) pts.push({ time: v.now, nav, hodl, e, mark });
  const start = pts.length ? new Date(pts[0].time * 1000).toLocaleDateString("en-US", { month: "short", day: "numeric" }) : "";

  return (
    <>
      <div className={s.stats}>
        <Stat label="Vault value" big={tusd(nav)} small={`${num(c.eth, 2)} tETH + ${num(c.usd, 0)} tUSD`} />
        <Stat label="HODL basket" big={tusd(hodl)} small={`${num(toNum(v.snap.basket0), 2)} tETH + ${num(toNum(v.snap.basket1), 0)} tUSD`} />
        <Stat
          label="Excess index E"
          big={e === undefined ? "—" : e.toFixed(4)}
          small={e === undefined ? "Reference not ready" : lagging ? "Reference catching up · fee deferred" : `${signedPct((e - 1) * 100)} vs holding`}
          accent
        />
        <Stat label="High-water mark" big={mark.toFixed(4)} small={`Fee rate ${v.config.performanceFeeBps / 100}%`} />
        <Stat label="Pending fee" big={ok && !lagging ? tusd(pendingFee(v)) : "—"} small={lagging ? "Waits for the reference" : "Paid in shares at checkpoint"} />
      </div>

      <div className={s.two}>
        <Chart
          title="Vault vs HODL basket"
          pts={pts}
          lines={[{ get: (p) => p.hodl, name: "Basket", color: "var(--fg)", width: 1.5 }, { get: (p) => p.nav, name: "Vault", color: "var(--acc)", width: 2.5 }]}
          fmt={tusd}
          caption="Deposits and withdrawals move both lines"
          start={start}
        />
        <Chart
          title="Excess index E and mark"
          pts={pts}
          lines={[{ get: (p) => p.mark, name: "HWM", color: "var(--fg)", width: 1.5, dash: true }, { get: (p) => p.e, name: "E", color: "var(--acc)", width: 2.5 }]}
          fmt={(x) => x.toFixed(4)}
          caption="Fee accrues only above the mark"
          start={start}
        />
      </div>

      <div className={s.two}>
        <div>
          <div className={s.h18} style={{ marginBottom: 12 }}>
            Position
          </div>
          <div className={s.posBox}>
            <div className={s.bar} style={{ height: 56 }}>
              <div
                className={s.barFill}
                style={{ left: w.at(lo), width: w.span(lo, hi), background: idle ? "transparent" : "var(--tint)", border: "2px solid color-mix(in srgb, var(--acc) 60%, transparent)" }}
              />
              {ok && <div className={s.tick} style={{ left: w.at(tickToPrice(v.snap.referenceTick)), background: "var(--fg)" }} />}
              <div className={s.tick} style={{ left: w.at(tickToPrice(v.snap.spotTick)), background: "var(--acc)" }} />
            </div>
            <div className={s.axis}>
              <span>{amount(w.lo)}</span>
              <span>{amount((w.lo + w.hi) / 2)} tUSD per tETH</span>
              <span>{amount(w.hi)}</span>
            </div>
            <div className={s.mini}>
              <Mini label="Range" value={`${amount(lo)} – ${amount(hi)} tUSD`} />
              <Mini label="Width" value={signedPct(((hi - lo) / ((hi + lo) / 2)) * 100, 1)} />
              <Mini label="In range" value={idle ? "Idle" : inRange ? "Yes" : "No"} />
              {ctx.user && <Mini label="Your shares" value={num(toNum(v.shares))} />}
            </div>
            <div className={s.legend} style={{ marginTop: 12 }}>
              <span className={s.key}>
                <span className={s.keyBar} style={{ background: "var(--acc)" }} />
                Spot
              </span>
              <span className={s.key}>
                <span className={s.keyBar} style={{ background: "var(--fg)" }} />
                Reference
              </span>
            </div>
          </div>
        </div>

        <div>
          <div className={s.secHead}>
            <div className={s.h18}>Activity</div>
            <button type="button" className={s.linkBtn} disabled={ctx.busy} onClick={() => void ctx.send("Checkpoint", [{ address: ADDR.hook, abi: hookAbi, functionName: "checkpoint" }])}>
              Run checkpoint() →
            </button>
          </div>
          <div className={s.rule2}>
            {!ctx.history && <div className={s.event}><span /><span className={s.muted}>Loading activity…</span></div>}
            {group(ctx.history?.events ?? []).slice(0, 8).map((g) => (
              <div key={g.first.id} className={s.event}>
                <span className={s.muted}>{ago(v.now - g.first.time)}</span>
                <span>
                  <a href={`${EXPLORER}/tx/${g.first.tx}`} target="_blank" rel="noreferrer">
                    <b>
                      {g.first.kind}
                      {g.count > 1 && ` ×${g.count}`}
                    </b>{" "}
                    · {g.first.detail}
                    {g.count > 1 && ` · since ${ago(v.now - g.lastTime)} ago`}
                  </a>
                </span>
              </div>
            ))}
            {ctx.history?.partial && <div className={s.small} style={{ marginTop: 8 }}>The full history could not be loaded, so this list and the charts are incomplete.</div>}
          </div>
        </div>
      </div>
    </>
  );
}

function Stat({ label, big, small, accent }: { label: string; big: string; small: string; accent?: boolean }) {
  return (
    <div className={s.stat}>
      <div className={accent ? s.kickerAcc : s.kicker}>{label}</div>
      <div className={`${s.statBig} ${accent ? s.accCol : ""}`}>{big}</div>
      <div className={s.small}>{small}</div>
    </div>
  );
}

function Mini({ label, value }: { label: string; value: string }) {
  return (
    <div>
      <div className={s.kicker}>{label}</div>
      <b>{value}</b>
    </div>
  );
}

type Pt = { time: number; nav: number; hodl: number; e: number; mark: number };

function Chart(props: { title: string; pts: Pt[]; lines: { get: (p: Pt) => number; name: string; color: string; width: number; dash?: boolean }[]; fmt: (n: number) => string; caption: string; start: string }) {
  const { pts, lines } = props;
  const ys = pts.flatMap((p) => lines.map((l) => l.get(p)));
  const min = Math.min(...ys);
  const max = Math.max(...ys);
  const t0 = pts[0]?.time ?? 0;
  const dt = (pts[pts.length - 1]?.time ?? 0) - t0 || 1;
  const path = (get: (p: Pt) => number) => pts.map((p) => `${(((p.time - t0) / dt) * 1000).toFixed(1)},${(214 - ((get(p) - min) / (max - min || 1)) * 208).toFixed(1)}`).join(" ");
  return (
    <div>
      <div className={s.secHead}>
        <div className={s.h18}>{props.title}</div>
        <div className={s.legend}>
          {[...lines].reverse().map((l) => (
            <span key={l.name} className={s.key}>
              <span className={l.dash ? s.keyDash : s.keyLine} style={l.dash ? undefined : { background: l.color }} />
              {l.name}
            </span>
          ))}
        </div>
      </div>
      <div className={s.chart}>
        {pts.length < 2 ? (
          <div className={s.empty}>The chart starts after the vault’s second checkpoint.</div>
        ) : (
          <>
            <svg viewBox="0 0 1000 220" preserveAspectRatio="none" role="img" aria-label={props.title}>
              {lines.map((l) => (
                <polyline key={l.name} points={path(l.get)} fill="none" stroke={l.color} strokeWidth={l.width} strokeDasharray={l.dash ? "6 5" : undefined} vectorEffect="non-scaling-stroke" />
              ))}
            </svg>
            <div className={s.axisTop}>{props.fmt(max)}</div>
            <div className={s.axisBottom}>{props.fmt(min)}</div>
          </>
        )}
      </div>
      <div className={s.axis}>
        <span>{props.start}</span>
        <span>{props.caption}</span>
        <span>Now</span>
      </div>
    </div>
  );
}

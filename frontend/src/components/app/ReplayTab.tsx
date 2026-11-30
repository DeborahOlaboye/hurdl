import { useState } from "react";
import s from "./app.module.css";
import { signedPct } from "./format";
import { REPLAY, TAKEAWAY, type Tape } from "@/lib/replay";

export function ReplayTab() {
  const [tape, setTape] = useState<Tape>("mirrored");
  const [rate, setRate] = useState(20);
  const k = rate / 20;
  const rows = REPLAY[tape];
  const max = Math.max(...rows.flatMap((r) => [r.navFee, r.alphaFee]));
  return (
    <>
      <div className={s.replayTop}>
        <div>
          <div className={s.h22}>Replay explorer</div>
          <div className={s.intro}>Unichain ETH/USDC 0.05% · Nov 19–26, 2026 · 92,887 swaps in 2,016 five-minute steps · about $360k per vault</div>
        </div>
        <div className={s.replayCtl}>
          <div className={s.seg}>
            {(["mirrored", "real"] as const).map((t) => (
              <button key={t} type="button" aria-pressed={tape === t} className={`${s.segBtn} ${tape === t ? s.segOn : ""}`} onClick={() => setTape(t)}>
                {t === "mirrored" ? "Mirrored +5.4%" : "Real −5.1%"}
              </button>
            ))}
          </div>
          <label className={s.rate}>
            <span className={s.muted}>Fee rate</span>
            <input type="range" min={5} max={40} step={1} value={rate} style={{ width: 140 }} onChange={(e) => setRate(Number(e.target.value))} />
            <b style={{ minWidth: 36 }}>{rate}%</b>
          </label>
        </div>
      </div>
      <div className={s.rule2} style={{ marginTop: 24 }}>
        {rows.map((r) => (
          <div key={r.name} className={s.rRow}>
            <div>
              <div style={{ fontWeight: 800, fontSize: 17 }}>{r.name}</div>
              <div className={s.three}>
                <Cell label="Vault" value={signedPct(r.vault)} />
                <Cell label="HODL" value={signedPct(r.hodl)} />
                <Cell label="Excess" value={(r.excess > 0 ? "+" : "") + signedPct(r.excess)} warn={r.excess < 0} />
              </div>
            </div>
            <div style={{ display: "grid", gap: 10, alignContent: "center" }}>
              <div className={s.feeRow}>
                <span className={s.muted}>NAV mark</span>
                <div className={s.feeTrack}>
                  <div style={{ width: `${((r.navFee / max) * 100).toFixed(1)}%`, background: "var(--fg)" }} />
                </div>
                <b>{signedPct(r.navFee * k)}</b>
              </div>
              <div className={s.feeRow}>
                <span className={s.accText} style={{ fontWeight: 600 }}>
                  Alpha mark
                </span>
                <div className={s.feeTrack}>
                  <div style={{ width: `${((r.alphaFee / max) * 100).toFixed(1)}%`, background: "var(--acc)" }} />
                </div>
                <b className={s.accText}>{signedPct(r.alphaFee * k)}</b>
              </div>
            </div>
          </div>
        ))}
      </div>
      <div className={s.small} style={{ marginTop: 10 }}>
        Fees as a share of starting capital, hourly checkpoints, pools deep enough that price impact is negligible. The replay ran at 20%; other rates scale linearly as an approximation.
      </div>
      <div className={s.take}>
        <div className={s.kickerAcc}>Reading this tape</div>
        <div className={s.h18} style={{ marginTop: 6 }}>
          {TAKEAWAY[tape].head}
        </div>
        <p>{TAKEAWAY[tape].body}</p>
      </div>
    </>
  );
}

function Cell({ label, value, warn }: { label: string; value: string; warn?: boolean }) {
  return (
    <div>
      <div className={s.kicker}>{label}</div>
      <b className={warn ? s.accText : ""}>{value}</b>
    </div>
  );
}

"use client";

import { useState } from "react";
import s from "./landing.module.css";
import { feePct, pct } from "@/lib/format";
import { REPLAY, TAKEAWAY, type Tape } from "@/lib/replay";

export function Replay() {
  const [tape, setTape] = useState<Tape>("mirrored");
  const rows = REPLAY[tape];
  const max = Math.max(...rows.flatMap((r) => [r.navFee, r.alphaFee]));
  const width = (fee: number) => `${((fee / max) * 100).toFixed(1)}%`;

  return (
    <section id="replay" className={s.section}>
      <span className={s.eyebrow}>The proof</span>
      <div className={`${s.headRow} ${s.replayHead}`}>
        <h2 className={`${s.h2} ${s.replayH2}`}>One real week. 92,887 swaps.</h2>
        <div className={s.toggle} role="group" aria-label="Price path">
          <button
            type="button"
            aria-pressed={tape === "mirrored"}
            className={`${s.toggleBtn} ${tape === "mirrored" ? s.toggleBtnOn : ""}`}
            onClick={() => setTape("mirrored")}
          >
            Rising · ETH +5.4%
          </button>
          <button
            type="button"
            aria-pressed={tape === "real"}
            className={`${s.toggleBtn} ${tape === "real" ? s.toggleBtnOn : ""}`}
            onClick={() => setTape("real")}
          >
            Real · ETH −5.1%
          </button>
        </div>
      </div>
      <p className={s.replayIntro}>
        Unichain ETH/USDC 0.05%, Nov 19–26, 2026, with swaps aggregated into five-minute steps. Three $360k Hurdl vaults; both fee rules at 20% on the same hourly
        series. The rising week is the real path mirrored upward.
      </p>

      <div className={s.replayRows}>
        {rows.map((r) => (
          <div key={r.name} className={s.replayRow}>
            <div>
              <div className={s.replayName}>{r.name}</div>
              <div className={s.replayStats}>
                <div>
                  <div className={s.replayStatLabel}>Vault</div>
                  <b className={s.mono}>{pct(r.vault)}</b>
                </div>
                <div>
                  <div className={s.replayStatLabel}>HODL</div>
                  <b className={s.mono}>{pct(r.hodl)}</b>
                </div>
                <div>
                  <div className={s.replayStatLabel}>vs HODL</div>
                  <b className={`${s.mono} ${r.excess < 0 ? s.neg : s.acc}`}>{pct(r.excess)}</b>
                </div>
              </div>
            </div>
            <div className={s.replayBars}>
              <div className={s.replayBarRow}>
                <span className={s.muted}>NAV-mark fee</span>
                <div className={s.barTrack10}>
                  <div className={`${s.barFill10} ${s.fillFg} ${s.replayFill}`} style={{ width: width(r.navFee) }} />
                </div>
                <b className={s.replayBarValue}>{feePct(r.navFee)}</b>
              </div>
              <div className={s.replayBarRow}>
                <span className={s.acc}>Hurdl fee</span>
                <div className={s.barTrack10}>
                  <div className={`${s.barFill10} ${s.fillAcc} ${s.replayFill}`} style={{ width: width(r.alphaFee) }} />
                </div>
                <b className={`${s.replayBarValue} ${s.acc}`}>{feePct(r.alphaFee)}</b>
              </div>
            </div>
          </div>
        ))}
      </div>

      <div className={s.takeaway} aria-live="polite">
        <div className={s.takeawayHead}>{TAKEAWAY[tape].head}</div>
        <p className={s.takeawayBody}>{TAKEAWAY[tape].body}</p>
      </div>
      <p className={s.footnote}>
        Fees as a share of starting capital. Limits: one week plus its mirror; no gas; pools deep enough
        that price impact is negligible. In shallower pools active managers’ returns change; the fee gap does not.
      </p>
    </section>
  );
}

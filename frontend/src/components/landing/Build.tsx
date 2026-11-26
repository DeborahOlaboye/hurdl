import s from "./landing.module.css";
import { DaysLeft } from "./DaysLeft";

const SIZES = [
  ["HurdlHook", "23.1 KB", "96%", true],
  ["HurdlLens", "7.7 KB", "32%", false],
  ["HurdlReactive · Lasna", "3.6 KB", "15%", false],
  ["HurdlCallback", "2.4 KB", "10%", false],
  ["Allowlist + TokenHolder gates", "< 1 KB", "4%", false],
] as const;

/** Test suites as segments of the bar, in accent mixes that fade with suite size. */
const SEGMENTS: [number, string][] = [
  [33, "var(--acc)"],
  [14, "color-mix(in srgb, var(--acc) 70%, var(--bg))"],
  [7, "color-mix(in srgb, var(--acc) 50%, var(--bg))"],
  [6, "color-mix(in srgb, var(--acc) 38%, var(--bg))"],
  [5, "color-mix(in srgb, var(--acc) 28%, var(--bg))"],
  [6, "rgba(255, 255, 255, .2)"],
];

const LEGEND = ["Hook · 33", "Reactive · 14", "TWAP oracle · 7", "Alpha ledger · 6", "Invariants · 5", "Fuzz + sentinel · 6"];

const DONE = [
  "Hook, ledger, guardrails, sentinel, timelock",
  "Reactive contract + Unichain callback",
  "Unit, fuzz, invariant, integration tests",
  "Replay harness and results",
  "Deploy scripts, rehearsed on forks",
];

export function Build() {
  return (
    <section id="build" className={s.section}>
      <span className={s.eyebrow}>The build</span>
      <h2 className={`${s.h2} ${s.buildH2}`}>Shipped, tested, rehearsed.</h2>

      <div className={s.buildGrid}>
        <div className={s.buildCard}>
          <div className={s.buildHead}>
            <b>Contracts</b>
            <span className={s.buildNote}>vs 24 KB limit</span>
          </div>
          <div className={s.sizes}>
            {SIZES.map(([name, size, width, accent]) => (
              <div key={name}>
                <div className={s.sizeHead}>
                  <span>{name}</span>
                  <span className={s.mono}>{size}</span>
                </div>
                <div className={s.barTrack8}>
                  <div className={`${s.barFill8} ${accent ? s.fillAcc : s.fillFg}`} style={{ width }} />
                </div>
              </div>
            ))}
          </div>
        </div>

        <div className={s.buildCard}>
          <div className={s.buildHead}>
            <b>Tests</b>
            <span className={s.buildNoteAcc}>● all passing</span>
          </div>
          <div className={s.testsCount}>71</div>
          <div className={s.stack} aria-hidden>
            {SEGMENTS.map(([flex, background], i) => (
              <div key={i} style={{ flex, background }} />
            ))}
          </div>
          <div className={s.legend}>
            {LEGEND.map((l) => (
              <span key={l}>{l}</span>
            ))}
          </div>
        </div>

        <div className={s.buildCard}>
          <div className={s.buildHead}>
            <b>Status</b>
            <span className={s.countdown}>
              <DaysLeft /> days to Dec 3
            </span>
          </div>
          <div className={s.progress}>
            <div className={s.progressFill} />
          </div>
          <div className={s.checklist}>
            {DONE.map((d) => (
              <div key={d} className={s.checkItem}>
                <span className={s.acc}>✓</span>
                {d}
              </div>
            ))}
            <div className={s.checkItemMuted}>
              <span className={s.glyph}>○</span>Testnet deploy · waiting on funded key
            </div>
            <div className={s.checkItemMuted}>
              <span className={`${s.glyph} ${s.pulseGlyph}`}>◐</span>Frontend · in progress
            </div>
          </div>
        </div>
      </div>
    </section>
  );
}

import s from "./landing.module.css";
import { ADDR, EXPLORER, LASNA_EXPLORER } from "@/lib/chain";

const LIVE = [
  ["HurdlHook", "Unichain Sepolia", ADDR.hook, EXPLORER],
  ["HurdlLens", "Unichain Sepolia", ADDR.lens, EXPLORER],
  ["HurdlCallback", "Unichain Sepolia", ADDR.callback, EXPLORER],
  ["HurdlReactive", "Reactive Lasna", ADDR.reactive, LASNA_EXPLORER],
] as const;

/** Test suites as segments of the bar, in accent mixes that fade with suite size. */
const SEGMENTS: [number, string][] = [
  [34, "var(--acc)"],
  [28, "color-mix(in srgb, var(--acc) 70%, var(--bg))"],
  [8, "color-mix(in srgb, var(--acc) 58%, var(--bg))"],
  [7, "color-mix(in srgb, var(--acc) 48%, var(--bg))"],
  [6, "color-mix(in srgb, var(--acc) 38%, var(--bg))"],
  [5, "color-mix(in srgb, var(--acc) 28%, var(--bg))"],
  [6, "rgba(255, 255, 255, .2)"],
];

const LEGEND = ["Hook · 34", "Reactive · 28", "Deposit gates · 8", "TWAP oracle · 7", "Alpha ledger · 6", "Invariants · 5", "Fuzz + sentinel · 6"];

export function Build() {
  return (
    <section id="build" className={s.section}>
      <span className={s.eyebrow}>The build</span>
      <h2 className={`${s.h2} ${s.buildH2}`}>Shipped, tested, live.</h2>

      <div className={s.buildGrid}>
        <div className={s.buildCard}>
          <b>Live contracts</b>
          <div className={s.contracts}>
            {LIVE.map(([name, network, address, explorer]) => (
              <div key={name} className={s.contract}>
                <div>
                  <div>{name}</div>
                  <div className={s.contractNet}>{network}</div>
                </div>
                <a className={s.mono} href={`${explorer}/address/${address}`} target="_blank" rel="noreferrer" aria-label={`${name} on the block explorer`}>
                  {address.slice(0, 6)}…{address.slice(-4)}
                </a>
              </div>
            ))}
          </div>
        </div>

        <div className={s.buildCard}>
          <div className={s.buildHead}>
            <b>Tests</b>
            <span className={s.buildNoteAcc}>● all passing</span>
          </div>
          <div className={s.testsCount}>94</div>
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
      </div>
    </section>
  );
}

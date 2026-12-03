import { Fragment } from "react";
import s from "./landing.module.css";

const ITEMS = [
  "92,887 real swaps on the tape",
  "79 tests passing",
  "5 on-chain guardrails",
  "0 ways to block an exit",
  "Reactive Network automation",
  "Unichain Sepolia",
];

function Group({ hidden }: { hidden?: boolean }) {
  return (
    <div className={s.marqueeGroup} aria-hidden={hidden || undefined}>
      {ITEMS.map((item) => (
        <Fragment key={item}>
          <span>{item}</span>
          <span className={s.acc}>✦</span>
        </Fragment>
      ))}
    </div>
  );
}

/** The content runs twice so translating by -50% loops without a seam. */
export function Marquee() {
  return (
    <div className={s.marquee}>
      <div className={s.marqueeTrack}>
        <Group />
        <Group hidden />
      </div>
    </div>
  );
}

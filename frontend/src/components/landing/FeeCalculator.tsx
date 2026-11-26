"use client";

import { useState } from "react";
import s from "./landing.module.css";
import { pct, usd } from "@/lib/format";

const CAPITAL = 100_000;

/**
 * What a manager would take on $100k under a fee on vault value versus Hurdl's fee on alpha.
 * alpha = (1 + vault) / (1 + hodl) - 1, and the alpha fee is charged on the excess over the
 * HODL benchmark's value: max(0, alpha) * rate * capital * (1 + hodl).
 */
export function FeeCalculator() {
  const [vault, setVault] = useState(30);
  const [hodl, setHodl] = useState(34);
  const [rate, setRate] = useState(20);

  const r = rate / 100;
  const navFee = Math.max(0, vault / 100) * r * CAPITAL;
  const alpha = (1 + vault / 100) / (1 + hodl / 100) - 1;
  const alphaFee = Math.max(0, alpha) * r * CAPITAL * (1 + hodl / 100);
  const max = Math.max(navFee, alphaFee, 1);

  const verdict =
    alpha <= 0
      ? navFee > 0
        ? `The vault lagged holding — a typical manager still takes ${usd(navFee)}. Hurdl’s curator takes nothing.`
        : "Nobody beat holding, nobody gets paid."
      : `The curator beat holding by ${pct(alpha * 100)}. They’re paid on that — not on the market’s move.`;

  return (
    <div id="calc" className={s.calc}>
      <div>
        <div className={s.eyebrow}>Fee calculator</div>
        <div className={s.calcTitle}>What would your manager take?</div>
        <div className={s.sliders}>
          <Slider label="Vault return" value={vault} display={pct(vault, 0)} min={-20} max={50} onChange={setVault} />
          <Slider label="If you’d just held" value={hodl} display={pct(hodl, 0)} min={-20} max={50} onChange={setHodl} />
          <Slider
            label="Performance fee · on $100k"
            value={rate}
            display={`${rate}%`}
            min={5}
            max={40}
            onChange={setRate}
          />
        </div>
      </div>

      <div className={s.calcResults}>
        <div className={s.resultTile}>
          <div className={s.resultHead}>
            <span className={`${s.resultLabel} ${s.muted}`}>Typical vault · fee on value</span>
            <span className={s.resultValue}>{usd(navFee)}</span>
          </div>
          <div className={`${s.barTrack10} ${s.resultBar}`}>
            <div className={`${s.barFill10} ${s.fillFg} ${s.calcFill}`} style={{ width: `${((navFee / max) * 100).toFixed(1)}%` }} />
          </div>
        </div>
        <div className={s.resultTileAcc}>
          <div className={s.resultHead}>
            <span className={s.resultLabel}>Hurdl · fee on alpha only</span>
            <span className={`${s.resultValue} ${s.acc}`}>{usd(alphaFee)}</span>
          </div>
          <div className={`${s.barTrack10} ${s.resultBar}`}>
            <div className={`${s.barFill10} ${s.fillAcc} ${s.calcFill}`} style={{ width: `${((alphaFee / max) * 100).toFixed(1)}%` }} />
          </div>
        </div>
        <div className={s.verdict} aria-live="polite">
          {verdict}
        </div>
      </div>
    </div>
  );
}

function Slider(props: {
  label: string;
  value: number;
  display: string;
  min: number;
  max: number;
  onChange: (v: number) => void;
}) {
  return (
    <label className={s.slider}>
      <span className={s.sliderHead}>
        <span className={s.muted}>{props.label}</span>
        <b className={s.sliderValue}>{props.display}</b>
      </span>
      <input
        type="range"
        min={props.min}
        max={props.max}
        step={1}
        value={props.value}
        onChange={(e) => props.onChange(Number(e.target.value))}
      />
    </label>
  );
}

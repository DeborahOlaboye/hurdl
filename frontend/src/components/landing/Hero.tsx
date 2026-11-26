import Link from "next/link";
import s from "./landing.module.css";
import { APP_HREF } from "./links";

export function Hero() {
  return (
    <header id="top" className={s.hero}>
      <div className={s.heroLeft}>
        <span className={s.chip}>
          <span className={`${s.dot} ${s.chipDot}`} />
          Uniswap v4 hook · UHI11
        </span>
        <h1 className={s.h1}>
          <span>Beat HODL</span>
          <span className={s.h1Muted}>or earn</span>
          <span className={s.h1Acc}>nothing.</span>
        </h1>
        <p className={s.lead}>
          Hurdl pools your tokens into one curated Uniswap position. The curator gets paid only on returns above what
          you’d have had by simply holding. Every move is bounded on-chain, and you can always walk away.
        </p>
        <div className={s.heroButtons}>
          <Link href={APP_HREF} className={s.btnPrimary}>
            Open the vault <span aria-hidden className={s.glyph}>→</span>
          </Link>
          <a href="#calc" className={s.btnSecondary}>
            Try the fee calculator
          </a>
        </div>
      </div>

      <div className={s.raceCard}>
        <div className={s.raceHead}>
          <div className={s.raceTitle}>Live race · ETH/USDC vault</div>
          <div className={s.raceLive}>
            <span className={`${s.dot} ${s.raceLiveDot}`} />
            checkpointing
          </div>
        </div>
        <div className={s.track} aria-hidden>
          <div className={`${s.lane} ${s.laneTop}`}>
            <span className={`${s.laneLabel} ${s.laneLabelAcc}`}>VAULT</span>
            <div className={`${s.runner} ${s.runnerVault}`} />
          </div>
          <div className={s.lane}>
            <span className={`${s.laneLabel} ${s.laneLabelMuted}`}>HODL PACER</span>
            <div className={`${s.runner} ${s.runnerPacer}`} />
          </div>
        </div>
        <div className={s.raceStats}>
          <div className={s.raceStat}>
            <div className={s.raceStatLabel}>Excess index</div>
            <div className={`${s.raceStatValue} ${s.acc}`}>1.0137</div>
          </div>
          <div className={s.raceStat}>
            <div className={s.raceStatLabel}>The hurdle</div>
            <div className={s.raceStatValue}>1.0098</div>
          </div>
          <div className={s.raceStat}>
            <div className={s.raceStatLabel}>Fee earned</div>
            <div className={s.raceStatValue}>$264</div>
          </div>
        </div>
        <div className={s.raceNote}>
          <span className={s.raceNoteE}>E</span>
          <span>= vault ÷ HODL basket. Price moves hit both, so only the curator’s skill moves E. Fees only above the hurdle.</span>
        </div>
      </div>
    </header>
  );
}

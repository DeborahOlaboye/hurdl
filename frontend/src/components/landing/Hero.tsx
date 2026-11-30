import Link from "next/link";
import s from "./landing.module.css";
import { APP_HREF } from "./links";
import { LiveRace } from "./LiveRace";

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

      <LiveRace />
    </header>
  );
}

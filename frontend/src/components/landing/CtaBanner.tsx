import Link from "next/link";
import s from "./landing.module.css";
import { APP_HREF } from "./links";

export function CtaBanner() {
  return (
    <section className={s.ctaSection}>
      <div className={s.banner}>
        <div className={s.bannerLines} aria-hidden />
        <div className={s.bannerInner}>
          <div className={s.bannerText}>
            Pay for alpha.
            <br />
            Not for the market.
          </div>
          <div className={s.bannerButtons}>
            <Link href={APP_HREF} className={s.btnDark}>
              Open the vault <span aria-hidden className={s.glyph}>→</span>
            </Link>
            <a href="#how" className={s.btnOutline}>
              Read how it works
            </a>
          </div>
        </div>
      </div>
    </section>
  );
}

export function Footer() {
  return (
    <footer className={s.footer}>
      <span>hurdl · UHI11 Hookathon · Active Management &amp; Curation</span>
      <span>Uniswap v4 · OpenZeppelin Hooks v1.2.1 · Reactive Network · Unichain Sepolia</span>
    </footer>
  );
}

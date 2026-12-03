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
          </div>
        </div>
      </div>
    </section>
  );
}

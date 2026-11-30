import Link from "next/link";
import s from "./landing.module.css";
import { APP_HREF } from "./links";

const LINKS = [
  ["#problem", "Problem"],
  ["#how", "How it works"],
  ["#guardrails", "Guardrails"],
  ["#replay", "Replay"],
  ["#build", "Build"],
] as const;

export function Logo({ href = "#top" }: { href?: string }) {
  return (
    <a href={href} className={s.logo}>
      <span className={s.logoMark} aria-hidden>
        <span className={s.logoBarA} />
        <span className={s.logoBarB} />
      </span>
      hurdl
    </a>
  );
}

/** `home` prefixes the section links, for pages other than the landing page. */
export function Nav({ home = "" }: { home?: string }) {
  return (
    <nav className={s.nav}>
      <div className={s.navInner}>
        <Logo href={home || "#top"} />
        <div className={s.navLinks}>
          {LINKS.map(([href, label]) => (
            <a key={href} href={home + href} className={s.navLink}>
              {label}
            </a>
          ))}
        </div>
        <Link href={APP_HREF} className={s.navCta}>
          Launch app <span aria-hidden className={s.glyph}>↗</span>
        </Link>
      </div>
    </nav>
  );
}

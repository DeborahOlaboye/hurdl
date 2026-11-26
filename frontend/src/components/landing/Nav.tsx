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

export function Nav() {
  return (
    <nav className={s.nav}>
      <div className={s.navInner}>
        <Logo />
        <div className={s.navLinks}>
          {LINKS.map(([href, label]) => (
            <a key={href} href={href} className={s.navLink}>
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

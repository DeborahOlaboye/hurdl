import Link from "next/link";
import s from "@/components/landing/landing.module.css";
import { Footer } from "@/components/landing/CtaBanner";
import { Nav } from "@/components/landing/Nav";

export default function NotFound() {
  return (
    <div data-accent="lilac" className={s.root}>
      <div className={s.grain} aria-hidden />
      <div className={s.orb} aria-hidden />
      <Nav home="/" />
      <header className={s.hero}>
        <div className={s.heroLeft}>
          <span className={s.chip}>404</span>
          <h1 className={s.h1}>
            <span>This page</span>
            <span className={s.h1Acc}>isn’t here.</span>
          </h1>
          <div className={s.heroButtons}>
            <Link href="/" className={s.btnPrimary}>
              Back to the start
            </Link>
            <Link href="/app" className={s.btnSecondary}>
              Open the vault
            </Link>
          </div>
        </div>
      </header>
      <Footer />
    </div>
  );
}

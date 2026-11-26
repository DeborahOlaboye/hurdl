import s from "@/components/landing/landing.module.css";
import { Nav } from "@/components/landing/Nav";
import { Hero } from "@/components/landing/Hero";
import { Marquee } from "@/components/landing/Marquee";
import { Problem } from "@/components/landing/Problem";
import { HowItWorks } from "@/components/landing/HowItWorks";
import { Guardrails } from "@/components/landing/Guardrails";
import { Replay } from "@/components/landing/Replay";
import { Build } from "@/components/landing/Build";
import { CtaBanner, Footer } from "@/components/landing/CtaBanner";

/** Accent options: lilac (default), azure, aqua, lime. */
const ACCENT = "lilac";

export default function Home() {
  return (
    <div data-accent={ACCENT} className={s.root}>
      <div className={s.grain} aria-hidden />
      <div className={s.orb} aria-hidden />
      <Nav />
      <Hero />
      <Marquee />
      <main className={s.main}>
        <Problem />
        <HowItWorks />
        <Guardrails />
        <Replay />
        <Build />
        <CtaBanner />
      </main>
      <Footer />
    </div>
  );
}

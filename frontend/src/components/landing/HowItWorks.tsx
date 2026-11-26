import s from "./landing.module.css";
import { FeeCalculator } from "./FeeCalculator";

const STEPS = [
  ["01", "You deposit", "Your token mix joins the basket, scaled so you neither inherit nor dilute anyone’s index."],
  ["02", "The curator runs", "They move the range to earn fees — inside five guardrails the hook enforces on every move."],
  ["03", "E is measured", "At each checkpoint: E = vault ÷ basket. 1.0 means exactly matched holding."],
  ["04", "Clear it, get paid", "Fee only on E above its high-water mark, minted as shares. Below the hurdle? Zero."],
] as const;

const INFO = [
  [
    "Paid in shares",
    "No tokens sold, the position is never touched. The basket rescales so no gain is charged twice.",
  ],
  [
    "No price in share accounting",
    "Shares are pro rata against liquidity and internally tracked balances. Tokens sent directly can’t move the share price.",
  ],
  [
    "Its own TWAP",
    "Prices enter only the ledger and guardrails, via a time-weighted price the hook records for its own pool.",
  ],
] as const;

export function HowItWorks() {
  return (
    <section id="how" className={s.section}>
      <span className={`${s.eyebrow} ${s.eyebrowInline}`}>How it works</span>
      <h2 className={`${s.h2} ${s.howH2}`}>A shadow wallet that never trades.</h2>
      <p className={s.howLead}>
        The hook keeps a <b>HODL basket</b> — the exact tokens you’d hold had you never deposited. Vault and basket are
        valued at the same price, so the market cancels out. What’s left is the curator’s real contribution.
      </p>

      <div className={s.steps}>
        {STEPS.map(([num, title, text], i) => (
          <div key={num} className={i === STEPS.length - 1 ? s.stepHighlight : s.step}>
            <div className={s.stepNum}>{num}</div>
            <div className={s.stepTitle}>{title}</div>
            <p className={s.stepText}>{text}</p>
          </div>
        ))}
      </div>

      <FeeCalculator />

      <div className={s.infoCards}>
        {INFO.map(([title, text]) => (
          <div key={title} className={s.infoCard}>
            <b>{title}</b>
            <p>{text}</p>
          </div>
        ))}
      </div>
    </section>
  );
}

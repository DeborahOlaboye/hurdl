import s from "./landing.module.css";

const HURDLES = [
  ["G1", "Minimum range width", "No ultra-narrow ranges — the worst-performing width bucket in the data."],
  ["G2", "Cooldown between moves", "No churning positions and repeatedly locking in losses."],
  ["G3", "Cost ≤ fees earned", "A rebalance can’t be paid for out of your principal."],
  ["G4", "Centred on the reference", "No re-centring around a price the curator just pushed."],
  ["G5", "Own pool only", "Funds never move anywhere but the owner-opened pool."],
] as const;

const ROLES = [
  ["Curator", "Sets the range", "Within the guardrails. Earns the performance fee — on alpha only."],
  ["Sentinel", "Only reduces risk", "Pulls liquidity to idle, freezes the curator, vetoes queued changes. Can’t move funds."],
  ["Owner", "Proposes, then waits", "Every config change sits behind a timelock, so you can leave first."],
] as const;

export function Guardrails() {
  return (
    <section id="guardrails" className={s.section}>
      <div className={s.headRow}>
        <div>
          <span className={s.eyebrow}>Five hurdles</span>
          <h2 className={`${s.h2} ${s.guardH2}`}>Every rebalance has to clear all five.</h2>
        </div>
        <p className={`${s.mutedP} ${s.guardIntro}`}>
          Enforced inside the hook, on-chain. A deviation guard also checks spot against the reference before and after
          the curator’s swap.
        </p>
      </div>

      <div className={s.hurdles}>
        {HURDLES.map(([id, title, text]) => (
          <div key={id} className={s.hurdle}>
            <div className={s.posts} aria-hidden>
              <span className={s.post} />
              <span className={s.post} />
            </div>
            <div className={s.crossbar} aria-hidden />
            <div className={s.hurdleId}>{id}</div>
            <div className={s.hurdleTitle}>{title}</div>
            <p className={s.hurdleText}>{text}</p>
          </div>
        ))}
      </div>

      <div className={s.roles}>
        <div className={s.roleCardAcc}>
          <div className={s.roleLabel}>Depositors</div>
          <div className={s.roleTitleBig}>Can always exit.</div>
          <p className={s.roleText}>No pause, oracle outage, gate or freeze blocks a withdrawal. Ever.</p>
        </div>
        {ROLES.map(([label, title, text]) => (
          <div key={label} className={s.roleCard}>
            <div className={s.roleLabel}>{label}</div>
            <div className={s.roleTitle}>{title}</div>
            <p className={s.roleText}>{text}</p>
          </div>
        ))}
      </div>

      <div className={s.flowPanel}>
        <div className={s.flowHead}>
          <div className={s.flowTitle}>Automated by Reactive Network</div>
          <div className={s.flowNote}>
            If delivery is late, anyone can call <span className={s.flowCode}>checkpoint()</span>
          </div>
        </div>
        <div className={s.nodes}>
          <div className={s.node}>
            <div className={s.nodeChain}>UNICHAIN</div>
            <div className={s.nodeName}>v4 PoolManager</div>
            <div className={s.nodeDesc}>emits Swap events</div>
          </div>
          <div className={s.node}>
            <div className={s.nodeChain}>LASNA</div>
            <div className={s.nodeName}>HurdlReactive</div>
            <div className={s.nodeDesc}>CRON every ~17 min + move detector</div>
            <div className={s.flowLine} aria-hidden />
          </div>
          <div className={s.node}>
            <div className={s.nodeChain}>UNICHAIN</div>
            <div className={s.nodeName}>HurdlCallback</div>
            <div className={s.nodeDesc}>the sentinel · re-checks spot on-chain</div>
          </div>
          <div className={s.nodeAcc}>
            <div className={s.nodeChain}>UNICHAIN</div>
            <div className={s.nodeName}>HurdlHook</div>
            <div className={s.nodeDesc}>checkpoint · or de-risk on a sharp move</div>
          </div>
        </div>
      </div>
    </section>
  );
}

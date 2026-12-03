import s from "./landing.module.css";

export function Problem() {
  return (
    <section id="problem" className={s.section}>
      <div className={s.headRow}>
        <h2 className={`${s.h2} ${s.problemH2}`}>The market did the work. The manager sent the invoice.</h2>
        <p className={`${s.mutedP} ${s.problemIntro}`}>
          Active LP management is sold on returns. But LP returns are mostly the market moving — and managers still
          charge on gross fees or vault value.
        </p>
      </div>

      <div className={s.bento}>
        <div className={s.lossCard}>
          <div className={s.lossCaption}>Top 8 Uniswap v3 pools on Ethereum · Oct 2025 – Oct 2026</div>
          <div className={s.lossNumber}>−$20.4M</div>
          <div className={s.lossSub}>net loss against simply holding, after gas</div>
          <div className={s.lossBars}>
            <div className={s.lossRow}>
              <span className={s.muted}>Fees earned</span>
              <div className={s.barTrack12}>
                <div className={`${s.barFill12} ${s.fillFg}`} style={{ width: "68.6%" }} />
              </div>
              <b className={s.mono}>$41.6M</b>
            </div>
            <div className={s.lossRow}>
              <span className={s.muted}>Price-move loss</span>
              <div className={s.barTrack12}>
                <div className={`${s.barFill12} ${s.fillNeg}`} style={{ width: "100%" }} />
              </div>
              <b className={s.mono}>$60.6M</b>
            </div>
          </div>
          <div className={s.source}>
            Source: <a href="https://bitquery.io/investigations/uniswap-v3-lp-returns">Bitquery</a>
          </div>
        </div>

        <div className={s.statRow}>
          <div className={s.statCard}>
            <div className={s.ring}>
              <div className={s.ringInner}>34%</div>
            </div>
            <div>
              <b>Of closed positions beat holding.</b>{" "}
              <span className={s.muted}>Two in three would have been better off doing nothing.</span>
            </div>
          </div>

          <div className={`${s.statCard} ${s.statCardSpread}`}>
            <div className={s.statBig}>99.99%</div>
            <div>
              <b>Of LP return variance came from the ETH price</b>{" "}
              <span className={s.muted}>
                in Uniswap v2&apos;s ETH-USDC pool. Fees net of arbitrage losses explained the rest. (<a href="https://arxiv.org/abs/2208.06046">Milionis et al.</a>)
              </span>
            </div>
          </div>

          <div className={`${s.statCard} ${s.statCardSpread}`}>
            <div className={s.statBig}>$8.4M</div>
            <div>
              <b>Drained from Bunni v2</b>{" "}
              <span className={s.muted}>
                through a share-rounding error. Gamma lost funds to spot-price manipulation. Range managers have no
                curator controls.
              </span>
            </div>
          </div>
        </div>
      </div>
    </section>
  );
}

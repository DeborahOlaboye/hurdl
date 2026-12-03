"use client";

import { useEffect, useState } from "react";
import s from "./landing.module.css";
import { toNum } from "@/lib/math";

interface Race {
  state: "Active" | "Idle" | "Curator frozen" | "De-risked";
  /** Undefined while the hook's reference price is not ready. */
  e?: number;
  mark: number;
  /** Value today of every fee share minted so far. Undefined when the history is incomplete. */
  fees?: number;
  /** The reference is still catching up with a price move, so E is not final. */
  lagging: boolean;
}

/** Where the holder runs, and how much track one percent of excess return is worth. */
const HOLDER = 42;
const PER_PERCENT = 15;

async function load(): Promise<Race> {
  // Loaded on demand so the chain client stays out of the landing page's first download.
  const { readVault, readHistory } = await import("@/lib/vault");
  const [v, h] = await Promise.all([readVault(), readHistory().catch(() => undefined)]);
  const idle = v.snap.liquidity === 0n;
  const frozen = Number(v.snap.frozenUntil) > v.now;
  const supply = toNum(v.snap.totalSupply);
  const known = v.snap.referenceOk && h && !h.partial && supply > 0;
  return {
    state: idle ? (frozen ? "De-risked" : "Idle") : frozen ? "Curator frozen" : "Active",
    e: v.snap.referenceOk ? toNum(v.snap.alphaIndex) : undefined,
    mark: toNum(v.snap.highWaterMark),
    fees: known ? (h.feeShares / supply) * toNum(v.snap.nav) : undefined,
    lagging: v.snap.referenceOk && Math.abs(v.snap.spotTick - v.snap.referenceTick) > Math.floor(v.config.maxSpotDeviation / 4),
  };
}

export function LiveRace() {
  const [race, setRace] = useState<Race>();
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    let live = true;
    const go = () =>
      load().then(
        (r) => {
          if (!live) return;
          setRace(r);
          setFailed(false);
        },
        () => live && setFailed(true),
      );
    void go();
    const id = setInterval(go, 120_000);
    return () => {
      live = false;
      clearInterval(id);
    };
  }, []);

  const lead = race?.e === undefined ? undefined : (race.e - 1) * 100;
  const vaultAt = Math.min(84, Math.max(3, HOLDER + (lead ?? 0) * PER_PERCENT));
  const status = race ? race.state : failed ? "Unavailable" : "Loading";
  const summary =
    lead === undefined
      ? ""
      : race?.lagging
        ? "The reference price is still catching up with a move, so this reading is not final and no fee is settled. "
        : `The vault is ${lead < 0 ? "behind" : "ahead of"} holding by ${Math.abs(lead).toFixed(2)}%. `;

  return (
    <div className={s.raceCard}>
      <div className={s.raceHead}>
        <div className={s.raceTitle}>Live vault · tETH/tUSD</div>
        <div className={s.raceLive}>
          <span className={`${s.dot} ${race ? s.raceLiveDot : ""}`} />
          {status}
        </div>
      </div>
      <div className={s.track} aria-hidden>
        <div className={`${s.lane} ${s.laneTop}`}>
          <span className={`${s.laneLabel} ${s.laneLabelAcc}`}>VAULT</span>
          <div className={`${s.runner} ${s.runnerVault}`} style={{ left: `${vaultAt}%` }} />
        </div>
        <div className={s.lane}>
          <span className={`${s.laneLabel} ${s.laneLabelMuted}`}>HODL</span>
          <div className={`${s.runner} ${s.runnerPacer}`} style={{ left: `${HOLDER}%` }} />
        </div>
      </div>
      <div className={s.raceStats}>
        <Stat label="Excess index" value={race?.e?.toFixed(4)} accent />
        <Stat label="The hurdle" value={race?.mark.toFixed(4)} />
        <Stat label="Fees paid" value={race?.fees === undefined ? undefined : `${Math.round(race.fees).toLocaleString("en-US")} tUSD`} />
      </div>
      <div className={s.raceNote}>
        <span className={s.raceNoteE}>E</span>
        <span>
          = vault ÷ HODL basket. {summary}One percent of lead is drawn as {PER_PERCENT}% of the track. Test tokens on Unichain Sepolia.
        </span>
      </div>
    </div>
  );
}

function Stat({ label, value, accent }: { label: string; value?: string; accent?: boolean }) {
  return (
    <div className={s.raceStat}>
      <div className={s.raceStatLabel}>{label}</div>
      <div className={`${s.raceStatValue} ${accent ? s.acc : ""}`}>{value ?? "—"}</div>
    </div>
  );
}

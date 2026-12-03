"use client";

import { useState } from "react";
import l from "@/components/landing/landing.module.css";
import { Footer } from "@/components/landing/CtaBanner";
import { Logo } from "@/components/landing/Nav";
import s from "./app.module.css";
import { useVault } from "./useVault";
import { VaultTab } from "./VaultTab";
import { DepositTab } from "./DepositTab";
import { CurateTab } from "./CurateTab";
import { SentinelTab } from "./SentinelTab";
import { ReplayTab } from "./ReplayTab";
import { amount, tusd, signedPct, until } from "./format";
import { ADDR, EXPLORER } from "@/lib/chain";
import { tickToPrice } from "@/lib/math";

const TABS = [
  ["vault", "Vault"],
  ["deposit", "Deposit / Withdraw"],
  ["curate", "Curate"],
  ["sentinel", "Sentinel & timelock"],
  ["replay", "Replay"],
] as const;

export function Dashboard() {
  const ctx = useVault();
  const { vault: v, user, message, error } = ctx;
  const [tab, setTab] = useState<(typeof TABS)[number][0]>("vault");

  const spot = v && tickToPrice(v.snap.spotTick);
  const ref = v?.snap.referenceOk ? tickToPrice(v.snap.referenceTick) : undefined;
  const dev = spot && ref ? (spot - ref) / ref : undefined;
  const wide = v?.snap.referenceOk && Math.abs(v.snap.spotTick - v.snap.referenceTick) > v.config.maxSpotDeviation;
  const frozen = v && Number(v.snap.frozenUntil) > v.now;
  const idle = v && v.snap.liquidity === 0n;
  const state = !v ? "—" : idle && frozen ? `De-risked · frozen ${until(Number(v.snap.frozenUntil) - v.now)}` : idle ? "Idle" : frozen ? `Curator frozen ${until(Number(v.snap.frozenUntil) - v.now)}` : "Active";

  const is = (a?: string) => !!user && !!a && a.toLowerCase() === user.toLowerCase();
  const roles: [string, boolean][] = [
    ["Depositor", !!v && v.shares > 0n],
    ["Curator", is(v?.config.manager)],
    ["Sentinel", is(v?.cbOwner) && v?.config.sentinel.toLowerCase() === ADDR.callback.toLowerCase()],
    ["Owner", is(v?.owner)],
  ];

  return (
    <div data-accent="lilac" className={`${l.root} ${s.root}`}>
      <div className={l.grain} aria-hidden />
      <div className={l.orb} aria-hidden />
      <nav className={l.nav} style={{ paddingTop: 14 }}>
        <div className={`${l.navInner} ${s.navInner}`}>
          <Logo href="/" />
          <span className={s.navNote}>
            <span className={s.live} aria-hidden />
            Live data
          </span>
          {user ? (
            <div className={s.wallet}>
              <button type="button" className={s.connect} title="Refresh" onClick={() => void ctx.refresh(true)}>
                {user.slice(0, 6)}…{user.slice(-4)} <span aria-hidden>↻</span>
              </button>
              <button type="button" className={s.disconnect} disabled={ctx.busy} onClick={() => void ctx.disconnect()}>
                Disconnect
              </button>
            </div>
          ) : (
            <button type="button" className={s.connect} onClick={() => void ctx.connect()}>
              Connect wallet
            </button>
          )}
        </div>
      </nav>

      <main className={s.main}>
        <div className={s.head}>
          <div>
            <span className={l.eyebrow}>tETH / tUSD · 0.30% · Unichain Sepolia</span>
            <h1 className={s.title}>{TABS.find(([id]) => id === tab)![1]}</h1>
          </div>
          <div className={s.roles} role="group" aria-label="Roles held by the connected wallet">
            {roles.map(([label, on]) => (
              <span key={label} className={`${s.role} ${on ? s.roleOn : ""}`}>
                {label}
              </span>
            ))}
          </div>
        </div>

        <div className={s.facts}>
          <Fact label="Spot" value={tusd(spot)} />
          <Fact label="Reference (TWAP)" value={v && !v.snap.referenceOk ? "Not ready" : tusd(ref)} />
          <Fact label="Deviation" value={dev === undefined ? "—" : signedPct(dev * 100)} warn={!!wide} />
          <Fact label="Vault state" value={state} warn={!!idle || !!frozen} />
        </div>

        <div className={s.tabs} role="group" aria-label="Dashboard sections">
          <div className={s.tabsIn}>
            {TABS.map(([id, label]) => (
              <button key={id} type="button" aria-pressed={tab === id} className={`${s.tab} ${tab === id ? s.tabOn : ""}`} onClick={() => setTab(id)}>
                {label}
              </button>
            ))}
          </div>
        </div>

        {message && (
          <div className={s.msg} role="status">
            <span>
              <b>{message.head}</b> {message.text}{" "}
              {message.tx && (
                <a href={`${EXPLORER}/tx/${message.tx}`} target="_blank" rel="noreferrer">
                  View transaction
                </a>
              )}
            </span>
            <button type="button" className={s.close} aria-label="Dismiss" onClick={() => ctx.setMessage(undefined)}>
              ×
            </button>
          </div>
        )}
        {error && (
          <div className={`${s.msg} ${s.msgWarn}`} role="alert">
            <span>
              <b>Live data is unavailable.</b> {v ? "The last values read are shown." : ""} {error}
            </span>
          </div>
        )}
        {tab === "replay" ? (
          <ReplayTab />
        ) : !v ? (
          <p className={s.muted}>Reading the vault from Unichain Sepolia…</p>
        ) : tab === "vault" ? (
          <VaultTab ctx={ctx} v={v} />
        ) : tab === "deposit" ? (
          <DepositTab ctx={ctx} v={v} />
        ) : tab === "curate" ? (
          <CurateTab ctx={ctx} v={v} />
        ) : (
          <SentinelTab ctx={ctx} v={v} />
        )}
      </main>
      <Footer />
    </div>
  );
}

function Fact({ label, value, warn }: { label: string; value: string; warn?: boolean }) {
  return (
    <div className={s.fact}>
      <div className={s.kicker}>{label}</div>
      <div className={warn ? s.accText : ""}>{value}</div>
    </div>
  );
}

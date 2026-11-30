"use client";

import Link from "next/link";
import { useState } from "react";
import s from "./app.module.css";
import { useVault } from "./useVault";
import { VaultTab } from "./VaultTab";
import { DepositTab } from "./DepositTab";
import { CurateTab } from "./CurateTab";
import { SentinelTab } from "./SentinelTab";
import { ReplayTab } from "./ReplayTab";
import { money, signedPct, until } from "./format";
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
    <div className={s.root}>
      <header className={s.header}>
        <div className={`${s.wrap} ${s.headerIn}`}>
          <Link href="/" className={s.brand}>
            <span className={s.brandMark} aria-hidden />
            Hurdl
          </Link>
          <div className={s.badges}>
            <span className={s.badge}>Unichain Sepolia</span>
            <span className={s.badge}>Live data</span>
          </div>
          <div className={s.roles} aria-label="Roles held by the connected wallet">
            {roles.map(([label, on]) => (
              <span key={label} className={`${s.role} ${on ? s.roleOn : ""}`}>
                {label}
              </span>
            ))}
          </div>
          <button type="button" className={s.headBtn} onClick={() => (user ? void ctx.refresh() : void ctx.connect())}>
            {user ? (
              <>
                {user.slice(0, 6)}…{user.slice(-4)} <span aria-label="Refresh">↻</span>
              </>
            ) : (
              "Connect wallet"
            )}
          </button>
        </div>
      </header>

      <div className={s.band}>
        <div className={`${s.wrap} ${s.facts}`}>
          <Fact label="Pool" value="tETH / tUSD · 0.30%" />
          <Fact label="Spot" value={money(spot)} />
          <Fact label="Reference (TWAP)" value={v && !v.snap.referenceOk ? "Not ready" : money(ref)} />
          <Fact label="Deviation" value={dev === undefined ? "—" : signedPct(dev * 100)} warn={!!wide} />
          <Fact label="Vault state" value={state} warn={!!idle || !!frozen} />
        </div>
      </div>

      <nav className={s.tabs} aria-label="Dashboard sections">
        <div className={`${s.wrap} ${s.tabsIn}`}>
          {TABS.map(([id, label]) => (
            <button key={id} type="button" aria-pressed={tab === id} className={`${s.tab} ${tab === id ? s.tabOn : ""}`} onClick={() => setTab(id)}>
              {label}
            </button>
          ))}
        </div>
      </nav>

      <main className={`${s.wrap} ${s.main}`}>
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
          <div className={s.msg} role="alert">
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
    </div>
  );
}

function Fact({ label, value, warn }: { label: string; value: string; warn?: boolean }) {
  return (
    <div className={s.fact}>
      <div className={s.kicker}>{label}</div>
      <div className={`${s.b} ${warn ? s.accText : ""}`}>{value}</div>
    </div>
  );
}

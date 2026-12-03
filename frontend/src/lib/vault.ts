import { decodeEventLog, type Address, type Hex } from "viem";
import { ADDR, CRON_NAMES, LOG_INDEX, callbackAbi, client, hookAbi, lasnaClient, lensAbi, reactiveAbi, tokenAbi } from "./chain";
import { tickToPrice, toNum } from "./math";

export async function readVault(user?: Address) {
  const hook = { address: ADDR.hook, abi: hookAbi } as const;
  const [snap, config, pending, owner, timelock, cbOwner, minDev] = await client.multicall({
    allowFailure: false,
    contracts: [
      { address: ADDR.lens, abi: lensAbi, functionName: "snapshot", args: [ADDR.hook] },
      { ...hook, functionName: "config" },
      { ...hook, functionName: "pendingConfig" },
      { ...hook, functionName: "owner" },
      { ...hook, functionName: "timelockDelay" },
      { address: ADDR.callback, abi: callbackAbi, functionName: "owner" },
      { address: ADDR.callback, abi: callbackAbi, functionName: "minDeviationTicks" },
    ],
  });
  const mine = user
    ? await client.multicall({
        allowFailure: false,
        contracts: [
          { ...hook, functionName: "balanceOf", args: [user] },
          { address: ADDR.tETH, abi: tokenAbi, functionName: "balanceOf", args: [user] },
          { address: ADDR.tUSD, abi: tokenAbi, functionName: "balanceOf", args: [user] },
        ],
      })
    : ([0n, 0n, 0n] as const);
  const block = await client.getBlock();
  return {
    snap, config, pending: pending[0], pendingEta: Number(pending[1]), owner, timelock: Number(timelock), cbOwner,
    minDev: Number(minDev), shares: mine[0], ethBal: mine[1], usdBal: mine[2], now: Number(block.timestamp),
  };
}
export type Vault = Awaited<ReturnType<typeof readVault>>;

export async function readReactive() {
  const rc = { address: ADDR.reactive, abi: reactiveAbi } as const;
  const [cron, checkpoints, deRisks, threshold, window, balance, callbackEth] = await Promise.all([
    lasnaClient.readContract({ ...rc, functionName: "cronTopic" }),
    lasnaClient.readContract({ ...rc, functionName: "checkpointsRequested" }),
    lasnaClient.readContract({ ...rc, functionName: "deRisksRequested" }),
    lasnaClient.readContract({ ...rc, functionName: "moveThresholdTicks" }),
    lasnaClient.readContract({ ...rc, functionName: "windowBlocks" }),
    lasnaClient.getBalance({ address: ADDR.reactive }),
    client.getBalance({ address: ADDR.callback }),
  ]);
  const topic = "0x" + cron.toString(16).padStart(64, "0");
  return { cron: CRON_NAMES[topic] ?? "Custom cadence", checkpoints, deRisks, threshold, window, balance, callbackEth };
}
export type Reactive = Awaited<ReturnType<typeof readReactive>>;

export interface VaultEvent { id: string; tx: Hex; time: number; kind: string; detail: string }
export interface HistoryPoint { time: number; nav: number; hodl: number; e: number; mark: number }

interface RawLog { data: Hex; topics: Hex[]; transactionHash: Hex; time: number; logIndex: number }

/** Newest first, paged. Stops after MAX_PAGES so a long history cannot exhaust the rate limit. */
const MAX_PAGES = 10;

async function indexedLogs(): Promise<{ logs: RawLog[]; complete: boolean }> {
  const logs: RawLog[] = [];
  let query = "";
  for (let page = 0; page < MAX_PAGES; page++) {
    const res = await fetch(`${LOG_INDEX}/addresses/${ADDR.hook}/logs${query}`);
    if (!res.ok) {
      if (page > 0) return { logs, complete: false };
      throw new Error(`log index ${res.status}`);
    }
    const body = await res.json();
    if (!Array.isArray(body.items)) throw new Error("log index returned no list");
    for (const l of body.items) {
      logs.push({
        data: l.data as Hex,
        topics: (l.topics as (Hex | null)[]).filter((t): t is Hex => !!t),
        transactionHash: l.transaction_hash as Hex,
        time: Math.floor(Date.parse(l.block_timestamp) / 1000),
        logIndex: Number(l.index),
      });
    }
    if (!body.next_page_params) return { logs, complete: true };
    query = "?" + new URLSearchParams(Object.entries(body.next_page_params).map(([k, x]) => [k, String(x)])).toString();
  }
  return { logs, complete: false };
}

/** The public RPC serves at most 1,000 blocks of logs, so this is only a recent tail. */
async function recentLogs(): Promise<RawLog[]> {
  const head = await client.getBlock();
  const logs = await client.getLogs({ address: ADDR.hook, fromBlock: head.number - 990n, toBlock: head.number });
  return logs.map((l) => ({
    data: l.data, topics: [...l.topics] as Hex[], transactionHash: l.transactionHash, logIndex: l.logIndex,
    time: Number(head.timestamp) - Number(head.number - l.blockNumber), // one block per second
  }));
}

const n = (x: bigint, d = 2) => toNum(x).toLocaleString("en-US", { maximumFractionDigits: d });
const price = (t: number) => Math.round(tickToPrice(t)).toLocaleString("en-US");

export async function readHistory() {
  let logs: RawLog[];
  let partial = false;
  try {
    const indexed = await indexedLogs();
    logs = indexed.logs;
    partial = !indexed.complete;
  } catch {
    logs = await recentLogs();
    partial = true;
  }
  logs.sort((a, b) => a.time - b.time || a.logIndex - b.logIndex);
  const events: VaultEvent[] = [];
  const points: HistoryPoint[] = [];
  let feeShares = 0;
  for (const l of logs) {
    let ev;
    try {
      ev = decodeEventLog({ abi: hookAbi, data: l.data, topics: l.topics as [Hex, ...Hex[]] });
    } catch {
      continue; // ERC-20 and ownership events are not shown
    }
    const push = (kind: string, detail: string) =>
      events.push({ id: `${l.transactionHash}-${l.logIndex}`, tx: l.transactionHash, time: l.time, kind, detail });
    switch (ev.eventName) {
      case "Deposited":
        push("Deposit", `${n(ev.args.amount0)} tETH + ${n(ev.args.amount1, 0)} tUSD`);
        break;
      case "Withdrawn":
        push("Withdraw", `${n(ev.args.shares)} shares${ev.args.feeSettled ? "" : " · fee settlement skipped"}`);
        break;
      case "Checkpointed":
        feeShares += toNum(ev.args.feeShares);
        points.push({ time: l.time, nav: toNum(ev.args.nav), hodl: toNum(ev.args.hodl), e: toNum(ev.args.alphaIndex), mark: toNum(ev.args.highWaterMark) });
        push("Checkpoint", ev.args.feeShares > 0n ? `${n(ev.args.feeShares, 4)} fee shares minted to the curator` : `E ${toNum(ev.args.alphaIndex).toFixed(4)} · no fee due`);
        break;
      case "FeeDeferred":
        push("Fee deferred", `Reference ${Math.abs(ev.args.spotTick - ev.args.referenceTick)} ticks behind spot · settles once it catches up`);
        break;
      case "Rebalanced":
        push("Rebalance", `Range ${price(ev.args.newTickLower)} – ${price(ev.args.newTickUpper)} tUSD · cost ${n(ev.args.cost)} tUSD`);
        break;
      case "DeRisked":
        push("De-risk", "Sentinel pulled all liquidity and froze the curator");
        break;
      case "ManagerUnfrozen":
        push("Unfreeze", "Owner lifted the freeze");
        break;
      case "ConfigProposed":
        push("Proposed", "Configuration queued behind the timelock");
        break;
      case "ConfigExecuted":
        push("Config", "Queued configuration applied");
        break;
      case "ConfigCancelled":
        push("Veto", "Queued configuration cancelled");
        break;
    }
  }
  events.reverse();
  return { events, points, partial, feeShares };
}
export type History = Awaited<ReturnType<typeof readHistory>>;

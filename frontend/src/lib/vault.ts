import { decodeEventLog, type Address, type Hex } from "viem";
import { ADDR, CRON_NAMES, DEPLOY_BLOCK, LOG_INDEX, callbackAbi, client, hookAbi, lasnaClient, lensAbi, reactiveAbi, tokenAbi } from "./chain";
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

async function indexedLogs(): Promise<RawLog[]> {
  const res = await fetch(`${LOG_INDEX}?module=logs&action=getLogs&fromBlock=${DEPLOY_BLOCK}&toBlock=latest&address=${ADDR.hook}`);
  if (!res.ok) throw new Error(`log index ${res.status}`);
  const body = await res.json();
  if (!Array.isArray(body.result)) throw new Error("log index returned no list");
  return body.result.map((l: Record<string, unknown>) => ({
    data: l.data as Hex,
    topics: (l.topics as (Hex | null)[]).filter((t): t is Hex => !!t),
    transactionHash: l.transactionHash as Hex,
    time: Number(l.timeStamp),
    logIndex: Number(l.logIndex),
  }));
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
const usd = (t: number) => "$" + Math.round(tickToPrice(t)).toLocaleString("en-US");

export async function readHistory() {
  let logs: RawLog[];
  let partial = false;
  try {
    logs = await indexedLogs();
  } catch {
    logs = await recentLogs();
    partial = true;
  }
  logs.sort((a, b) => a.time - b.time || a.logIndex - b.logIndex);
  if (logs.length >= 1000) partial = true; // the index caps a response at 1,000 logs
  const events: VaultEvent[] = [];
  const points: HistoryPoint[] = [];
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
        points.push({ time: l.time, nav: toNum(ev.args.nav), hodl: toNum(ev.args.hodl), e: toNum(ev.args.alphaIndex), mark: toNum(ev.args.highWaterMark) });
        push("Checkpoint", ev.args.feeShares > 0n ? `${n(ev.args.feeShares, 4)} fee shares minted to the curator` : `E ${toNum(ev.args.alphaIndex).toFixed(4)} · no fee due`);
        break;
      case "Rebalanced":
        push("Rebalance", `Range ${usd(ev.args.newTickLower)} – ${usd(ev.args.newTickUpper)} · cost ${n(ev.args.cost)} tUSD`);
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
  return { events, points, partial };
}
export type History = Awaited<ReturnType<typeof readHistory>>;

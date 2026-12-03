"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { BaseError, ContractFunctionRevertedError, createWalletClient, custom, type Abi, type Address, type EIP1193Provider, type Hex } from "viem";
import { client, unichainSepolia } from "@/lib/chain";
import { readHistory, readReactive, readVault, type History, type Reactive, type Vault } from "@/lib/vault";

declare global {
  interface Window {
    ethereum?: EIP1193Provider;
  }
}

export interface Message { head: string; text: string; tx?: Hex }
export interface Call { address: Address; abi: Abi | readonly unknown[]; functionName: string; args?: readonly unknown[] }

/** The contract's own error name when there is one, otherwise the shortest useful message. */
export function explain(e: unknown): string {
  if (e instanceof BaseError) {
    const r = e.walk((x) => x instanceof ContractFunctionRevertedError);
    if (r instanceof ContractFunctionRevertedError && r.data?.errorName) {
      const args = r.data.args?.length ? ` (${r.data.args.map(String).join(", ")})` : "";
      return `${r.data.errorName}${args}`;
    }
    return e.shortMessage;
  }
  return e instanceof Error ? e.message : String(e);
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** The log index trails the chain by a few seconds, so new events are read again after this. */
const INDEX_LAG_MS = 8000;

export function useVault() {
  const [vault, setVault] = useState<Vault>();
  const [reactive, setReactive] = useState<Reactive>();
  const [history, setHistory] = useState<History>();
  const [user, setUser] = useState<Address>();
  const [error, setError] = useState<string>();
  const [message, setMessage] = useState<Message>();
  const [busy, setBusy] = useState(false);
  const userRef = useRef<Address | undefined>(undefined);
  userRef.current = user;

  const historyAt = useRef(0);

  /** The public log index is rate limited, so history is read at most every two minutes unless forced. */
  const refreshHistory = useCallback(async (force: boolean) => {
    if (!force && Date.now() - historyAt.current < 120_000) return;
    historyAt.current = Date.now();
    try {
      const h = await readHistory();
      // A partial list never replaces a full one already loaded.
      setHistory((old) => (h.partial && old && !old.partial ? old : h));
    } catch {
      // Keep whatever is already shown; the next refresh tries again.
    }
  }, []);

  const refresh = useCallback(async (force = false) => {
    const who = userRef.current;
    void refreshHistory(force);
    const [v, r] = await Promise.allSettled([readVault(who), readReactive()]);
    if (who !== userRef.current) return; // the wallet changed while this was loading
    if (v.status === "fulfilled") {
      setVault(v.value);
      setError(undefined);
    } else setError(explain(v.reason));
    if (r.status === "fulfilled") setReactive(r.value);
  }, [refreshHistory]);

  useEffect(() => {
    void refresh();
    const id = setInterval(() => void refresh(), 20_000);
    return () => clearInterval(id);
  }, [refresh, user]);

  useEffect(() => {
    const eth = window.ethereum;
    if (!eth?.on) return;
    // Follow account switches in the wallet, but never reconnect a page the user disconnected.
    const onAccounts = (a: Address[]) => {
      if (userRef.current) setUser(a[0]);
    };
    eth.on("accountsChanged", onAccounts);
    return () => eth.removeListener("accountsChanged", onAccounts);
  }, []);

  const connect = useCallback(async () => {
    if (!window.ethereum) {
      setMessage({ head: "No wallet found.", text: "Install a browser wallet to send transactions. Everything here can be read without one." });
      return;
    }
    try {
      const [a] = await window.ethereum.request({ method: "eth_requestAccounts" });
      setUser(a);
    } catch (e) {
      setMessage({ head: "Not connected.", text: explain(e) });
    }
  }, []);

  /** Forget the wallet here, and ask the wallet to forget this site where it supports that. */
  const disconnect = useCallback(async () => {
    setUser(undefined);
    setMessage(undefined);
    try {
      await window.ethereum?.request({ method: "wallet_revokePermissions", params: [{ eth_accounts: {} }] } as never);
    } catch {
      // Not every wallet supports revoking. The page is disconnected either way.
    }
  }, []);

  /**
   * After a sharp move, follow the vault until Reactive's de-risk lands, so the page updates
   * without a manual refresh. Resolves once the freeze moves past `frozenBefore` or after a minute.
   */
  const watchDeRisk = useCallback(
    async (frozenBefore: bigint) => {
      setMessage({ head: "Watching for Reactive…", text: "The detector on Lasna sees the swap and calls back into Unichain." });
      for (let i = 0; i < 20; i++) {
        await sleep(3000);
        let v: Vault;
        try {
          v = await readVault(userRef.current);
        } catch {
          continue;
        }
        setVault(v);
        if (v.snap.frozenUntil > frozenBefore) {
          setMessage({ head: "Reactive de-risked the vault.", text: "Liquidity pulled and the curator frozen, with no keeper and no click." });
          void readReactive().then(setReactive, () => {});
          await refreshHistory(true);
          await sleep(INDEX_LAG_MS);
          await refreshHistory(true);
          return;
        }
      }
      setMessage({ head: "No de-risk yet.", text: "Reactive has not called back. The detector waits out a cooldown after each de-risk." });
    },
    [refreshHistory],
  );

  /** Simulate, send and wait for each call in order. A call the hook would reject is never sent. Resolves true once all are confirmed. */
  const send = useCallback(
    async (label: string, calls: Call[]): Promise<boolean> => {
      if (!window.ethereum || !userRef.current) {
        await connect();
        return false;
      }
      const account = userRef.current;
      setBusy(true);
      try {
        const wallet = createWalletClient({ account, chain: unichainSepolia, transport: custom(window.ethereum) });
        if ((await wallet.getChainId()) !== unichainSepolia.id) {
          try {
            await wallet.switchChain({ id: unichainSepolia.id });
          } catch {
            await wallet.addChain({ chain: unichainSepolia });
          }
        }
        let tx: Hex | undefined;
        for (const [i, c] of calls.entries()) {
          const step = calls.length > 1 ? ` (${i + 1} of ${calls.length}: ${c.functionName})` : "";
          setMessage({ head: `${label}…`, text: `Checking, then confirm in your wallet${step}.` });
          const simulate = () => client.simulateContract({ ...c, abi: c.abi as Abi, account });
          let sim: Awaited<ReturnType<typeof simulate>> | undefined;
          // Public RPC nodes lag each other, so a step may briefly not see the one before it.
          for (let tries = i === 0 ? 1 : 5; !sim; tries--) {
            try {
              sim = await simulate();
            } catch (e) {
              if (tries <= 1) throw e;
              await new Promise((r) => setTimeout(r, 2000));
            }
          }
          tx = await wallet.writeContract(sim.request);
          setMessage({ head: `${label}…`, text: `Waiting for confirmation${step}.`, tx });
          const receipt = await client.waitForTransactionReceipt({ hash: tx });
          if (receipt.status !== "success") throw new Error("The transaction reverted.");
        }
        setMessage({ head: `${label}.`, text: "Confirmed on Unichain Sepolia.", tx });
        await refresh(true);
        setTimeout(() => void refreshHistory(true), INDEX_LAG_MS);
        return true;
      } catch (e) {
        setMessage({ head: `${label} failed.`, text: explain(e) });
        return false;
      } finally {
        setBusy(false);
      }
    },
    [connect, refresh, refreshHistory],
  );

  return { vault, reactive, history, user, error, message, setMessage, busy, refresh, connect, disconnect, send, watchDeRisk };
}
export type VaultCtx = ReturnType<typeof useVault>;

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

  /** Simulate, send and wait for each call in order. A call the hook would reject is never sent. */
  const send = useCallback(
    async (label: string, calls: Call[]) => {
      if (!window.ethereum || !userRef.current) return connect();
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
      } catch (e) {
        setMessage({ head: `${label} failed.`, text: explain(e) });
      } finally {
        setBusy(false);
      }
    },
    [connect, refresh],
  );

  return { vault, reactive, history, user, error, message, setMessage, busy, refresh, connect, disconnect, send };
}
export type VaultCtx = ReturnType<typeof useVault>;

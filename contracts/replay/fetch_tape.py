#!/usr/bin/env python3
"""Fetch a swap tape for a Uniswap v4 pool on Unichain and aggregate it into fixed steps.

Each output row is one step of STEP_BLOCKS blocks (Unichain produces a block per second):

    step,block,tick,volume0,liquidity,swaps

tick       closing tick of the step (carried forward when nothing traded)
volume0    sum of |amount0| over the step's swaps, in token0 base units
liquidity  mean active liquidity reported by the step's swaps (carried forward)
swaps      number of swaps

The replay harness uses `tick` to reproduce the price path and `volume0 / liquidity` to give
its own pool the same fee income per unit of liquidity as the real pool.

Usage:
    python3 replay/fetch_tape.py --days 7 --out replay/tape-unichain-eth-usdc.csv

Standard library only.
"""

import argparse
import json
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor

RPC = "https://mainnet.unichain.org"
POOL_MANAGER = "0x1F98400000000000000000000000000000000004"
# Native ETH / USDC, 0.05%, tick spacing 10, no hook.
POOL_ID = "0x3258f413c7a88cda2fa8709a589d221a80f6574f63df5a5b6774485d8acc39d9"
# keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)")
SWAP_TOPIC = "0x40e9cecb9f5f1f1c5b9c97dec2917b7ee92e57ba5563708daca94dd84ad7112f"
MAX_RANGE = 1000  # the public RPC's eth_getLogs block-range limit


def rpc(method, params, retries=6):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    for attempt in range(retries):
        try:
            req = urllib.request.Request(RPC, data=body, headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=30) as r:
                out = json.loads(r.read())
            if "error" in out:
                raise RuntimeError(out["error"])
            return out["result"]
        except Exception as e:  # network hiccups and rate limits: back off and retry
            if attempt == retries - 1:
                raise
            time.sleep(1.5 * (attempt + 1))


def signed(word: bytes) -> int:
    return int.from_bytes(word, "big", signed=True)


def fetch_chunk(start: int, end: int):
    logs = rpc(
        "eth_getLogs",
        [{
            "address": POOL_MANAGER,
            "topics": [SWAP_TOPIC, POOL_ID],
            "fromBlock": hex(start),
            "toBlock": hex(end),
        }],
    )
    rows = []
    for log in logs:
        data = bytes.fromhex(log["data"][2:])
        amount0 = signed(data[0:32])
        liquidity = int.from_bytes(data[96:128], "big")
        tick = signed(data[128:160])
        rows.append((int(log["blockNumber"], 16), int(log["logIndex"], 16), amount0, liquidity, tick))
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=float, default=7)
    ap.add_argument("--step-blocks", type=int, default=300)
    ap.add_argument("--end-block", type=int, default=0, help="defaults to the latest block")
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--out", default="replay/tape-unichain-eth-usdc.csv")
    a = ap.parse_args()

    head = a.end_block or int(rpc("eth_blockNumber", []), 16)
    span = int(a.days * 86400)
    start = head - span + 1
    chunks = [(s, min(s + MAX_RANGE - 1, head)) for s in range(start, head + 1, MAX_RANGE)]
    print(f"blocks {start}..{head}, {len(chunks)} requests", file=sys.stderr)

    swaps = []
    with ThreadPoolExecutor(max_workers=a.workers) as ex:
        for i, rows in enumerate(ex.map(lambda c: fetch_chunk(*c), chunks)):
            swaps.extend(rows)
            if i % 50 == 0:
                print(f"  {i}/{len(chunks)} chunks, {len(swaps)} swaps", file=sys.stderr)
    swaps.sort()
    if not swaps:
        sys.exit("no swaps found")

    # The tick and liquidity in force before the first step: the first swap's own values.
    tick, liquidity = swaps[0][4], swaps[0][3]
    steps = (head - start + 1) // a.step_blocks
    out = ["step,block,tick,volume0,liquidity,swaps"]
    j = 0
    for k in range(steps):
        lo = start + k * a.step_blocks
        hi = lo + a.step_blocks - 1
        vol, liq_sum, n = 0, 0, 0
        while j < len(swaps) and swaps[j][0] <= hi:
            _, _, amount0, liq, t = swaps[j]
            vol += abs(amount0)
            liq_sum += liq
            n += 1
            tick = t
            j += 1
        if n:
            liquidity = liq_sum // n
        out.append(f"{k},{hi},{tick},{vol},{liquidity},{n}")

    with open(a.out, "w") as f:
        f.write("\n".join(out) + "\n")
    print(f"wrote {steps} steps from {len(swaps)} swaps to {a.out}", file=sys.stderr)


if __name__ == "__main__":
    main()

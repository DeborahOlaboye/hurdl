# Hurdl

**A Uniswap v4 hook for curated liquidity that pays the curator only for beating HODL.**

UHI11 Hookathon, Active Management & Curation track. Live at [hurdl-pink.vercel.app](https://hurdl-pink.vercel.app/).

[Demo video](https://youtu.be/DrW3O6-Dsrc) · [Slide deck](https://docs.google.com/presentation/d/16naN37oAWtS9oDAfC3HW3RJfKVCNYyKj1om_6cKGn7w/edit?usp=sharing)

Depositors pool tokens into a concentrated position that the hook owns and a curator manages. The curator earns a performance fee, but only on returns above what depositors would have had if they had simply held the tokens they deposited. Every action the curator can take is bounded inside the hook, and depositors can always exit.

---

## The problem

Active LP management is sold on returns, but LP returns are mostly the market moving, not the manager adding value.

- Over Oct 2025 to Oct 2026, positions in the eight busiest Uniswap v3 pools on Ethereum earned $41.6M in fees and lost $60.6M to price moves. That is a net loss of $20.4M against holding, after gas. Only 34% of closed positions beat holding ([Bitquery](https://bitquery.io/investigations/uniswap-v3-lp-returns)).
- In Uniswap v2's ETH-USDC pool, over 99.99% of LP return variance came from exposure to the ETH price; fees net of arbitrage losses explained the rest ([Milionis et al.](https://arxiv.org/abs/2208.06046)).
- Liquidity managers still charge on gross swap fees or on vault value. A vault that rises 30% in a rally while lagging plain holding still pays its manager on the full 30%.
- Lending vaults give curators timelocks, caps, allowlists and veto roles. LP range managers have no equivalent. Gamma lost funds to spot-price manipulation of its share accounting, and Bunni v2 was drained of $8.4M through a share-rounding error.

## How Hurdl compares

| Fee model | What the manager is paid on | Paid when the vault trails holding? |
|---|---|---|
| Fee on trading fees, such as [Steer](https://docs.steer.finance/flagship-apps/smart-pools/) (15% of fees earned) and [Beefy CLM](https://docs.beefy.finance/beefy-products/clm) (up to 9.5% of trading fees) | A share of the fees the position earns | Yes, whenever the position earns fees |
| Performance fee on vault value, with a high-water mark | A share of value gains above the vault's previous peak | Yes, whenever the vault's value rises past its mark |
| **Hurdl** | A share of the rise in E, vault value ÷ HODL basket value, above its own high-water mark | **No.** If the vault trails holding, the fee is zero |

Among past UHI entries, the closest is [LPDAO](https://github.com/tms7331/lpdao) (UHI2), which pays its manager only when the vault makes a profit. A profit still includes the market's move. Hurdl's benchmark is the depositors' own HODL basket, computed inside the hook, so the curator is paid only for what the curator controls: fees earned, minus divergence loss, minus the cost of rebalancing.

Hurdl also gives an LP range manager the controls lending-vault curators work under: guardrails the hook enforces on every rebalance, a sentinel that can only reduce risk, and a timelock on every configuration change.

## How Hurdl works

```mermaid
flowchart LR
    D[Depositors] -- deposit / withdraw --> H[HurdlHook<br/>vault + alpha ledger]
    M[Curator] -- rebalance, bounded by G1-G5 --> H
    H -- owns one position --> PM[(v4 PoolManager<br/>Unichain)]
    PM -- Swap events --> R[HurdlReactive<br/>Reactive Lasna]
    CRON[Reactive CRON] --> R
    R -- callbacks --> C[HurdlCallback<br/>sentinel, Unichain]
    C -- checkpoint / de-risk --> H
```

### The alpha ledger

The hook keeps a **HODL basket**: the tokens depositors would hold had they never deposited. At every checkpoint it values the vault and the basket at the same reference price. Their ratio is the excess-return index:

```
E = vault value / basket value        (1.0 = exactly matched holding)
```

Price moves change both values together, so market exposure largely cancels. What moves `E` is what the curator controls: swap fees earned, minus divergence loss, minus the cost of rebalancing.

- **Fee only on alpha.** The performance fee is a share of `E`'s rise above its high-water mark. If the vault lags holding, the fee is zero, however much the vault's value rose.
- **Paid in shares.** The fee is minted as new shares to the curator, so no tokens are sold and the position is never touched to pay it. The basket is then scaled so the curator's new shares carry a benchmark at the post-fee index, which is what stops the same gain from being charged twice.
- **Fair entry.** A new deposit's own token mix is added to the basket, scaled so the basket grows by the same factor as the vault. The newcomer neither inherits nor dilutes the index of existing depositors. Hedge funds call this equalization.
- **No price in share accounting.** Deposits and withdrawals are priced pro rata against the position's liquidity and the vault's idle balances. Idle balances are tracked internally, so tokens sent to the hook directly cannot move the share price. Prices enter in only two places, the ledger and the guardrails, and both use a time-weighted average price the hook records for its own pool.

The maths is in [AlphaLedger.sol](contracts/src/libraries/AlphaLedger.sol), with a worked example in its tests.

### Curator guardrails

The curator can move the range, and the hook enforces five limits on every rebalance:

| # | Guardrail | What it stops |
|---|---|---|
| G1 | Minimum range width | Ultra-narrow ranges, the worst-performing width bucket in the data |
| G2 | Minimum time between rebalances | Churning positions and repeatedly locking in losses |
| G3 | A rebalance cannot cost more than the fees earned since the last one, measured at the reference price | Rebalances paid for out of depositors' principal |
| G4 | The reference price must sit inside the new range, and the range's centre near it | Re-centring depositors around a price the curator just pushed |
| G5 | The hook only ever touches its own pool, opened by the owner | Moving depositor funds anywhere else |

A deviation guard also applies to deposits and rebalances, before and after the curator's own swap. They only run while the spot price is close to the reference price.

### Roles

- **Curator (manager):** sets the range within the guardrails and earns the performance fee.
- **Sentinel:** can only reduce risk. It can pull all liquidity into idle balances, freeze the curator for a bounded time, and veto queued configuration changes. It has no power to move funds.
- **Owner:** proposes configuration changes, including the fee rate, guardrail values and roles. Every change waits behind a timelock, so depositors can leave before it takes effect.
- **Depositors:** can always withdraw. No pause, oracle outage, deposit gate or freeze blocks an exit. If the reference price is unavailable, a withdrawal skips settling the fee instead of reverting.

### Automation with Reactive Network

A reactive contract on Reactive Network's Lasna testnet drives two callbacks into Unichain Sepolia:

1. **Checkpoint on a schedule.** A CRON subscription triggers a checkpoint that collects swap fees and settles the performance fee.
2. **De-risk on a sharp move.** The reactive contract follows the pool's Swap events and compares each one with the highest and lowest tick of the current and previous windows. The last known price carries across quiet spells, so a crash made by a single swap is measured too. When a move crosses the threshold it requests a de-risk, then waits out a cooldown.

The callback contract on Unichain is the vault's sentinel. Before pulling liquidity it re-checks, on-chain, that spot is still far from the reference price, so a stale or faulty signal is skipped. Each relay also requires a gas floor, so an under-funded callback reverts instead of reporting success after the hook ran out of gas. The hook's permissionless `checkpoint()` covers the same path if Reactive delivery is delayed.

### Optional deposit gate

A pluggable gate can restrict who deposits and who can receive shares. Two are included: an owner-managed allowlist, for example for KYC'd LPs, and a token-holding check. Withdrawals never consult the gate.

## Partner integrations

### Reactive Network

Hurdl's automation is a reactive contract on Reactive's Lasna testnet that calls back into Unichain Sepolia. It is deployed and has fired on-chain; the callback transactions are linked under [Deployment](#deployment).

| What | Where in the code |
|---|---|
| Subscribes to a CRON cadence and to the pool's Swap events on Unichain, filtered by pool id | [HurdlReactive.sol:83](contracts/src/reactive/HurdlReactive.sol#L83), [HurdlReactive.sol:97](contracts/src/reactive/HurdlReactive.sol#L97) |
| `react()`: a CRON tick requests a checkpoint | [HurdlReactive.sol:117-122](contracts/src/reactive/HurdlReactive.sol#L117-L122) |
| Move detector: a swap that moves the price past the threshold requests a de-risk | [HurdlReactive.sol:139-163](contracts/src/reactive/HurdlReactive.sol#L139-L163) |
| Callback request through `requestCallbackV_1_0` | [HurdlReactive.sol:178](contracts/src/reactive/HurdlReactive.sol#L178) |
| Callback receiver on Unichain, built on `AbstractCallback`: accepts only Reactive's callback proxy and this reactive contract, enforces gas floors, then acts as the vault's sentinel | [HurdlCallback.sol:52](contracts/src/reactive/HurdlCallback.sol#L52) (checkpoint), [HurdlCallback.sol:61](contracts/src/reactive/HurdlCallback.sol#L61) (de-risk) |
| Hook entry points the callback calls | [HurdlHook.sol:375](contracts/src/HurdlHook.sol#L375) `deRisk()`, [HurdlHook.sol:392](contracts/src/HurdlHook.sol#L392) `checkpoint()` |
| Tests | [HurdlReactive.t.sol](contracts/test/reactive/HurdlReactive.t.sol), [HurdlSentinelIntegration.t.sol](contracts/test/HurdlSentinelIntegration.t.sol) |
| Deployment scripts | [DeployReactive](contracts/script/DeployReactive.s.sol), [DeployCallback](contracts/script/DeployCallback.s.sol), [ConfigureReactive](contracts/script/ConfigureReactive.s.sol), [RotateSentinel](contracts/script/RotateSentinel.s.sol) |
| Dashboard reads the reactive contract's state on Lasna | [vault.ts:37](frontend/src/lib/vault.ts#L37), shown in the Sentinel tab |

### Unichain

The hook, lens, pool and callback contract are deployed on Unichain Sepolia; addresses are under [Deployment](#deployment) and in [deployments/1301.json](contracts/deployments/1301.json). The dashboard reads and writes the vault there ([chain.ts](frontend/src/lib/chain.ts)).

## Measuring the claim: a replay on real swaps

[Replay.t.sol](contracts/replay/Replay.t.sol) replays one week of the Unichain ETH/USDC 0.05% v4 pool. The tape aggregates 92,887 real swaps between Nov 19 and Nov 26, 2026 into 2,016 five-minute steps; individual swaps are not replayed one by one. Over the week ETH went from $1,793 to $1,701, with a low of $1,548 and a high of $1,839.

Each strategy is a separate Hurdl vault with about $360k of capital, in its own pool with $5B of third-party full-range liquidity. That depth is an assumption: it makes the price impact of the vault's own swaps negligible, and results no longer change beyond it. Every five-minute step, a trade moves the pool to the real closing price. Round trips then add the rest of the real volume, scaled so each pool earns the same fees per unit of liquidity as the real pool. Every hour each vault checkpoints. Both fee rules are then applied at 20% to the same hourly series: a vault-value (NAV) high-water mark, and Hurdl's alpha mark.

The real week fell 5%. To test a rising market with the same volatility and volume, the harness also runs a **mirrored** tape, the real path reflected upward.

**Mirrored week (ETH +5.4%)**

| Strategy | Vault return | HODL return | Excess vs HODL | Fee, NAV mark | Fee, alpha mark |
|---|---|---|---|---|---|
| Passive wide (±20%) | 4.46% | 2.90% | 1.51% | 1.39% | 0.38% |
| Naive re-centring (±3%) | 0.39% | 2.85% | −2.38% | 1.94% | 0.14% |
| Hurdl-guarded re-centring (±3%) | 0.49% | 2.94% | −2.39% | 1.68% | 0.16% |

**Real week (ETH −5.1%)**

| Strategy | Vault return | HODL return | Excess vs HODL | Fee, NAV mark | Fee, alpha mark |
|---|---|---|---|---|---|
| Passive wide (±20%) | −1.43% | −2.76% | 1.36% | 0.42% | 0.33% |
| Naive re-centring (±3%) | −4.48% | −2.71% | −1.80% | 0.02% | 0.11% |
| Hurdl-guarded re-centring (±3%) | −5.80% | −2.79% | −3.10% | 0.02% | 0.12% |

Fees are shown as a share of starting capital. Full tables, including rebalance counts, guardrail blocks and a looser-tolerance variant, are in [results-mirrored.md](contracts/replay/results-mirrored.md) and [results-real.md](contracts/replay/results-real.md). Hourly series are in the matching CSV files.

What the replay shows:

- **A NAV mark pays for market direction.** In the rising week the naive manager lagged holding by 2.38% and would still collect 1.94% of capital under a NAV mark. Under the alpha mark it collects 0.14%. The gap holds at every pool depth tested.
- **The two rules diverge in both directions.** In the falling week a NAV mark rarely fires, and the alpha mark charged both active managers more. An alpha mark can also charge a manager who ends the week behind, for gains made earlier in it.
- **The replay does not show that guardrails improve returns.** The guarded manager matched the naive one in the rising week and trailed it in the real week.
- **G3 blocks track price impact.** At $50M of depth G3 blocked 45 attempts in the real week and 43 in the mirrored one. At $5B it blocked 3 and 1.

**Sensitivity to pool depth.** Re-ratio swaps trade inside the replay pool, so third-party depth decides what they cost. Excess return against HODL:

| Third-party liquidity | Naive, mirrored | Guarded, mirrored | Naive, real | Guarded, real |
|---|---|---|---|---|
| $50M | −4.64% | +1.33% | −1.84% | −4.26% |
| $500M | −2.56% | −2.38% | −1.72% | −3.09% |
| $5B (tables above) | −2.38% | −2.39% | −1.80% | −3.10% |
| $50B | −2.35% | −2.39% | −1.81% | −3.10% |

An earlier version of this README published the $50M row and said the guarded manager beat the naive one by 6 points. That lead came from the naive manager's own price impact and does not survive deeper pools. The naive manager's fees in the mirrored week barely move with depth: 2.01%, 1.95%, 1.94% and 1.93% under the NAV mark, against 0.15%, 0.13%, 0.14% and 0.15% under the alpha mark.

Limits of the replay: one week plus its mirror; no gas costs; re-ratio swaps are sized without allowing for price impact but do pay it; they cannot route to other venues as a real manager would; swaps within a five-minute step are aggregated, and the rest of a step's volume is modelled as round trips.

Reproduce it:

```bash
cd contracts
python3 replay/fetch_tape.py --days 7                        # optional: fetch a fresh tape
FOUNDRY_PROFILE=replay forge test -vv                        # real tape
REPLAY_MIRROR=true FOUNDRY_PROFILE=replay forge test -vv     # mirrored tape
EXT_USDC=50000000 FOUNDRY_PROFILE=replay forge test -vv      # another depth, console only
```

## Uniswap v4 hook design

- **Two permissions.** [`getHookPermissions`](contracts/src/HurdlHook.sol#L271) enables only `afterInitialize` and `beforeSwap`. Swaps are priced by the pool untouched: `beforeSwap` returns a zero delta and no fee override.
- **`afterInitialize`** lets only the owner open the vault's pool, and only the pool the hook was built for ([HurdlHook.sol:296](contracts/src/HurdlHook.sol#L296)).
- **`beforeSwap`** records a price observation for the hook's own TWAP before the first swap of each interval ([HurdlHook.sol:312](contracts/src/HurdlHook.sol#L312)).
- **Flash accounting.** Deposits, withdrawals, rebalances and de-risks each run inside one `poolManager.unlock` ([unlockCallback](contracts/src/HurdlHook.sol#L450)). A rebalance removes the position, swaps to the new ratio and re-adds liquidity in that single unlock ([`_rebalance`](contracts/src/HurdlHook.sol#L576)). Balances are settled with OpenZeppelin's `CurrencySettler`.
- **A hook-owned position.** The hook holds one concentrated position for all depositors and issues ERC-20 vault shares against it.
- **Transient storage.** Reentrancy protection uses `ReentrancyGuardTransient` (EIP-1153), the same transient storage v4's flash accounting is built on.

## Design decisions

- **Own vault accounting on OpenZeppelin's BaseHook.** OpenZeppelin's `BaseCustomAccounting` makes one liquidity change per call against each user's own position. Hurdl needs pooled shares, and a rebalance that removes liquidity, swaps and re-adds inside one unlock, so it builds on the library's `BaseHook` and `CurrencySettler` instead.
- **Third-party LPs stay allowed.** If the vault were the pool's only LP, a re-ratio swap would trade against the vault itself.
- **An in-hook TWAP with spaced observations.** The hook writes an observation before the first swap of each interval, so a price pushed inside a block has no weight in that block's reference. Observations are at least window/48 apart, so swapping dust every block cannot push history out of the 64-slot buffer and stall the vault.
- **Owner-only pool creation.** Anyone can call `initialize` on a v4 pool key. Hurdl rejects any caller but its owner, so nobody can open the vault's pool at an off-market price.
- **Everything rounds toward the vault.** Shares are sized from token requirements rounded up, liquidity added on deposit rounds up, and withdrawals round down. Fuzz tests try deposit-withdraw loops and many small withdrawals to extract value, which is how Bunni v2 was drained.
- **A separate lens.** Read-only views live in [HurdlLens.sol](contracts/src/periphery/HurdlLens.sol), which keeps the hook under the 24 KB contract size limit.

## Trust assumptions and known limits

- The reference price is the hook's own TWAP. A manipulator who holds a price across block boundaries for a meaningful share of the window can move it. The spacing trade-off means one held block can weigh up to 1/48 of the window.
- The performance fee is settled at every accrual: deposits, withdrawals, rebalances and checkpoints. A gain that reverses after it was charged is not refunded, as with any high-water mark.
- A configuration change takes effect without first settling the fee at the old rate. The timelock gives depositors the window to leave.
- G3's slack is a setting, and the live vault has it at zero since [this change](https://sepolia.uniscan.xyz/tx/0x24880e38f4732de42eccb6202be1ce9573e634a859a45467ce2ffd4cdba7f39d). It launched at 2 bps per rebalance, which with the 10-minute cooldown would have let a hostile curator lose depositors up to about 2.9% a day. The cost of zero: a rebalance loses a few wei to rounding, so one made before any fee is earned is refused. A vault de-risked before earning a fee since its last rebalance cannot put its funds back into the pool until the owner raises the slack through the timelock. Withdrawals are unaffected. `DeployHurdl.s.sol` now starts new vaults at zero.
  This case happened on the live vault. The Dec 3 de-risk left it holding only tUSD, so putting its funds back into the pool needed a re-ratio swap that a zero slack refuses. No contract was redeployed. On Dec 4 the owner raised the slack to 50 bps through the timelock ([proposed](https://sepolia.uniscan.xyz/tx/0xa13dff9c4998f13e2220d08d90b6e5ab4239073b724aa64e687d7e550e37d09e), [applied](https://sepolia.uniscan.xyz/tx/0xf37742cccf188cd1084ae274778512a12e357e2dc221a2905fa968ca0cfdaac3)). The pool's original outside liquidity was too thin for any such swap to stay inside the deviation guard, so more full-range liquidity was [added](https://sepolia.uniscan.xyz/tx/0xdf5a3476eff1b10594e3ecf9b7b00e9d0caa3a78461af3d0af595eaaa7edef5a). The curator then [rebalanced](https://sepolia.uniscan.xyz/tx/0xc1ecaf55307fe7313ad40afd231df9a328328eb81afc03fd029e79ec497b6d27) with a 21,000 tUSD swap at a cost of about 87 tUSD, and the slack went back to zero ([proposed](https://sepolia.uniscan.xyz/tx/0x281f7add73b411db687f349137fd316e7370393bb991675bade7d618b08cc617), [applied](https://sepolia.uniscan.xyz/tx/0x063e5df34406afd9b2bb8fb8e9e998e332c3615a1c4ea4543157e27b92827cfe)).
- Pools with native ETH are not supported. Both currencies must be ERC-20 tokens.
- A manager bond held as first loss is designed but not built.

## Contracts

| Contract | Chain | Role | Size |
|---|---|---|---|
| [HurdlHook](contracts/src/HurdlHook.sol) | Unichain | Hook, vault, alpha ledger, guardrails, roles, timelock | 23.1 KB |
| [HurdlLens](contracts/src/periphery/HurdlLens.sol) | Unichain | Snapshot, pending fees, deposit preview | 7.7 KB |
| [HurdlCallback](contracts/src/reactive/HurdlCallback.sol) | Unichain | Reactive callback receiver and the vault's sentinel | 2.4 KB |
| [HurdlReactive](contracts/src/reactive/HurdlReactive.sol) | Reactive Lasna | CRON checkpoints and the move detector | 4.8 KB |
| [AllowlistGate](contracts/src/gates/AllowlistGate.sol), [TokenHolderGate](contracts/src/gates/TokenHolderGate.sol) | Unichain | Optional deposit gates | under 1 KB |

## Tests

94 tests across eleven suites. All pass, and GitHub Actions runs them on every push.

| Suite | Tests | Covers |
|---|---|---|
| [HurdlHook.t.sol](contracts/test/HurdlHook.t.sol) | 34 | Deposits, withdrawals, the alpha fee, each guardrail, sentinel, timelock, pool creation, gates, oracle outage |
| [HurdlHook.fuzz.t.sol](contracts/test/HurdlHook.fuzz.t.sol) | 3 | Rounding cannot be gamed through deposit-withdraw loops or many small withdrawals |
| [HurdlInvariant.t.sol](contracts/test/invariant/HurdlInvariant.t.sol) | 5 | Under random actions, rebalances included: tokens back the books, booked liquidity matches the pool, withdrawals never fail, the mark never falls |
| [AlphaLedger.t.sol](contracts/test/libraries/AlphaLedger.t.sol) | 6 | Fee maths, including a property test that the fee leaves everyone at the new mark |
| [TwapOracle.t.sol](contracts/test/libraries/TwapOracle.t.sol) | 7 | TWAP maths, same-block manipulation, spacing, ring wrap-around |
| [HurdlReactive.t.sol](contracts/test/reactive/HurdlReactive.t.sol) | 28 | Subscriptions, CRON and swap handling, the move detector, callback authentication, the gas floors, relays the hook rejects, an unready reference |
| [HurdlSentinelIntegration.t.sol](contracts/test/HurdlSentinelIntegration.t.sol) | 3 | The real callback contract as a real vault's sentinel |
| [DepositGates.t.sol](contracts/test/gates/DepositGates.t.sol) | 8 | The allowlist and token-holder gates, including ERC-721 passes and two-step ownership |

Line coverage from `forge coverage --ir-minimum`:

| Contract | Lines |
|---|---|
| HurdlHook | 94.2% |
| HurdlLens | 93.1% |
| HurdlCallback | 93.1% |
| HurdlReactive | 100% |
| AllowlistGate, TokenHolderGate | 100% |

The three internal libraries are left out of this table. In this via-IR build forge does not attribute their lines to them: it reports AlphaLedger as never run, although its own suite calls it directly. AlphaLedger and TwapOracle have the suites listed above, and Valuation runs through the hook tests.

The invariant handler counts its rebalances. In five runs of 1,000 random calls each, 728 of 729 random rebalances passed the guardrails, and every invariant held. G3 rejected the other one. An earlier version of the handler let random de-risks freeze the curator for a day at a time, so few rebalances ran at all. The curator now waits out a freeze or cooldown before trying, and the suite fails if a run ends with no accepted rebalance. Rejections of out-of-bounds ranges are tested guardrail by guardrail in [HurdlHook.t.sol](contracts/test/HurdlHook.t.sol).

```bash
cd contracts
forge test
forge coverage --ir-minimum --report summary
```

## Deployment

The first versions of the four scripts below were rehearsed end to end on local forks of Unichain Sepolia and Reactive Lasna. The rehearsal covered deposits, trading, checkpoints, a rebalance, and a de-risk callback that pulled liquidity and froze the manager. Each script records addresses in `contracts/deployments/1301.json`.

Fund the deployer with Unichain Sepolia ETH, and with lREACT on Lasna. To get lREACT, send Sepolia ETH to Reactive's faucet contract at `0x9b9BB25f1A81078C544C829c5EB7822d747Cf434`, which pays 100 lREACT per ETH.

```bash
cd contracts
forge script script/DeployHurdl.s.sol       --rpc-url unichain_sepolia --broadcast --private-key $PK
forge script script/DeployReactive.s.sol    --rpc-url lasna            --broadcast --private-key $PK
forge script script/DeployCallback.s.sol    --rpc-url unichain_sepolia --broadcast --private-key $PK
START_TICK=<pool tick> forge script script/ConfigureReactive.s.sol --rpc-url lasna --broadcast --private-key $PK
```

Then [Demo.s.sol](contracts/script/Demo.s.sol) walks through deposits, trades, checkpoints, rebalances and a sharp move.

The Unichain Sepolia contracts are verified on Uniscan, including the test tokens and the routers.

| Deployment | Address |
|---|---|
| HurdlHook, Unichain Sepolia | [`0x8d1Eb642C42054e9C11c5b44341392Cac077d080`](https://sepolia.uniscan.xyz/address/0x8d1Eb642C42054e9C11c5b44341392Cac077d080) |
| HurdlLens, Unichain Sepolia | [`0xbB303Db4a44D3026D6230021653183793BB6b128`](https://sepolia.uniscan.xyz/address/0xbB303Db4a44D3026D6230021653183793BB6b128) |
| HurdlCallback, Unichain Sepolia | [`0x27DCc575Db7D8dD22A87581d8133379FdFd4dAce`](https://sepolia.uniscan.xyz/address/0x27DCc575Db7D8dD22A87581d8133379FdFd4dAce) |
| HurdlReactive, Lasna | [`0xd4C5eAd9af3a95c4DC2630A792690759168395C0`](https://lasna.reactscan.net/address/0xd4C5eAd9af3a95c4DC2630A792690759168395C0) |
| Previous hook, replaced Dec 3 (see below) | `0x11087bf590e57FA35E6d62B246ce22b015769080`, with callback `0x69e4ec03Bd670E676F57426f404610d269e177E7` and reactive `0xaC66a8EF6eBC09b9d6650aA963D245EfEEaa10F8` |
| First callback and reactive, replaced Nov 30 | `0xe0779AA11fa2D5084AE20C2d3b34FdffD7125cC0`, `0xC67D94330F9f4e1DFb99eD647Bcc250aff638aF0` |

Callbacks that fired on Unichain Sepolia, sent by Reactive's callback proxy:

- **De-risk on the current hook:** [`0x1cef9682…`](https://sepolia.uniscan.xyz/tx/0x1cef9682f82d8a21109756d89b5b792742d2707761564fc4ff7b600796ff5d47) followed a 4% drop within five seconds. It pulled the liquidity and froze the curator, and recorded `FeeDeferred` instead of paying a fee, because the reference had not yet caught up with the move.
- **De-risk after the detector fix:** [`0x34807d8a…`](https://sepolia.uniscan.xyz/tx/0x34807d8a0f4a83e80db9259660c0174422c1111c9585acb89582e301cb8dad7f) caught a single 400-tick swap after a quiet spell, the case the first detector missed.
- **First de-risk:** [`0xe3aa3eca…`](https://sepolia.uniscan.xyz/tx/0xe3aa3eca0efdf03d95ff5c5a597bdcb56d7eccfc19a79c3cead325fb07e6a3ce) followed a 405-tick move and pulled all the vault's liquidity.
- **First CRON checkpoint:** [`0x01bd725e…`](https://sepolia.uniscan.xyz/tx/0x01bd725ed93348aa2c543219288f65b42bf0b6e9f2b89633d4e9b8e3689e6086) relayed a checkpoint with no manual trigger.

**Why the hook was redeployed on Dec 3.** Rehearsing the demo exposed a fee bug. Right after a sharp move the reference price lags, and liquidity that has just traded at the new price is valued at the old one, so the vault briefly looks ahead of holding when it is behind. The de-risk that follows settled the fee at that moment and paid the curator. It happened on the previous hook, where a test price push minted 3.5287 fee shares. The hook now defers the fee while spot is more than a quarter of the deviation guard away from the reference, and settles it at the next accrual after the reference catches up. A test reproduces the case, and the live de-risk above shows the fix.

## Status

The submission deadline is December 3, 2026.

| Component | Status |
|---|---|
| Hook: vault, alpha ledger, guardrails, sentinel, timelock, gates | Done |
| Reactive contract and Unichain callback | Done |
| Unit, fuzz, invariant and integration tests | Done, 94 passing, run in CI |
| Replay harness and results | Done |
| Deployment scripts, rehearsed on forks | Done |
| Unichain Sepolia: hook, lens and pool | Live, redeployed Dec 3 with the fee fix; deposit, trades, checkpoints and rebalances run |
| Reactive contract on Lasna and Unichain callback | Live; CRON checkpoint and de-risk callbacks have fired |
| Frontend: landing page (Next.js) | Done |
| Frontend: vault dashboard | Done, reading the live vault |

## Repository layout

```
contracts/   Foundry project: hook, libraries, Reactive contracts, tests, scripts, replay
frontend/    Next.js curator and depositor dashboard
README.md
```

## Frontend

The landing page is a Next.js app in `frontend/`. It explains the mechanism, includes a fee calculator, and shows the replay results. It has been checked at widths from 320px to 1920px with no horizontal scrolling.

The dashboard at `/app` reads the live vault on Unichain Sepolia and the reactive contract on Lasna, and sends real transactions through a browser wallet. Its test tokens are free to mint from the deposit tab. The curator form simulates each rebalance against the hook, so its guardrail results are the contract's own. Event history comes from Blockscout, because the public RPC serves only 1,000 blocks of logs. The actions were tested with a simulated wallet on a local fork.

```bash
cd frontend
npm install
npm run dev        # http://localhost:3000
npm run build      # production build
```

## Built with

- [Uniswap v4](https://docs.uniswap.org/contracts/v4/overview) core and periphery.
- [OpenZeppelin Uniswap Hooks](https://github.com/OpenZeppelin/uniswap-hooks) v1.2.1.
- [Reactive Network](https://dev.reactive.network/), using `reactive-lib-omni`, on the Lasna testnet.
- Target chain: Unichain Sepolia (chain id 1301).
- Testnet and test tooling from dependencies, used unmodified: v4-core's `PoolSwapTest` and `PoolModifyLiquidityTest` routers and its `Deployers` test fixture, v4-periphery's `HookMiner`, solmate's `MockERC20` for the test tokens, and forge-std.

All contract, test, replay and frontend code in this repository was written during the UHI11 Hookathon, November 16 to December 3, 2026. Third-party code enters only through the dependencies listed above.

## License

MIT. See [LICENSE](LICENSE).

# Hurdl

**A Uniswap v4 hook for curated liquidity that pays the curator only for beating HODL.**

UHI11 Hookathon, Active Management & Curation track.

Depositors pool tokens into a concentrated position that the hook owns and a curator manages. The curator earns a performance fee, but only on returns above what depositors would have had if they had simply held the tokens they deposited. Every action the curator can take is bounded inside the hook, and depositors can always exit.

---

## The problem

Active LP management is sold on returns, but LP returns are mostly the market moving, not the manager adding value.

- Over Oct 2025 to Oct 2026, positions in the eight busiest Uniswap v3 pools on Ethereum earned $41.6M in fees and lost $60.6M to price moves. That is a net loss of $20.4M against holding, after gas. Only 34% of closed positions beat holding ([Bitquery](https://bitquery.io/investigations/uniswap-v3-lp-returns)).
- More than 99.99% of an LP's return variance is market exposure, not anything the LP controls ([Milionis et al.](https://arxiv.org/abs/2208.06046)).
- Liquidity managers still charge fees on gross swap fees or on vault value. A vault that rises 30% in a rally while lagging plain holding still pays its manager on the full 30%.
- Lending vaults give curators timelocks, caps, allowlists and veto roles. LP range managers have no equivalent, and the failures show it: Gamma lost funds to spot-price manipulation of its share accounting, and Bunni v2 was drained of $8.4M through a share-rounding error.

## How Hurdl works

### The alpha ledger

The hook keeps a **HODL basket**: the tokens depositors would hold had they never deposited. At every checkpoint it values the vault and the basket at the same reference price. Their ratio is the excess-return index:

```
E = vault value / basket value        (1.0 = exactly matched holding)
```

Price moves change both values together, so market exposure largely cancels. What moves `E` is what the curator controls: swap fees earned, minus divergence loss, minus the cost of rebalancing.

- **Fee only on alpha.** The performance fee is a share of `E`'s rise above its high-water mark. If the vault lags holding, the fee is zero, however much the vault's value rose.
- **Paid in shares.** The fee is minted as new shares to the curator, so no tokens are sold and the position is never touched to pay it.
- **Fair entry.** A new deposit adds to the basket in proportion, so the newcomer neither inherits nor dilutes the index of existing depositors. Hedge funds call this equalization.
- **Manipulation-resistant valuation.** Valuations use a time-weighted average price the hook records for its own pool, never the spot price. Deposits and withdrawals are priced pro rata by each holder's slice of the position and idle balances, so no price enters share accounting at all.

### Curator guardrails

The curator can move the range, and the hook enforces five limits on every rebalance:

| # | Guardrail | What it stops |
|---|---|---|
| G1 | Minimum range width | Ultra-narrow ranges, the worst-performing width bucket in the data |
| G2 | Minimum time between rebalances | Churning positions and repeatedly locking in losses |
| G3 | A rebalance cannot cost more than the fees earned since the last one | Rebalances that pay for themselves out of depositors' principal |
| G4 | New range centre must sit near the reference price | Re-centring depositors around a price the curator just pushed |
| G5 | The hook only ever touches its own pool | Moving depositor funds to a pool the curator controls |

There is also a deviation guard: deposits and rebalances only run while the spot price is close to the reference price.

### Roles

- **Curator (manager):** sets the range within the guardrails and earns the performance fee.
- **Sentinel:** can only reduce risk. It can pull all liquidity out of the pool into idle balances and freeze the curator for a bounded time. It can also veto queued configuration changes.
- **Owner:** proposes configuration changes, including the fee rate, guardrail values and roles. Every change waits behind a timelock, so depositors can leave before it takes effect.
- **Depositors:** can always withdraw. No pause, oracle failure, deposit gate or freeze can block an exit.

### Automation with Reactive Network

A reactive contract on Reactive Network's Lasna testnet drives two callbacks into Unichain Sepolia:

1. **Checkpoint on a schedule.** A Reactive CRON subscription triggers regular checkpoints, which collect swap fees and settle the performance fee.
2. **De-risk on a sharp move.** The reactive contract follows the pool's swap events and tracks how far the price moves within a short window. When a move crosses its threshold, it calls the sentinel. The sentinel contract on Unichain re-checks the spot-versus-reference gap on-chain before pulling liquidity, so a faulty signal can at worst make the vault passive.

A permissionless `checkpoint()` call covers the same path if Reactive delivery is delayed.

### Optional deposit gate

A pluggable gate can restrict who deposits and who can receive shares, for example an allowlist or a token-holding check. Withdrawals are never gated.

## Measuring the claim

A replay harness runs a historical Unichain ETH/USDC swap tape through three curators: a passive wide range, a naive re-centering strategy, and a Hurdl-guarded strategy. It reports, for each:

- Return against holding.
- Fees a curator would collect under a vault-value high-water mark versus Hurdl's alpha mark.

The gap between those two fee lines is how much depositors overpay when managers are paid on market exposure.

## Status

The submission deadline is December 3, 2026. This section is updated as work lands.

| Component | Status |
|---|---|
| Alpha ledger maths, valuation and TWAP oracle libraries | Written, tests in progress |
| Hook: vault shares, deposits, withdrawals, rebalancing, guardrails, sentinel, timelock | In progress |
| Deposit gates | In progress |
| Reactive contract and Unichain sentinel callback | In progress |
| Foundry unit, fuzz and invariant tests | In progress |
| Replay harness and results | Not started |
| Unichain Sepolia and Lasna deployment | Not started |
| Frontend | Not started |

## Repository layout

```
contracts/   Foundry project: hook, libraries, Reactive contracts, tests, scripts
frontend/    Curator and depositor dashboard
README.md
```

## Build and test

Requires [Foundry](https://book.getfoundry.sh/).

```bash
git clone --recurse-submodules <repo-url>
cd hurdl/contracts
forge build
forge test
```

## Built with

- [Uniswap v4](https://docs.uniswap.org/contracts/v4/overview) core and periphery.
- [OpenZeppelin Uniswap Hooks](https://github.com/OpenZeppelin/uniswap-hooks) v1.2.1.
- [Reactive Network](https://dev.reactive.network/) contracts on the Lasna testnet.
- Target chain: Unichain Sepolia (chain id 1301).

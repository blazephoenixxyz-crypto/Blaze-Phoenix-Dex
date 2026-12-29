# Blaze Phoenix — DEX Routing

How Blaze Phoenix finds, scores, and executes a trade across many venues — all
on-chain. This document covers routing only; see `WHITEPAPER.md` for the full
system. A risk-ranked review scope (`../audit/SCOPE.md`) is referenced by prior
versions of this document but does not yet exist in this repository.

> [!NOTE]
> The four-chain gas table in §4 is carried over from an earlier measurement
> campaign whose harness isn't part of this repository, so treat those
> particular figures as indicative rather than reproducible. Gas, price
> impact and slippage measured by this repo's own suite are in
> `../REPORTS.md`; `../TESTING.md` covers what is tested today.

---

## 1. On-chain solving

Mainstream aggregators compute routes on off-chain infrastructure and submit the
result, introducing a trusted process and a staleness window. Blaze Phoenix puts
the solver **on-chain**: `Solver.findBestRoutePlan(tIn, tOut, amountIn)` is a
`view` function that returns the best route plus a runner-up. Because it is a
view, an ordinary trader obtains a trustless quote with a **free `eth_call`** —
no servers, relayers, or signing. The same on-chain function can be called inside
a transaction, making an **atomic on-chain solve-then-swap** possible with no
off-chain solver in the trust path.

The Router never trusts the route it is handed. The protocol floor is recomputed
on-chain from the *realised* output and *measured* price impact, never read from
caller-supplied route fields — a route can only tighten protection, never relax
it.
In short, the route is a proposal and the floor is a verdict.

## 2. Route topologies

The Solver searches a deliberately small space, bounded by two constants of the
Core that the Router enforces too: at most **two hops** (`MAX_HOPS`) and at most
**five legs per hop** (`MAX_LEGS_PER_HOP`), so ten legs a route:

- **Direct** — `tIn → tOut` in one hop, splitting the input across up to five
  parallel pools of the pair.
- **Bridge** — for exotic↔exotic pairs with no single deep venue, route through
  one registered intermediary (up to three bridge tokens in the Hub, typically WETH
  or USDC): `tIn → bridge → tOut`, each of the two stages splitting across up to
  five pools of its pair.

The Solver evaluates four topologies - direct and one per bridge slot - and returns
the highest-scoring route per trade, with the runner-up as a fallback: direct when
a venue is deepest, composed when splitting or the bridge pays. Until 2026-11-06 it
also built three-hop routes over two bridges (thirteen topologies).

## 3. Capital-anchored split

Allocating a split on full-input rates conflates price *quality* with pool
*depth*: a small but healthy pool shows a poor full-input rate purely from its own
impact, and filtering on that rate discards good small pools on large trades. The
Solver separates the two signals:

1. **Quality filter** — quote each candidate with a small probe (≈ `x/100`, so the
   marginal rate is essentially spot) and keep only those inside the band around the
   depth-weighted median rate. A row's width in the band is its fee and its error bound,
   whose impact term is taken at the order's size rather than the probe's (since
   2026-11-13), so a book thin against the order cannot read as narrow and become the
   band's base.
2. **Depth allocation** — allocate the survivors by capacity (the fitness/`Ψ`
   weight), so a well-priced small pool is kept but receives proportionally less.

The standing guarantee is `split ≥ best single venue`.

## 4. Deterministic discovery & the freshness gate

Venues are not hardcoded. Each registered factory carries a *mode* and, for
CREATE2 venues, an init-code hash; the Hub derives candidate pool addresses on the
fly and keeps those with deployed code. A coherence guard rejects structurally
impossible `(kind, mode, initHash, fees)` combinations at registration. One
init-code hash works across chains for Uniswap-V3-shaped venues.

> **CORRECTED 2026-08-21: this section was out of date.**
> The claim "the full CREATE2 sweep is the dominant cost of an on-chain solve"
> and the -72% to -80% table below were **refuted by measurement**:
>
> | where | discovery / solve |
> |---|---|
> | local harness (mock) | 95,663 of 208,844 |
> | **Base fork @49,800,000** | **75k of 2.17M = 3.4%** |
>
> The dominant cost is the **quote**: up to 8 candidates per pair (`MAX_CANDIDATES` at
> the time; since the 2026-10-27 funnel change no count cuts the funnel: every row of the
> pair that is not dust, measured against the rest of the pair in `Solver._dropDust`, is
> quoted), 3 pairs per solve, each through `universalQuote` (delegatecall + staticcalls to
> the venue). The freshness gate that would skip discovery **almost never fires**:
> `MIN_FRESH_VENUES = 3` per pair, but `recordSwap` only records the legs that were
> **executed** (1-2 per pair since the single-leg collapse), so `rn < 3` always.
> See `test/fork/DiscoveryCostBreakdown.t.sol` and `test/fork/OnchainDiscoveryCost.t.sol`.


~~The full CREATE2 sweep is the dominant cost of an on-chain solve. The registry
records the venues a pair actually trades through, so the Solver treats it as a
**warm cache**: it unions registered venues with a sweep, but **skips the sweep**
when the pair already has at least three registered venues active within a
wall-clock window (`block.timestamp`, so the window is identical real time on
every chain — no per-chain block-cadence assumption). New, thin, or dormant pairs
still run a full discovery, so freshly-deployed pools are picked up after the
window lapses. This is a **gas/coverage knob, never a safety one** — the on-chain
floor protects every fill regardless of registry staleness.

Fork-measured WETH/USDC quote gas, full discovery vs. warm registry:

| Chain | Full discovery | Warm registry | Reduction |
|---|---|---|---|
| Ethereum | 715k | 199k | −72% |
| Arbitrum | 763k | 209k | −73% |
| Base | 790k | 207k | −74% |
| Optimism | 632k | 130k | −80% |

## 5. Search quote vs. binding quote

Two quote regimes serve two purposes:

- **Search quote (Solver).** The route space is scored with the Core's output
  functions. A V4 pool is quoted by walking its own book: the Core reads the
  pool's price, liquidity, tick bitmap and ticks from the PoolManager through
  `extsload` and applies the manager's own step arithmetic over up to sixteen
  stretches (`Core.v4WalkOut`), so the figure that ranks a V4 venue is the
  figure its leg promises and the Router re-quotes in frame. V3-family pools are
  scored on the current tick's liquidity under a capacity clamp against the
  pool's real balance. Any divergence from the realised fill is bounded on-chain
  by the iron floor: a route whose realised output falls below the re-derived
  floor **reverts** rather than fills — the worst case is a failed transaction,
  never a silently bad one.
- **Binding quote (Quoter).** The trader-facing number is produced by the Quoter's
  exact pass — *revert-extraction*: the pool's own swap is run and rolled back, so
  the displayed number equals the executed number with no tick approximation.

Search is fast under a hard floor, tick-aware for V4; the binding quote is exact.

## 6. Execution

The Solver produces a route; the Router executes it atomically or reverts, and is
the only contract that moves funds. It walks the route's hops in sequence and
dispatches each leg to the venue-appropriate primitive by kind:

- **V2 / Solidly** — push-then-swap with on-path output; the fee-on-transfer
  branch recomputes from the *measured* received balance.
- **V3 / Algebra / CL** — callback swap with the pool committed in transient
  storage; the callback may pull at most the current leg's budget.
- **V4** — `unlock → swap → sync → settle → take`; hooks that return deltas are
  rejected up front.

A bridge route's second stage is rescaled against the **actual** balance the first
stage produced, not the quoted balance. The fee is charged once, on the measured
input of the first hop whose input is a registered bridge coin (or, on a direct
swap into a bridge coin, on the realised output after the floor). The floor is
enforced on the realised output, and the Router ends with zero residual balance
in every token that moves the amount it is asked to move (the share-token bound
is stated in `SHARED_QUANTITIES.md`, row "Router balance after settlement").

## 7. Validation summary

Measured at commit `b9db56d` (2026-10-22), by the commands in [`../TESTING.md`](../TESTING.md):
338 `.t.sol` files — 308 local, 30 on forked live liquidity — holding 2,236
`test*` / `invariant*` / `check*` declarations, 48 of them stateful `invariant_*`
campaigns; and 625 curated mutants, each paired with the named test that must fail
when it is applied. The routing logic this document describes is tested by name:
the split gate against every survivor (`test/SplitGateSeesEverySurvivor.t.sol`),
the capacity clamp (`test/RouterPhysicalMassCap.t.sol`), the bridge term of the
registry (`test/FrozenAtWriteProbes.t.sol`), the V4 walk against a specification
swap (`test/V4TickWalk.t.sol`), and a hostile-venue matrix
(`test/regime/HostileVenueMatrix.t.sol`). Every merge is gated by the suite, the
Halmos proofs, Slither, the gas ledger and an EIP-170 size guard with margin; the
mutation guard, the fork tests on an archive RPC and the Certora proofs run
alongside and report. The on-chain floor bounds any
divergence between a search quote and the realised fill (§5).

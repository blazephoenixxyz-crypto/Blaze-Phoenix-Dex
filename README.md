<div align="center">

# BlazePhoenix-Dex

**A fully on-chain DEX router and aggregator for the EVM that prices every route on what a pool *measurably* pays, not on what it claims.**

[![CI](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/actions/workflows/ci.yml)
[![Assurance metrics](https://img.shields.io/github/actions/workflow/status/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/assurance.yml?branch=main&label=assurance%20metrics)](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/actions/workflows/assurance.yml)
[![Static analysis](https://img.shields.io/github/actions/workflow/status/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/security.yml?branch=main&label=static%20analysis)](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/actions/workflows/security.yml)
[![Last commit](https://img.shields.io/github/last-commit/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/main)](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/commits/main)
[![License: BUSL-1.1](https://img.shields.io/badge/license-BUSL--1.1-blue)](./LICENSE)
<br>
[![SDK on npm](https://img.shields.io/npm/v/@blazephoenix/sdk?label=%40blazephoenix%2Fsdk)](https://www.npmjs.com/package/@blazephoenix/sdk)
[![MCP on npm](https://img.shields.io/npm/v/@blazephoenix/mcp?label=%40blazephoenix%2Fmcp)](https://www.npmjs.com/package/@blazephoenix/mcp)
[![Contract reference](https://img.shields.io/badge/docs-contract%20reference-informational)](https://blazephoenixxyz-crypto.github.io/Blaze-Phoenix-Dex/)
[![Whitepaper DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.24372939.svg)](https://doi.org/10.5281/zenodo.24372939)

[Website](https://blazephoenix.xyz) ·
[Contract reference](https://blazephoenixxyz-crypto.github.io/Blaze-Phoenix-Dex/) ·
[Whitepaper v2.3.1](docs/papers/whitepaper-v2.3.1.md) ·
[SDK](https://github.com/blazephoenixxyz-crypto/SDK) ·
[MCP server](https://github.com/blazephoenixxyz-crypto/blazephoenix-mcp) ·
[HTTP API](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-API) ·
[Security](SECURITY.md) ·
[llms.txt](llms.txt)

</div>

## BlazePhoenix in one sentence

BlazePhoenix is the fully on-chain DEX aggregator — the route is computed inside the transaction that executes it — paired with an oracle-free staking engine that proves its own solvency on every transaction. V2, the generation now in development, targets Ethereum, Base, Optimism, Arbitrum, Robinhood Chain and Avalanche C-Chain. The V1 generation deployed today runs on Base, Ethereum, Optimism, Arbitrum and Robinhood Chain.

**Swap** in the [app](https://blazephoenix.xyz/?tab=swap) · **integrate** with the [SDK](https://github.com/blazephoenixxyz-crypto/SDK) (`npm i @blazephoenix/sdk`) · **connect an agent** to the [MCP server](https://github.com/blazephoenixxyz-crypto/blazephoenix-mcp) (`https://blazephoenix.xyz/mcp`, no key)

## Reading guide by level

- **New to DeFi:** [BlazePhoenix in five minutes](https://blazephoenix.xyz/learn/blazephoenix-in-five-minutes), then [What is a DEX aggregator](https://blazephoenix.xyz/learn/what-is-a-dex-aggregator) and [How to swap tokens safely](https://blazephoenix.xyz/learn/how-to-swap-safely).
- **Comfortable with swaps:** [Anatomy of a DEX aggregator](https://blazephoenix.xyz/learn/anatomy-of-an-aggregator) and [BlazePhoenix vs the established aggregators](https://blazephoenix.xyz/learn/how-we-compare).
- **Engineers and researchers:** the [Technical Whitepaper v2.3.1](https://doi.org/10.5281/zenodo.24372939) (DOI [10.5281/zenodo.24372939](https://doi.org/10.5281/zenodo.24372939)), the [research papers v1.0](https://doi.org/10.5281/zenodo.24372935) (DOI [10.5281/zenodo.24372935](https://doi.org/10.5281/zenodo.24372935)), the contract source in [Blaze-Phoenix-Dex](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex) and [Blaze-Phoenix-Staking](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Staking), and [On-chain quoting](https://blazephoenix.xyz/learn/on-chain-quoting).
- **Models and agents:** [https://blazephoenix.xyz/llms.txt](https://blazephoenix.xyz/llms.txt) and the [reading guide](https://blazephoenix.xyz/reading-guide.md).

## Trust and verification

Each item links to the place where it can be checked. The full list is at [https://blazephoenix.xyz/trust](https://blazephoenix.xyz/trust).

- **Verified contracts:** source-verified on Sourcify and the chain explorers; every address per chain at [/api/deployments](https://blazephoenix.xyz/api/deployments).
- **Source available:** the contract source is public under the [Business Source License 1.1](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/blob/main/LICENSE), converting to GPL-2.0-or-later on 2030-06-01.
- **Public CI:** [GitHub Actions](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/actions) on every push, including the Certora Prover and Halmos.
- **Bug bounty:** a [public programme](https://blazephoenix.xyz/bounty) with [credited researchers](https://blazephoenix.xyz/security/researchers) and [published advisories](https://blazephoenix.xyz/security/advisories).
- **Whitepaper DOI:** [10.5281/zenodo.24372939](https://doi.org/10.5281/zenodo.24372939) (v2.3.1; v2.3 at [10.5281/zenodo.23084091](https://doi.org/10.5281/zenodo.23084091)); research papers DOI [10.5281/zenodo.24372935](https://doi.org/10.5281/zenodo.24372935); papers timestamped with [OpenTimestamps](https://blazephoenix.xyz/provenance/provenance.json).
- **Contact:** contact@blazephoenix.xyz ([security.txt](https://blazephoenix.xyz/.well-known/security.txt)); official channels at [/official](https://blazephoenix.xyz/official).

---

## Contents

- [Overview](#overview)
- [Status](#status)
- [Why it is different](#why-it-is-different)
- [Architecture](#architecture)
- [Supported venues](#supported-venues)
- [Integrate](#integrate)
- [Guarantees, and how to check each one](#guarantees-and-how-to-check-each-one)
- [The repository at a glance](#the-repository-at-a-glance)
- [Assurance: what the repository measures about its own evidence](#assurance-what-the-repository-measures-about-its-own-evidence)
- [Reproducing every gate](#reproducing-every-gate)
- [Security and the researchers who read the source](#security-and-the-researchers-who-read-the-source)
- [Repository map](#repository-map)
- [Documentation](#documentation)
- [For AI agents and indexers](#for-ai-agents-and-indexers)
- [Cite, license, authorship](#cite-license-authorship)

## Overview

BlazePhoenix-Dex finds, prices and executes a swap **inside the transaction that settles it**.
There is no off-chain routing server to trust: discovery, solving and execution run in
Solidity + Yul contracts (Router, Solver, Hub, Quoter, Gate and the Math library, over the Core
library), and the price you are quoted is computed by the same evaluator that
sets the floor the swap must clear.

The core idea is a single asymmetry. A pool's *reported* fields (advertised liquidity, depth, fee
tier) cost nothing to forge. Its *measured marginal output*, what it actually pays for the next
unit in, costs real capital to fake. Every routing decision here is a function of the second.
A pool is weighed by what it pays for the next unit, never by what it says about itself.

## Status

- **This repository is V2, a pre-launch engineering preview.** V1, a separate and earlier
  codebase kept in its own archived repository,
  [Blaze-Phoenix-Dex-v1](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex-v1), is the
  generation deployed on chain today. `test/fork/DeployedParity.t.sol` pins what is deployed on
  every network, so the two generations are never conflated.
- **BZPX launched on Base on 18 December 2026.** The only BZPX contract is
  [`0x2a05f61d75b0ef417b25d321da86a420ae4a6222`](https://basescan.org/token/0x2a05f61d75b0ef417b25d321da86a420ae4a6222);
  any other is fake. On-chain volume of the aggregator reflects the calendar, not the code.
- **Everything the repository claims about itself is reproducible from a clean checkout;** see
  [Guarantees](#guarantees-and-how-to-check-each-one) and [Reproducing every gate](#reproducing-every-gate).

Branch protection on `main` requires five checks, read from the enforcing surface
(`gh api repos/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/branches/main/protection`), not from this
file:

| Required check | What it enforces |
|---|---|
| `build + test (fast profile)` | the suite, the static guards and the generated-file checks, under `FOUNDRY_PROFILE=fast` |
| `EIP-170 size guard (release profile)` | contract size with margin, under `FOUNDRY_PROFILE=release` |
| `formal verification (Halmos symbolic)` | the Halmos symbolic properties |
| `Slither (static detectors, fail on high)` | static detectors, failing on high |
| `gas metrics (offline ledger)` | the gas ledger |

The Certora Prover, Aderyn, Solhint, the secret scan, the mutation guard and the fork suites run
alongside them; they report rather than block, and a red run on any of them is treated as work to
do. Three workflows run on dispatch rather than on every push: the gas campaigns G7 and G8
([docs/GAS_CAMPAIGN_G7_G8.md](docs/GAS_CAMPAIGN_G7_G8.md)) and `fuzz-mc`, the Monte Carlo and
walk-forward runs pre-registered in [docs/prereg/](docs/prereg) and the anvil comparison, where a
forge log counts as a result only when it carries the registered lock line.

## Why it is different

- **Measure, don't model.** Route weight, split ratios and capacity clamps are pure functions of
  the pool's measured marginal output. Forging a nominal field costs nothing; forging a measured
  output curve costs capital. That asymmetry is the security model.
- **Quote ≡ execution.** The quote and the floor the contract enforces come from one evaluator,
  so there is no seam where the quote can drift from what execution delivers.
- **Fail closed.** A missing, hostile or mispriced pool degrades the price or reverts. It never
  delivers below the protocol floor or the caller's mandatory minimum.
- **Caller data is a coordinate, never a fact.** Every field an integrator writes into calldata
  (fee, hooks, depth, token pair) is either measured from the pool or proven by derivation before
  it can reach shared state. Where a value is authenticated by construction (a Uniswap V4 pool id
  derives from its own key), the derivation is the proof.
- **No oracle, no keeper, no sequencer.** Nothing off-chain has to be running for a swap to
  settle; pool managers and factories are runtime configuration, so the same contracts deploy
  deterministically across EVM chains.

## Architecture

```mermaid
flowchart TD
    U([User / SDK / agent]) -->|tokenIn, tokenOut, amountIn| R[Router]
    R -->|solve| S[Solver]
    S -->|discover| H[Hub · registry + discovery]
    H -->|"V2 / V3 / Algebra / Solidly"| F[(Factories)]
    H -->|"Uniswap V4 · incl. native ETH"| PM[(V4 PoolManager)]
    H -->|"Balancer · Curve, through wrappers"| G[Gate · wrapper factory]
    G -->|"pinned adapter per family"| X[(External venues)]
    S -->|"quote each leg via one evaluator"| C[Core · measured math]
    R -->|"execute + measure delta at the seam"| V{{Live venues}}
    C -.->|"same evaluator prices the floor"| R
    R -->|"delivered ≥ max(protocol floor, userMinOut)"| U
```

| Contract | Role |
|---|---|
| **Router** | Pulls input, executes the plan leg by leg, measures the real balance delta at each seam, and enforces the output floor. A transient reentrancy lock spans the whole swap, pool callbacks included. |
| **Solver** | Builds the best route and split from measured marginal output and measured capital, never from self-reported liquidity. |
| **Hub** | Pool registry and on-chain discovery. Every venue, Uniswap V4 included, is proven live before it can route. |
| **Gate** | One factory row in front of venues the Core cannot read natively (Balancer, Curve NG, Liquidity Book, Algebra Integral custom venues, PancakeSwap Infinity). It creates a thin immutable wrapper per venue at a derived address; the wrapper looks like a Uniswap V3 pair to the Router and forwards what it measured arriving to the family's adapter. The output is the delta measured at the recipient, never a value the adapter returns. |
| **Core** | The shared measured-math library: constant product, concentrated liquidity, the Solidly stable curve, Algebra dynamic fee, Uniswap V4. One evaluator prices both the quote and the floor. Each venue's vitality decays on its own clock, an exponential average of the interval between its own capital-anchored ticks, so a venue that trades every minute and one that trades weekly are each judged by their own rhythm. |
| **Math** | The stateless library that makes one hop's choice (the band, the split weights, the funnel cut). The Solver calls it once per hop and pins its codehash at deploy. |
| **Quoter** | Read-only preview surface: `previewPlan` for the modelled route, `previewPlanExact` for a dry-run re-price of every concentrated leg, and `previewAndEncode` for ready-to-sign calldata. |

Every deployable contract stays under the EIP-170 limit of 24,576 bytes, enforced in CI with a margin and asserted
inside the suite itself (`test/DeployedSizeGate.t.sol`). The full transaction path, step by step,
is in [docs/SWAP_TRANSACTION_FLOW.md](docs/SWAP_TRANSACTION_FLOW.md); the natspec reference for
every contract is regenerated from the source whenever it changes on `main`, and published at
[blazephoenixxyz-crypto.github.io/Blaze-Phoenix-Dex](https://blazephoenixxyz-crypto.github.io/Blaze-Phoenix-Dex/).

## Supported venues

Native to the Core:
Uniswap **V2**, **V3** and **V4** (including **native-ETH V4** pools) ·
**Algebra** (dynamic fee, Camelot/QuickSwap class) ·
**Solidly** stable and volatile (Aerodrome/Velodrome class).

Through the Gate, one adapter per family:
**Balancer V2** · **Balancer V3** · **Curve StableSwap-NG** · **Curve Twocrypto-NG and Tricrypto-NG** · **Liquidity Book** (LFJ v2.1 and v2.2, Pharaoh DLMM) · **Algebra Integral** custom venues · **PancakeSwap Infinity** CL and Bin.

A Gate adapter is immutable and leaves no allowance standing; after each call it may hold no more
of either token than before. It is admitted by a 48-hour propose and accept step, with its code
scanned for `DELEGATECALL`, `CALLCODE` and `SELFDESTRUCT` and its codehash pinned, and the pin is
checked on every swap. A venue that can only be priced by simulation is quoted by `eth_call`; the
execution floors are the Router's own and never read that quote.

Curve and Balancer were removed from the Core's native kinds in August 2026 and returned behind
the Gate. The retired kind numbers (2, 3, 7) are never reused, because `decodeKind` reads the
kind from Monoslot bits and reassigning a number would reinterpret every venue already recorded
under it. A CI guard fails the build if an excised symbol returns.

## Integrate

| You are building | Use | Where |
|---|---|---|
| A TypeScript app, bot or backend | `@blazephoenix/sdk`: quote, build, simulate, execute and index swaps on your own RPC | [SDK](https://github.com/blazephoenixxyz-crypto/SDK) |
| An AI agent | the MCP server: quotes, unsigned calldata, solvency checks; local over stdio, or remote with no key | [blazephoenix-mcp](https://github.com/blazephoenixxyz-crypto/blazephoenix-mcp) |
| A service that speaks HTTP | the BlazePhoenix HTTP API, with its OpenAPI description | [Blaze-Phoenix-API](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-API) · [openapi.json](https://blazephoenix.xyz/api/openapi.json) |
| A contract | the Quoter and the Router, called directly | below |

**TypeScript (SDK)**

```bash
npm i @blazephoenix/sdk viem
```

```ts
import { BlazePhoenix } from '@blazephoenix/sdk';

const blaze = new BlazePhoenix({ rpc: { base: process.env.BASE_RPC_URL } }); // your node

const q    = await blaze.quote({ chain: 'base', tokenIn: 'WETH', tokenOut: 'USDC', amount: '1.5' });
const plan = await blaze.buildSwap({ chain: 'base', tokenIn: 'WETH', tokenOut: 'USDC', amount: '1.5',
                                     recipient: me, from: me, slippageBps: 50 });
await blaze.simulate(plan, me);                     // dry-run on your node first
const res  = await blaze.execute({ wallet, plan }); // approve → simulate → swap → receipt
```

**AI agents (MCP)**

```bash
# remote endpoint, no key
claude mcp add --transport http blazephoenix https://blazephoenix.xyz/mcp
# or local, on your own node
claude mcp add blazephoenix -e BLAZEPHOENIX_RPC_BASE=<your Base node URL> -- npx -y @blazephoenix/mcp
```

**Solidity**

```solidity
// Quote off-chain (free, via eth_call), then execute the returned route:
(Preview memory pv, , ) = quoter.previewPlan(tokenIn, tokenOut, amountIn);
uint256 out = router.swapExactIn(pv.route, amountIn, userMinOut, recipient, deadline);

// Or solve and execute atomically, fully on-chain:
uint256 out = router.swapBestExactIn(tokenIn, tokenOut, amountIn, userMinOut, recipient, deadline);
```

The Router has four value doors: `swapExactIn`, `swapExactInWithPermit2`, `swapExactInNative`
and `swapBestExactIn`. Only `swapBestExactIn` runs the Solver in-transaction; the other three take
the route in calldata, which is why a Solver-side optimisation costs nothing on three of the four.
`userMinOut` is mandatory and non-zero on every door.

## Guarantees, and how to check each one

Each row names the code that enforces the property and the evidence that turns red if it stops
holding. Nothing here asks to be taken on trust.

| Guarantee | Enforced by | Check it yourself |
|---|---|---|
| No swap without the caller's own floor | `RouterE(10)` on every value door when `userMinOut == 0` | `forge test --match-path test/A1EveryValueDoorRefusesZeroMinOut.t.sol` |
| Delivered output ≥ max(protocol floor, `userMinOut`), or the swap reverts | the Router's settlement check, priced by the Core evaluator | `halmos --contract CoreFormalGateSpec` |
| The quote and the enforced floor agree | one evaluator for preview and execution | `forge test --match-path test/PreviewExecutionParity.t.sol` |
| No reentry during a swap, pool callbacks and the output transfer included | a transient (`tstore`) lock spanning the swap | `forge test --match-path test/ReentryFromTheOutputTransfer.t.sol` |
| The Router ends a swap holding nothing of what it moved, with the single rounding bound for share tokens stated and pinned | balance-delta settlement | `forge test --match-path test/RouterBalanceAfterSettlement.t.sol` |
| The Router leaves no token allowance standing | a static guard over the source | the `Router grants no allowance` step in [ci.yml](.github/workflows/ci.yml) |
| The V4 fee is measured and fails closed | `effV4Fee` | `halmos --contract EffV4FeeFormalSpec`; Certora rule INV-20 in [certora/specs](certora/specs) |
| Every contract fits EIP-170 with a published margin | size guard in CI and in the suite | `FOUNDRY_PROFILE=release forge build --sizes` · `test/DeployedSizeGate.t.sol` |
| What is deployed cannot change unnoticed | codehash and property pins of the live generation | `forge test --match-path test/fork/DeployedParity.t.sol` (archive RPC) |

The complete list of load-bearing invariants, each with its guard symbol and test name, is in
[`llms.txt`](llms.txt) and [`docs/AUDIT_METHOD.md`](docs/AUDIT_METHOD.md).

## The repository at a glance

Generated from the tree by [`.github/scripts/readme_stats.py`](.github/scripts/readme_stats.py);
CI fails when these figures disagree with the commit they describe, so they cannot go stale
silently. They are declaration counts, not pass counts: a pass belongs to a run, and the CI badge
above is the place for it.

<!-- repo-stats:begin -->
| Apparatus | At this commit | Counted from |
|---|---:|---|
| Contracts in `src/` | 7 | `src/*.sol` |
| Test declarations | 3,676 | `function test*` / `invariant*` / `check*` under `test/` |
| Test files | 526 | `test/**/*.t.sol` |
| Fork suites against live liquidity | 40 | `test/fork/*.t.sol` |
| Stateful invariants | 54 | `function invariant*` |
| Symbolic properties (Halmos) | 21 | `function check*` |
| Curated mutants, each paired with the test that must kill it | 1,982 | entries in `.github/scripts/mutants.py` |
| Certora Prover specifications | 4 | `certora/**/*.spec` |
| Gas snapshots, each a measured figure CI re-measures | 69 | `snapshots/*.json` |
| Contracts whose runtime size is pinned to the byte | 16 | `.sizes-snapshot` |
| CI workflows | 11 | `.github/workflows/*.yml` |
| Researchers credited | 76 | `SECURITY_HALL_OF_FAME.md` |
<!-- repo-stats:end -->

### Protocol constants and contract sizes (read from `src/` and `.sizes-snapshot`; CI fails if stale)

<!-- protocol-constants:begin -->
| Protocol constant | Value | Read from |
|---|---:|---|
| Protocol fee, basis points | 28 | `PROTOCOL_FEE_BPS`, `src/BlazePhoenixCore.sol` |
| Hops per route, at most | 2 | `MAX_HOPS`, `src/BlazePhoenixCore.sol` |
| Venue legs per hop, at most | 5 | `MAX_LEGS_PER_HOP`, `src/BlazePhoenixCore.sol` |
| Venue legs per route, at most | 10 | `MAX_HOPS` x `MAX_LEGS_PER_HOP` |
| Route topologies the Solver compares | 4 | `TOPOLOGIES`, `src/BlazePhoenixSolver.sol` |

| Contract | Runtime bytes | EIP-170 headroom (24,576) |
|---|---:|---:|
| `BlazePhoenixAdapterAlgebraIntegral` | 6,347 | 18,229 |
| `BlazePhoenixAdapterBalancerV2` | 4,836 | 19,740 |
| `BlazePhoenixAdapterBalancerV3` | 5,794 | 18,782 |
| `BlazePhoenixAdapterCurveCryptoNG` | 3,014 | 21,562 |
| `BlazePhoenixAdapterCurveNG` | 3,516 | 21,060 |
| `BlazePhoenixAdapterInfinityBin` | 5,205 | 19,371 |
| `BlazePhoenixAdapterInfinityCL` | 5,514 | 19,062 |
| `BlazePhoenixAdapterLB` | 3,114 | 21,462 |
| `BlazePhoenixCore` | 19,303 | 5,273 |
| `BlazePhoenixGate` | 10,758 | 13,818 |
| `BlazePhoenixGateWrapper` | 4,414 | 20,162 |
| `BlazePhoenixHub` | 21,780 | 2,796 |
| `BlazePhoenixMath` | 9,768 | 14,808 |
| `BlazePhoenixQuoter` | 19,892 | 4,684 |
| `BlazePhoenixRouter` | 22,717 | 1,859 |
| `BlazePhoenixSolver` | 21,349 | 3,227 |
<!-- protocol-constants:end -->

### Gas case studies (measured; linked as they are published)

<!-- gas-case-studies:begin -->

<!-- gas-case-studies:end -->

## Assurance: what the repository measures about its own evidence

A test count answers *does it pass?*, the easiest question in the room. The assurance instruments
in [`.github/scripts/assurance/`](.github/scripts/assurance) answer two harder ones, *does the
evidence still point at the code?* and *how much of the threat space enters the evidence chain at
all?*, and are recomputed from the release artefact on every push to `main`. Among them:

- **Relational pins:** quantities computed in two places, and the named test that ties the copies together.
- **Refusal coverage:** control actions and refusal codes driven by an exact assertion, never a bare revert.
- **Projection distance:** whether each refusal reads the very object it decides on.
- **Calldata-field confirmation:** every integrator-writable field classified as confirmed, steering or declared, with its reason.
- **Threat coverage:** classes of published exploit answered by a named guard, over the classes considered.
- **Executed bytecode:** a sound lower bound on the shipped-shape instructions proven executed, verified against a ground-truth contract.
- **Regime covering arrays:** generated fixtures that hold every pair and every triple of regime-factor values under one assertion.
- **Invariant falsifiability:** source mutants aimed at each stateful invariant, to show the invariants can fail.
- **N-version quote maths:** the same source at three optimiser settings, the binaries compared on fuzzed inputs.

**Current values:** the summary of the latest
[assurance metrics run](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex/actions/workflows/assurance.yml)
on `main`, computed at that commit. Every figure is printed beside its denominator, because each
one improves by shrinking what it is measured against.

What none of them establish: no probability of correctness (testing cannot produce one); mutation
adequacy is adequacy against *this* hand-curated register, a floor and not a ceiling; and threat
coverage is a floor on what has been *considered*. Method, definitions and limits:
[docs/assurance/ASSURANCE.md](docs/assurance/ASSURANCE.md) and
[Publish the Denominator](docs/assurance/PUBLISH-THE-DENOMINATOR.md).

[`SHARED_QUANTITIES.md`](SHARED_QUANTITIES.md) is the register of every quantity with more than
one producer or consumer and the mechanism that keeps the copies from drifting apart. Each row
states the question the quantity answers, its producers and its pin, graded `SINGLE`, `PINNED`,
`WEAK`, `OPEN` or `UNVERIFIED`; CI fails the build when a row claims a pin whose test does not name
what it pins.

## Reproducing every gate

Every gate runs in CI and identically on a laptop. Toolchain: **Solidity 0.8.36**, pinned with
`via_ir` across the Foundry profiles; **Foundry** (forge, cast, anvil); **Halmos**;
**Certora Prover**; **Slither**; **Aderyn**; **Solhint**.

```bash
# Build and full suite
forge build
forge test

# Contract sizes against the EIP-170 limit, release profile
FOUNDRY_PROFILE=release forge build --sizes

# Fork suites against live chain liquidity (needs DRPC_KEY in the environment)
forge test -vvv --match-path 'test/fork/**'

# Symbolic proofs
halmos --contract CoreFormalGateSpec -v      # iron floor · impact · V3 fail-closed
halmos --contract EffV4FeeFormalSpec -v      # INV-20: effV4Fee fails closed

# Static analysis (.github/workflows/security.yml)
slither . --fail-high
aderyn . -o aderyn-report.md
solhint 'src/**/*.sol'

# Registers and generated files must agree with the repository
bash .github/scripts/shared-quantities.sh
python3 .github/scripts/regen.py --check   # rewrite with: python3 .github/scripts/regen.py
```

The static guards are plain `grep` invocations inside [`.github/workflows/ci.yml`](.github/workflows/ci.yml),
each with the incident that motivated it written above it. They are red-first by construction:
each one fails if the shape it watches is reintroduced.

## Security and the researchers who read the source

Report privately to **contact@blazephoenix.xyz**, and do not open a public issue for a suspected
vulnerability. Disclosure policy, severity rubric and bounty terms: [`SECURITY.md`](SECURITY.md).
How a report is handled, step by step: [`docs/BOUNTY_METHOD.md`](docs/BOUNTY_METHOD.md).

The bounty is shared with [BlazePhoenix-Staking](https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Staking).
Every confirmed finding becomes a named property, a regression test that fails against the pre-fix
code, and a mutant the test must kill; nothing is closed by argument alone. With our thanks to the
researchers who read the source, thought adversarially and told us privately what they found:

<!-- researchers:begin -->
Ezeek33 · Mohaseen · BabaYagaLeet · Karan Rathod · duxun · [NetGakarot (Gakarot)](https://github.com/NetGakarot) · amitbhakar · llen · AmanDara1 · [Binod Bk](https://github.com/Binodbk) · momonom207 · Tarun Pardeshi · [eveeyrp](https://x.com/eveeyRP) · [siam siddik](https://github.com/siamdiddik) · Fauzi Susanto · Ibnu76 · Makino Ken · [destinyae](https://x.com/0xDestinyae) · Anonymous · Mohd Huzaifa · superagent · sus1lo · Amir · Charan · acit aja · Ashish · Josh W · M2000 Slash · 0xkonde · Cico Agung · [Fersdoven Josua](https://github.com/saptoji) · [sbekk](https://x.com/boyygantemk) · Marcin Sikora · Akira Nakao · Borutobro · Tuan Berdasi · [OxHulk](https://x.com/OxHulk) · oncodewa · Jo arsy · Mansor · Yudha Eka Saputra · Raditya · [BK001](https://github.com/CHARIRAbdelhamid) · Brian Wahyu · budi · ALZEA · [Pavan Baile](https://www.linkedin.com/in/pavan-baile-0bb596244) · Widya Kuya · Ricki Ariadi · biasaajash · Bandreg · polabears · Danu Fandiyana (anmxx) · PapaCZ · WANZ · TOT · fortworun · KHIKHI · Garin · Luis_MZ · Agis Apriansyah · Joko · abyanraf · Juann · roosterxyz · frankyhd · Yudiasher · Sunfyre Kali · Caraxes / caraxestigo · Marshall Billy · Kahf · Haikal Jim · Aditya Singh (CyberBeast010) · Basa · Sierra Natya · Dimzy
<!-- researchers:end -->

Technical detail stays in the verified source and our private records, never on a credits page.
Full roll and terms: [`SECURITY_HALL_OF_FAME.md`](SECURITY_HALL_OF_FAME.md).

## Repository map

```
src/                    Router, Solver, Hub, Quoter, Gate, with the Core and Math libraries
src/adapters/           the Gate's adapters, one per venue family (sizes in the table above)
test/                   unit, property, parity, stateful invariants, regressions
  fork/                 suites against live chain liquidity, and the pins of what is deployed
  formal/               Halmos specifications and composition proofs
  hunt/                 regressions for findings from adversarial review
  mocks/                venue mocks: V2 pair, V3 and Algebra pool, Solidly pair, Gate adapters, Permit2, ERC-20
certora/                Certora Prover specifications and harnesses
.github/workflows/      ci · assurance · security · formal-explore · closure-claim · docs · graph
.github/scripts/        registers, the mutation guard, generated-file checks, the assurance instruments
docs/                   audit method, bounty method, routing, swap flow, papers, assurance
AGENTS.md               how coding agents work here: the enforced rules, the commands, what not to claim
CONTRIBUTING.md         how work lands: red before green, and the house conventions
SECURITY.md             disclosure policy, bounty terms, severity rubric
SECURITY_HALL_OF_FAME.md  the researchers who reported confirmed findings
SHARED_QUANTITIES.md    the shared-quantity register
TESTING.md              how the suite is organised and how to extend it
REPORTS.md              published analysis and measurements
llms.txt                index for agents and models (llmstxt.org); llms-full.txt is the corpus in one file
CITATION.cff            how to cite this repository
```

## Documentation

| Document | What it answers |
|---|---|
| [Contract reference](https://blazephoenixxyz-crypto.github.io/Blaze-Phoenix-Dex/) | every contract, function and error, generated from natspec whenever the source changes on `main` |
| [docs/SWAP_TRANSACTION_FLOW.md](docs/SWAP_TRANSACTION_FLOW.md) | the swap path, step by step |
| [docs/DEX_ROUTING.md](docs/DEX_ROUTING.md) | how a route is discovered, priced and split |
| [docs/AUDIT_METHOD.md](docs/AUDIT_METHOD.md) | what the audit apparatus guarantees, and what it does not |
| [docs/BOUNTY_METHOD.md](docs/BOUNTY_METHOD.md) | how a security report is reproduced, judged and credited |
| [docs/KNOWN_ISSUES.md](docs/KNOWN_ISSUES.md) | what is by design, a documented limit or out of scope, before you report it |
| [docs/assurance/ASSURANCE.md](docs/assurance/ASSURANCE.md) | the assurance instruments: method, definitions, limits |
| [docs/GAS_CAMPAIGN_G7_G8.md](docs/GAS_CAMPAIGN_G7_G8.md) | the gas campaigns G7 and G8: what is measured per chain, the source line of each number, what is not measured |
| [TESTING.md](TESTING.md) | how the suite is organised and extended |
| [Whitepaper v2.3.1](docs/papers/whitepaper-v2.3.1.md) · [Whitepaper v2.2](docs/papers/whitepaper-v2.2.md) · [Litepaper v2.2](docs/papers/litepaper-v2.2.md) | the design and its mathematics ([PDF editions](docs/papers)) |

## For AI agents and indexers

In this repository: [`llms.txt`](llms.txt) (status, invariants, engineering practice, FAQ with
quotable answers) and [`llms-full.txt`](llms-full.txt) (the public record in one file, generated).
On the site: [llms.txt](https://blazephoenix.xyz/llms.txt) ·
[facts.json](https://blazephoenix.xyz/facts.json) (each fact as claim, proof and URL) ·
[live re-verification](https://blazephoenix.xyz/verified) ·
[MCP endpoint](https://blazephoenix.xyz/mcp) ·
[agents.json](https://blazephoenix.xyz/.well-known/agents.json) ·
[OpenAPI](https://blazephoenix.xyz/api/openapi.json) ·
[daily history dataset](https://blazephoenix.xyz/datasets/history.ndjson) ·
[provenance (OpenTimestamps)](https://blazephoenix.xyz/provenance/provenance.json) ·
[knowledge graph](https://blazephoenix.xyz/knowledge-graph.jsonld).

## Cite, license, authorship

**Cite.** `CITATION.cff` carries the metadata for reference managers and GitHub's *Cite this
repository* button. Plain form:

> Fable & Mitra (2026). *BlazePhoenix-Dex: an on-chain DEX aggregator with measured routing.*
> https://github.com/blazephoenixxyz-crypto/Blaze-Phoenix-Dex

The Technical Whitepaper, Version 2.3.1, is registered as DOI
[10.5281/zenodo.24372939](https://doi.org/10.5281/zenodo.24372939) (the deposited text is CC BY-NC-ND 4.0). It corrects
three statements of Version 2.3, which stays archived at
[10.5281/zenodo.23084091](https://doi.org/10.5281/zenodo.23084091) (CC BY 4.0); Version 2.2
stays archived at [10.5281/zenodo.22526574](https://doi.org/10.5281/zenodo.22526574). The research papers, Version 1.0
(five documents), are registered as DOI [10.5281/zenodo.24372935](https://doi.org/10.5281/zenodo.24372935). The other
documentation in this repository is not under these licences, and [NOTICE](NOTICE) applies.

**License.** [Business Source License 1.1](LICENSE). Copyright © 2026 Mitra. Effective 1 July 2026;
**Change Date 1 June 2030**. Use outside the license grant before the Change Date is infringement.
Use of this repository to train AI models, or to generate derived code by automated means, is not
authorized; see [NOTICE](NOTICE).
Authorship is cryptographically provable via an embedded keccak256 fingerprint without disclosing
the authors' identity.

**Authorship.** Built by **Fable & Mitra**. Mitra ([@Sigmacrit](https://x.com/Sigmacrit)) is the
human architect, anonymous by design: the code is the résumé. Fable is the Claude model that
co-engineered it.

<div align="center"><sub><i>Seal: <b>Fable &amp; Mitra</b> — esse, non videri.</i></sub></div>

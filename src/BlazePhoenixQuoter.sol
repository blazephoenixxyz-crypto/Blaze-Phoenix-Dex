// SPDX-License-Identifier: BUSL-1.1
// =============================================================================
//  BlazePhoenix Protocol — BlazePhoenixQuoter
//  Version    : 2.0.0
//  Copyright  : (c) June 2026 – June 2030 BlazePhoenix Protocol
//  License    : Business Source License 1.1 (BUSL-1.1)
//               Change Date    : 2030-06-01
//               Change License : GPL-2.0-or-later
//
//  SINGLE RESPONSIBILITY
//      Tell a person what they will receive, before they decide. Nothing else.
//
//  THE BOUNDARY THAT DEFINES THIS CONTRACT
//      WHAT THE QUOTER RETURNS IS NOT A SUBMITTABLE ROUTE. It is a PREVIEW:
//      expected value, slippage, path — so whoever is about to swap can look
//      before signing. The route that executes is computed on-chain at
//      execution time.
//
//      That is a design decision, not a limitation. If the output of a view
//      could be submitted as a plan, the preview would become an attack
//      surface: make the Quoter say the right number once, then use it when
//      state has already moved. Keeping the two apart means a compromised
//      Quoter fools the interface — and cannot move a single wei, because the
//      Router re-measures everything any plan asserts to it.
//
//  WHAT THIS CONTRACT GUARANTEES
//      Q1  Never overestimates on purpose. Where an exact measurement exists,
//          it is used; where only an approximation exists, it rounds DOWN.
//      Q2  Keeps nothing. The plan and route previews are `view`. The exact and encode
//          doors are not, by necessity: they dry-run the venues, every dry-run reverts,
//          and they are called by eth_call. No storage, no approval; the one transfer in
//          the file (the input probe's) sits inside a dry-run that reverts.
//      Q3  A route containing a pool flagged for hook misuse, or a denylisted
//          hook, is unquotable — it returns zero rather than a pretty number.
//
//  The Quoter is the read-only mirror of the Router. For a route it returns:
//
//      netOut = grossOut · (1 − fee)^c · (1 − safety(n))
//
//  Where:
//
//    grossOut   — Solver's output (already net of pool fees).
//    fee        — Protocol fee, 28 BPS, deducted c times, each deduction rounded up. c is how
//                 many times the Router charges, by its calendar (`BPC.feeCalendar`):
//                   c = 1  a single hop (charged on its output when that is a registered
//                          bridge, on its input otherwise), or a longer route with a hop whose
//                          input is a registered bridge — ANCHORED: charged once, on the input
//                          of the first such hop (since 2026-08-22);
//                   c = H  two hops or more and no hop's input is a bridge — EXHAUSTION: every
//                          hop pays on its own INPUT, in its own TOKEN, compounded.
//                 The every-hop rule was the whole calendar from 2026-08-21 until the anchor
//                 of 2026-08-22; it is kept for the routes that have nothing to anchor on.
//                 The reason is written in the Router (`_chargeHopFee`): a route is a path with
//                 two ends, and both are coordinates written by the caller, so any fee anchored
//                 to one END is evaded by extending the route past that end with a worthless
//                 token. It was MEASURED in both directions: anchored on the output, 996 tokens
//                 moved with ZERO fee; anchored on the input, the attacker prefixed a token they
//                 had minted themselves and received MORE than an honest user.
//    safety(n)  — Dynamic buffer: 0 BPS at ≤2 legs, +1 BPS per extra leg (inter-leg drift),
//                 +5 BPS (ASSUMED_FEE_SAFETY) per KIND_V2 leg priced on an assumed fee
//                 (`effV2Fee(fee) != fee`); one shared cap of 10 BPS.
//    A route is unquotable (returns zero) if it contains a pool flagged for
//    hook misuse or a denylisted hook.
//
//  WHAT `protocolFee` MEANS NOW, and the change matters to whoever reads the preview: the real
//  fee is charged in the token the calendar charges — one bridge token on an anchored route,
//  every hop's input token when no hop's input is a bridge, tokenOut only on a single hop into
//  a bridge — so in general no number in tokenOut is "the fee". The field reports the EFFECT
//  of the fee on the output — how much less the user receives because of it, expressed in
//  tokenOut. That is the useful quantity for whoever is about to swap, and it is honest as long
//  as you know what it is. The treasuries receive something else (the token or tokens charged,
//  as above), and it is the Router's `Fee` event that says what was charged and in which token.
//
//  AND THE SURPLUS EXEMPTION DIED with the change: it was an output-side promise ("everything
//  above the quote is yours, fee-free") and it has no input-side analogue. Owner's decision,
//  2026-08-21.
//
//  NOTE on parity: this preview starts from the `route.totalOut` attested by the Solver, taken at
//  face value — appropriate here, because `previewPlan` obtains the `route` from a LIVE call to
//  the Solver in the same view context. The Router does NOT extend that trust to its execution
//  path. The difference from real execution is ordinary quote-to-settlement drift (a block or
//  more may pass), exactly as predicted output differs from realised output. It is not a
//  discrepancy to eliminate: the user's protection is userMinOut and the Router's floors, not the
//  preview's fee line.
// =============================================================================
pragma solidity 0.8.36;

import {
    BlazePhoenixCore as BPC,
    Route, Hop, Leg, RoutePlan, QuoteCtx, MAX_HOPS, MAX_LEGS_PER_HOP
} from "./BlazePhoenixCore.sol";
import {MIN_SPLIT_IMPROVEMENT_PPM} from "./BlazePhoenixSolver.sol";

interface ISolverQ {
    function findBestRoutePlan(address tIn, address tOut, uint256 amountIn)
        external view returns (RoutePlan memory);
}

interface IV4Q {
    struct V4PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }
    struct SwapParams { bool zeroForOne; int256 amountSpecified; uint160 sqrtPriceLimitX96; }
    function unlock(bytes calldata data) external returns (bytes memory);
    function swap(V4PoolKey memory key, SwapParams memory params, bytes calldata hookData) external returns (int256);
}

interface IConcPoolQ {
    function swap(address recipient, bool zeroForOne, int256 amountSpecified,
                  uint160 sqrtPriceLimitX96, bytes calldata data)
        external returns (int256 amount0, int256 amount1);
}

/// @dev A Gate wrapper's two quotes (src/BlazePhoenixGate.sol): `quote` is a view, and
///      `quoteCall` serves venues that only price by simulation (read here by eth_call).
interface IGateWrapperQ {
    function quote(bool zeroForOne, uint256 amtIn) external view returns (uint256 out, uint256 depth18);
    function quoteCall(bool zeroForOne, uint256 amtIn) external returns (uint256 out);
    function gate() external view returns (address);
}

/// @dev The Gate's registry fitness of one of its wrappers (src/BlazePhoenixGate.sol).
interface IGateVitalQ {
    function vitalOf(address w) external view returns (uint256 v, uint256 depth18, uint256 psi);
}

interface IHubQ {
    function v4PoolManager() external view returns (address);
    function bridgeCount() external view returns (uint8);
    function bridge(uint8 i) external view returns (address);
    function isBridgeToken(address t) external view returns (bool);
    function hookPaused(address h) external view returns (bool);
    function weth() external view returns (address);
    function routerLive() external view returns (bool);
}

/// @dev The Router's primary door, declared here only so `abi.encodeCall` type-checks the
///      encoding against the real signature - a hand-rolled selector would drift silently.
interface IRouterExec {
    function swapExactIn(
        Route calldata route, uint256 amountIn, uint256 userMinOut,
        address recipient, uint256 deadline
    ) external returns (uint256);
}

contract BlazePhoenixQuoter {

    string  public constant VERSION             = "2.0.0";

    uint16  internal constant BASE_SAFETY_BPS   = 0;
    uint16  internal constant PER_LEG_SAFETY    = 1;
    uint16  internal constant SAFETY_CAP_BPS    = 10;
    /// @notice Extra buffer, per leg, for a leg whose fee was ASSUMED rather
    ///         than asked of the pool.
    /// @dev    `safety(n)` counted LEGS and ignored HOW each one was priced. A
    ///         Solidly leg asks the pool (`getAmountOut`), a V4 leg reads state
    ///         (`extsload`), a V3 leg reads `fee()` — model error ~0. A V2 leg
    ///         cannot: MEASURED 2026-08-25 on Base, the USDC/WETH pairs of all
    ///         four wired V2 venues (UniV2, PancakeV2, SushiV2, BaseSwap)
    ///         answer NONE of `swapFee()` / `fee()` / `feeRate()`. There is
    ///         nobody to ask, so the 30 bps default is unavoidable — and its
    ///         uncertainty is real and belongs in the published number.
    ///
    ///         WHY 5, AND WHAT IT DOES NOT COVER. Only ONE direction hurts:
    ///         assuming 30 where the pool charges LESS (Pancake's 25)
    ///         under-quotes and is harmless; assuming 30 where it charges MORE
    ///         over-quotes, and execution then delivers under `effectiveMinOut`
    ///         and reverts. The wired venues publish 25-30, so 5 bps covers the
    ///         realistic spread with margin while staying the same order as
    ///         PER_LEG_SAFETY. It deliberately does NOT cover the worst case
    ///         the V2 fee ceiling still admits (100 - 30 = 70 bps): a buffer
    ///         sized for the worst case IS a floor, and the floor already
    ///         exists (iron floor + the execution revert). This buffer exists
    ///         so `netOut` stops being silent about an assumed leg, not to
    ///         re-underwrite it.
    uint16  internal constant ASSUMED_FEE_SAFETY = 5;
    uint16  internal constant MAX_BATCH         = 32;
    /// @dev Gas each Gate adapter answer (quote, then quoteCall) may spend in _priceLeg.
    uint256 internal constant GATE_QUOTE_GAS    = BPC.GATE_QUOTE_GAS;
    /// @dev The input probe's transient context (`_inputTaxed`): the pool run backwards and
    ///      the leg's input token. Zero outside the probe, so the callback answers as a quote.
    uint256 private constant TSLOT_PROBE_POOL  = uint256(keccak256("blaze.q.probe.pool"));
    uint256 private constant TSLOT_PROBE_TOKEN = uint256(keccak256("blaze.q.probe.token"));

    ISolverQ public immutable solver;
    IHubQ    public immutable hub;

    error QuoterE(uint16 code);
    /// @dev The payload both quote callbacks revert with. Tagged, so a venue's own
    ///      revert data can never be read as a quote, whatever its length.
    error QuoteDeltas(int256 d0, int256 d1);
    /// @dev The payload `dryQuoteCall` reverts with: a Gate adapter's `quoteCall` answer.
    error GateQuoteCall(uint256 out);
    /// @dev The payload the input probe reverts with: whether the pool received less of the
    ///      leg's input token than this frame paid it (the Router's RouterE(13) measurement).
    error InputProbe(bool taxed);

    constructor(address hub_, address solver_) {
        if (hub_ == address(0) || solver_ == address(0)) revert QuoterE(3);
        hub    = IHubQ(hub_);
        solver = ISolverQ(solver_);
    }

    // =========================================================================
    //  Preview API
    // =========================================================================

    struct Preview {
        Route   route;
        uint256 grossOut;          // U(route)
        uint256 protocolFee;       // o EFEITO da fee sobre a saida, em tokenOut (ver cabecalho)
        uint256 safetyBuffer;      // safety(n) × afterFee
        uint256 netOut;            // grossOut · (1 − fee)^c · (1 − safety), c as in the header
        uint256 ironFloor;         // output floor supplied by the Solver
        uint256 userMinOut;        // user-supplied tighter floor (optional)
        uint256 effectiveMinOut;   // max(userMinOut, ironFloor)
        uint256 estGas;
        uint256 hops;
        uint256 legs;
        uint8   topology;          // 0 = direct, 1 = one bridge (MAX_HOPS caps the depth)
        //                            (= hops - 1; was ALWAYS 0 until 2026-08-22)
        address bridgeUsed;
        bool    canExecute;        // for the venues' and the Router's state in this block; a token
        //                            that pauses or blocks transfers is met only by the Router
    }

    struct BatchEntry {
        address tIn;
        address tOut;
        uint256 amountIn;
        uint256 userMinOut;
    }

    /// @notice Primary preview entry. Asks the Solver for the U-maximiser and
    ///         returns the full 𝒬(route) breakdown plus the fallback route.
    ///         The fallback route comes without a verdict: ask `previewRoute` of it
    ///         before sending it (here and in `previewPlanWithMinOut`).
    function previewPlan(address tIn, address tOut, uint256 amountIn)
        external view returns (Preview memory pv, Route memory fallbackRoute, bool hasFallback)
    {
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, tOut, amountIn);
        pv = _pack(plan.best, 0);
        fallbackRoute = plan.fallbackRoute;
        hasFallback   = plan.hasFallback;
    }

    /// @notice Same as previewPlan but accepts a user-tightened minOut.
    ///         effectiveMinOut = max(userMinOut, ironFloor) — the user can
    ///         only tighten the floor, never weaken it. It floors the NET delivery: the
    ///         encode doors carry it as the call's minOut, so where a single hop into a
    ///         bridge takes the fee off the output, a gross output less than one fee above
    ///         ironFloor is refused (SHARED_QUANTITIES, `effectiveMinOut` at the encode doors).
    function previewPlanWithMinOut(
        address tIn, address tOut, uint256 amountIn, uint256 userMinOut
    ) external view returns (Preview memory pv, Route memory fallbackRoute, bool hasFallback) {
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, tOut, amountIn);
        pv = _pack(plan.best, userMinOut);
        fallbackRoute = plan.fallbackRoute;
        hasFallback   = plan.hasFallback;
    }

    /// @notice One call, two answers: the full preview AND the exact calldata that executes it.
    /// @dev The integrator's round-trip used to be: ask for a preview, rebuild the nested
    ///      `Route` client-side, encode `swapExactIn` by hand, and choose a `minOut`. Every step
    ///      is a place to drift from what was quoted. This returns the bytes ready to submit, with
    ///      `effectiveMinOut` - the protocol's own floor, tightened by the caller's - already
    ///      inside them, so the transaction carries the floor the preview promised.
    ///      When the preview says the route cannot execute, the bytes are EMPTY on purpose: a
    ///      caller cannot submit a transaction this function already knows will not settle.
    ///      Not `view` since 2026-10-27 (3336): the floor inside the bytes is asked of the
    ///      venues as the Router funds the route, by the dry-run `previewPlanExact` runs, so
    ///      call it by eth_call, like `previewPlanExact`. Every dry-run reverts: no state is
    ///      kept. No Solver re-run beyond the preview's own.
    function previewAndEncode(
        address tIn, address tOut, uint256 amountIn, address recipient, uint256 deadline
    ) external returns (Preview memory pv, bytes memory call) {
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, tOut, amountIn);
        pv = _pack(plan.best, 0);
        call = _encode(pv, amountIn, recipient, deadline);
    }

    /// @notice The same, with a caller-tightened floor folded into the encoded bytes. Not `view`,
    ///         for the same reason; call it by eth_call.
    function previewAndEncodeWithMinOut(
        address tIn, address tOut, uint256 amountIn, uint256 userMinOut,
        address recipient, uint256 deadline
    ) external returns (Preview memory pv, bytes memory call) {
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, tOut, amountIn);
        pv = _pack(plan.best, userMinOut);
        call = _encode(pv, amountIn, recipient, deadline);
    }

    /// @dev The encode doors' bytes, and two refusals of the Router the plan preview does not
    ///      ask. `Router._swap` refuses a deadline behind the block with RouterE(4) before it
    ///      moves a token. The doors copied the deadline into the bytes and never asked it, so a
    ///      call that could not settle came back executable, bytes and all (opencode OC-03).
    ///      Asked here, as `_swap` asks it; the Preview says so too.
    ///      The Router refuses a delivery under the floor the bytes carry with RouterE(5), and
    ///      it funds the route as `_fundedOut` does: the fee off the input wherever no single hop
    ///      into a bridge takes it off the output. The preview's `netOut` takes it off the
    ///      output, and a venue's output is a step function of its input: on a deep pool the
    ///      delivery fell a step under an estimate that cleared the caller's floor, and the
    ///      bytes were refused (3336, Ash). So the floor is asked of the venues as the Router
    ///      funds them, the question the exact door asks; the preview's figures are unchanged.
    ///      Asked by `_settles` on every fee calendar, the fee off the output included, with
    ///      two of the Router's other measured refusals of the same delivery: each leg's floor and
    ///      the hop budget (G7 base midtail-3:4, 2026-11-14).
    function _encode(Preview memory pv, uint256 amountIn, address recipient, uint256 deadline)
        private returns (bytes memory call)
    {
        if (block.timestamp > deadline) pv.canExecute = false;
        if (pv.canExecute && !_settles(pv.route, amountIn, pv.effectiveMinOut)) pv.canExecute = false;
        // A TAXED INPUT INTO A CONCENTRATED LEG (bounty uid 3984, 2026-11-11): the question
        // `_exact` asks after its scalar, asked here after the floor, on the route the bytes
        // carry. The Router refuses the leg (RouterE(13)) whatever the floor; a dry-run that
        // can pay measures it, and this door dry-runs. Not asked of the view doors.
        if (pv.canExecute && _inputTaxedIn(pv.route)) pv.canExecute = false;
        if (pv.canExecute) {
            call = abi.encodeCall(IRouterExec.swapExactIn,
                (pv.route, amountIn, pv.effectiveMinOut, recipient, deadline));
        }
    }

    /// @notice Preview an already-built Route (e.g. one returned previously
    ///         and persisted off-chain) without re-running the Solver.
    function previewRoute(Route memory route, uint256 userMinOut)
        external view returns (Preview memory)
    {
        return _pack(route, userMinOut);
    }

    /// @notice Batch quote — up to MAX_BATCH tuples per call.
    function batchQuote(BatchEntry[] calldata entries)
        external view returns (Preview[] memory previews)
    {
        uint256 n = entries.length;
        if (n > MAX_BATCH) revert QuoterE(4);
        previews = new Preview[](n);
        for (uint256 i; i < n; ) {
            BatchEntry calldata e = entries[i];
            // One item's solve is given its share of the gas that is left, not all of it: a solve
            // that runs out hands back 1/64 (EIP-150) and the items after it would read zero for
            // a book that is not theirs. The share is what is left over the items still to run,
            // so it never shrinks down the batch and the last item is given everything.
            try solver.findBestRoutePlan{gas: gasleft() / (n - i)}(e.tIn, e.tOut, e.amountIn) returns (RoutePlan memory p) {
                previews[i] = _pack(p.best, e.userMinOut);
            } catch { /* leave zero-initialised */ }
            unchecked { ++i; }
        }
    }

    // =========================================================================
    //  Preview packer
    // =========================================================================

    function _pack(Route memory route, uint256 userMinOut)
        private view returns (Preview memory pv)
    {
        pv.route       = route;
        pv.grossOut    = route.totalOut;
        // THE FEE IS A SINGLE ONE, SINCE 2026-08-22. This loop used to compound
        // `(1-fee)^H` because the Router charged on EVERY hop: a 2-hop route lost
        // ~56 bps and a 3-hop one would lose ~84, when the constant says 28. With
        // three-hop topologies H was only going to grow.
        //
        // The Router now charges ONCE, on the first bridge currency it holds
        // (hop 1's input, or the output when a direct swap already ends in a
        // bridge). The effect on the output stops compounding: it is a single
        // discount.
        //
        // THIS IS THE SIBLING CHANNEL of `_chargeHopFee`. If one changes without
        // the other, the quote starts lying about what execution does again — the
        // defect signature of this codebase, recorded with N=3 in the corpus.
        uint256 afterFee = route.totalOut;
        // HOW MANY TIMES THE ROUTER WILL CHARGE (review 2026-09-04, FEE_01).
        // Everything above is true of the ANCHORED regime ONLY. `Router:1032-1036`
        // looks for the first hop whose input is a registered bridge; when there is
        // none, `feeHop` stays at `type(uint256).max` and the predicate at
        // `Router:1111` is TRUE FOR EVERY HOP. That is deliberate -- `Router:1021-1027`
        // calls it immunity by exhaustion, the only rule with no index at which to
        // insert a dust prefix -- and the sibling channel was never told. A preview
        // that always deducted once answered 28 bps while execution took ~56, which is
        // exactly the failure the comment above predicts for this pair of channels.
        //
        // THE SIGNAL IS ASKED OF THE PRODUCER, never re-derived: `BPC.feeCalendar`, the
        // function the Router runs (through `feeCalendarOf`, 2026-10-27). Iterating
        // `hub.bridge(i)` here instead would read the ARRAY while the Router reads the
        // MAPPING -- the desync reported by bai bo in the 4th wave and closed by making
        // `addBridge` idempotent. One question, one producer.
        // A single hop is charged ONCE under either regime: when its output is a bridge the
        // fee comes off the output (`Router:1408`), and the `!feeOnOut` guard at `Router:1111`
        // stops the input arm from doubling it. So the registry is only consulted when the
        // answer can actually differ - at two hops or more. That is not an optimisation
        // dressed up as a rule: asking a question whose answer cannot change the result is
        // how a `view` creeps into a path that had no business leaving its own frame, and
        // `test/QuoterAssumedFeeMargin.t.sol` depends on exactly that (it drives single-hop
        // routes against a Quoter built with a hub address that has no code).
        uint256 charges = 1;
        // `feeHop` is the hop the Router anchors the fee on (`Router:_execute`, same scan,
        // same producer): the first hop whose INPUT is a registered bridge. It is read once
        // here and answers two questions - how many times the fee is charged, and which
        // bridge `pv.bridgeUsed` names - so the two can never disagree (BRIDGE-02).
        uint256 feeHop = type(uint256).max;
        if (route.hops.length > 1) {
            (feeHop, ) = this.feeCalendarOf(route.hops, route.hops[route.hops.length - 1].tokenOut);
            if (feeHop == type(uint256).max) charges = route.hops.length;
        }
        for (uint256 c; c < charges; ) {
            // Round the fee UP here too, matching both Router sites. Rounding the
            // deduction up makes the preview understate netOut by at most 1 wei,
            // which is the safe direction: a preview must never promise more than
            // execution delivers.
            afterFee -= BPC.mulDivUp(afterFee, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
            unchecked { ++c; }
        }
        // The EFFECT of the fee on the output, in tokenOut. It is not what the
        // treasuries receive — they receive the token(s) the Router's calendar
        // charges: one bridge token when anchored, every hop's input token when no
        // hop's input is a bridge, tokenOut on a single hop into a bridge. See the
        // file header.
        pv.protocolFee = route.totalOut > afterFee ? route.totalOut - afterFee : 0;

        uint256 legs;
        // Legs priced on an ASSUMED fee. THE SIGNAL IS ASKED OF THE PRODUCER,
        // never re-derived: `effV2Fee(fee) != fee` means "the single producer
        // substituted", which is exactly the definition of an assumption — a
        // declared 0 (no fee known) and a declared 9_900 (above the ceiling)
        // are the same epistemic state and must be charged the same. Writing
        // `fee == 0 || fee > CEILING` here instead would be a second copy of
        // the producer's rule, which is the defect this codebase is named for
        // and which cost two fixes today alone (CoreV2QuoteParity, _gateCtx).
        // ONLY KIND_V2: Solidly is A_RESERVES too but asks the pool via
        // `getAmountOut`, so its zero fee is not a sentinel and charging it
        // would penalise the most exact family we have.
        uint256 assumedFeeLegs;
        for (uint256 h; h < route.hops.length; ) {
            Leg[] memory ls = route.hops[h].legs;
            legs += ls.length;
            for (uint256 i; i < ls.length; ) {
                if (ls[i].kind == BPC.KIND_V2 && BPC.effV2Fee(ls[i].fee) != ls[i].fee) {
                    unchecked { ++assumedFeeLegs; }
                }
                unchecked { ++i; }
            }
            unchecked { ++h; }
        }
        pv.hops = route.hops.length;
        pv.legs = legs;

        // safety(n): 0 at legs ≤ 2; +1 BPS per leg above 2; +ASSUMED_FEE_SAFETY
        // per leg priced on an assumed fee; cap 10. The composition-risk term
        // (leg count) and the model-error term (assumed fees) are independent
        // sources of the same uncertainty and add, under one shared cap — a
        // buffer without a ceiling stops being a buffer and becomes a floor.
        uint16 sBps;
        unchecked {
            uint256 calc = legs > 2 ? BASE_SAFETY_BPS + (legs - 2) * PER_LEG_SAFETY : 0;
            calc += assumedFeeLegs * ASSUMED_FEE_SAFETY;
            if (calc > SAFETY_CAP_BPS) calc = SAFETY_CAP_BPS;
            sBps = uint16(calc);
        }
        // R-C: the buffer is SUBTRACTED from the published netOut, so rounding it
        // up understates netOut — a preview must never promise more than
        // execution delivers.
        pv.safetyBuffer = BPC.mulDivUp(afterFee, sBps, BPC.BPS);
        pv.netOut       = afterFee > pv.safetyBuffer ? afterFee - pv.safetyBuffer : 0;

        // Output floor
        pv.ironFloor       = route.singleOutFloor;
        pv.userMinOut      = userMinOut;
        pv.effectiveMinOut = userMinOut > pv.ironFloor ? userMinOut : pv.ironFloor;

        pv.estGas     = route.estGas;
        // THE ROUTER'S HOOK QUESTION, ASKED HERE TOO. `_execV4Amt` refuses a leg whose
        // hook runs in the swap while the Hub has it paused - revoked, or its code
        // moved since the pin - with RouterE(9). A preview that said `canExecute` for
        // such a route endorsed a swap the Router refuses (ninth wave, V4 campaign).
        // The Router's OTHER hook refusal is asked here too: a hook that alters deltas is
        // refused by `_execV4Amt` unconditionally (RouterE(9)), and until 2026-10-07 the
        // preview priced such a leg from the plan's own claim and called the route
        // executable (Yudha Eka Saputra, bug bounty). Twin guards, one rigour.
        pv.canExecute = pv.netOut > 0 && pv.netOut >= pv.effectiveMinOut && !_hookRefusedIn(route);
        (pv.topology, pv.bridgeUsed) = _classify(route, feeHop);
    }

    /// @dev The Router's first entry refusal, `whenLive` (RouterE(2) while paused), asked of
    ///      the Hub, which seats the Router and asks it (`Hub.routerLive`). Read tolerantly:
    ///      live only on success with a 32-byte answer of exactly 1. A Hub with no code (the call
    ///      succeeds with no data), one that reverts, or no Router seated reads as not live, and
    ///      the preview still returns its numbers.
    function _routerLive() private view returns (bool live) {
        address h = address(hub);
        bytes4 sel = IHubQ.routerLive.selector;
        assembly ("memory-safe") {
            let m := mload(0x40)
            mstore(m, sel)
            if staticcall(gas(), h, m, 4, m, 32) {
                live := and(iszero(lt(returndatasize(), 32)), eq(mload(m), 1))
            }
        }
    }

    /// @dev True when the Router refuses `route` before it moves a token. Its SHAPE first,
    ///      the RouterE(3) checks of `Router._swap` and `Router._execute` in their order: at
    ///      least one hop (until 2026-10-27 the loop below never ran on zero hops and an empty
    ///      route with a positive claim previewed executable; opencode OC-06) and at most
    ///      MAX_HOPS hops; each hop has 1..MAX_LEGS_PER_HOP legs and two different tokens, and starts where
    ///      the previous one ended and never at the route's input again; no hookless leg
    ///      after a hooked one;
    ///      every leg trades its hop's pair as `Router._legTokens` reads it - the pool's own
    ///      token0/token1 by direction, or a single-tick leg's counter token (auxId). Until
    ///      2026-10-23 only the V4 refusals below were asked, so a hand-built route with a
    ///      V3 leg in the other direction or on another pair previewed a positive exact scalar
    ///      for a swap the Router reverts (revisao-total; the V3 twin of BPX-2026-009).
    ///      Then the leg's V4 refusals: a hook the Router refuses: one that
    ///      alters deltas, or one that runs in the swap while the Hub reports it
    ///      paused - exactly the two conditions `Router._execV4Amt` reverts on.
    ///      Also true when the leg's key does not hold together - its direction is
    ///      not the direction of its tokens, or its poolId does not derive from
    ///      (currencies, fee, tickSpacing, hooks) - which `_execV4Amt` refuses with
    ///      RouterE(11). `_simV4` already asked this, but the plan preview prices
    ///      from the plan and never reaches it (bounty #52, ridhahmuh). The native
    ///      side is derived as `_simV4` and the Router derive it: by the canonical
    ///      WETH (BPC.nativeMapVerified), and a native leg naming no WETH side is
    ///      refused, as the Router refuses it with RouterE(8) (seal 2026-10-21).
    function _hookRefusedIn(Route memory route) private view returns (bool) {
        if (!_routerLive()) return true;                          // Router: whenLive, RouterE(2)
        uint256 n = route.hops.length;
        if (n == 0 || n > MAX_HOPS) return true;                  // Router: no hops, MAX_HOPS
        bool sawHooked;
        for (uint256 h; h < n; ) {
            Hop memory hop = route.hops[h];
            Leg[] memory legs = hop.legs;
            if (legs.length == 0 || legs.length > MAX_LEGS_PER_HOP || hop.tokenIn == hop.tokenOut) return true;
            if (h != 0 && (hop.tokenIn != route.hops[h - 1].tokenOut || hop.tokenIn == route.hops[0].tokenIn))
                return true;
            for (uint256 l; l < legs.length; ) {
                Leg memory leg = legs[l];
                address k = leg.hooks;
                if (k == address(0)) { if (sawHooked) return true; } else sawHooked = true;
                if (BPC.kindHasAny(leg.kind, BPC.A_CONC_SING)) {
                    address tOther = address(uint160(uint256(leg.auxId)));
                    if (tOther != hop.tokenOut) return true;
                    if (k != address(0)
                        && (BPC.hookAltersDeltas(k) || (BPC.hookRunsInSwap(k) && hub.hookPaused(k)))) return true;
                    address tIn = hop.tokenIn;
                    if (leg.kind == BPC.KIND_V4_NATIVE) {
                        (tIn, tOther) = BPC.nativeMapVerified(tIn, tOther, hub.weth());
                        if (tIn == address(0) && tOther == address(0)) return true;
                    }
                    (address c0, address c1) = BPC.sortTokens(tIn, tOther);
                    if (leg.zeroForOne != (tIn == c0)
                        || leg.pool != address(uint160(uint256(BPC.computeV4PoolId(c0, c1, leg.fee, leg.tickSpacing, k)))))
                        return true;
                } else {
                    address t0 = BPC.token0Of(leg.pool);
                    address t1 = BPC.token1Of(leg.pool);
                    (address a, address b) = leg.zeroForOne ? (t0, t1) : (t1, t0);
                    // `_execute` reads a zero legIn as the hop's input: mirrored, not tightened.
                    if ((a != address(0) && a != hop.tokenIn) || b != hop.tokenOut) return true;
                    // The Router's leg dispatch (`_execScaled`), mirrored: a Gate wrapper whose
                    // family is not live reverts RouterE(19), a kind it has no engine for reverts
                    // RouterE(8). A leg with no input returns before the dispatch: not refused.
                    // The input asked of is the leg's own figure: the Router dispatches the leg
                    // as scaled to the hop's measured delivery, which the dry-run doors ask of
                    // (`_exact` rewrites each leg to its scaled size before asking here) and a
                    // view frame cannot measure. So the view door can refuse a committed leg the
                    // Router scales to nothing and skips; it never passes one the Router refuses.
                    if (leg.amountIn != 0 && !(leg.kind == BPC.KIND_EXTERNAL
                            ? BPC.gateWrapperLive(address(hub), leg.pool, hop.tokenIn, hop.tokenOut, leg.fee)
                            : BPC.kindHasAny(leg.kind, BPC.A_RESERVES | BPC.A_CONC_POOL))) return true;
                }
                unchecked { ++l; }
            }
            unchecked { ++h; }
        }
        return false;
    }

    /// @dev A REAL CLASSIFIER since 2026-08-22. It used to be dead: it always
    ///      returned `(0, address(0))` and justified itself with "the Solver
    ///      collapses bridge routes into a single hop". **That is false** —
    ///      the bridge planner has always returned two hops over one bridge (and, from
    ///      2026-08-22 to 2026-11-06, three over two). Consequence: `pv.topology` was ALWAYS 0
    ///      and `pv.bridgeUsed` ALWAYS zero, so any reader (the UI, a metrics
    ///      sweep) using them was reading a constant, not a measurement.
    ///
    ///      Topology derives from the NUMBER OF HOPS, which is the definition:
    ///      one hop is direct, two go through a bridge (MAX_HOPS is two). The
    ///      bridge named is the INPUT token of the hop the Router anchors the
    ///      fee on - the first hop whose input is a registered bridge - so the
    ///      field answers "where is the fee charged?" with the executor's own
    ///      answer. A multi-hop route with no bridged input is charged on every
    ///      hop and names no bridge.
    function _classify(Route memory route, uint256 feeHop)
        private pure returns (uint8 topology, address bridgeUsed)
    {
        uint256 n = route.hops.length;
        if (n == 0 || route.hops[0].legs.length == 0) return (0, address(0));
        if (n == 1) return (0, address(0));                 // direct
        // 1 = via one bridge (2 hops); a longer route is past MAX_HOPS and never executable
        return (uint8(n - 1), feeHop == type(uint256).max ? address(0) : route.hops[feeHop].tokenIn);
    }

    // =========================================================================
    //  Bridge inspection (for UI / classifier)
    // =========================================================================

    // =========================================================================
    //  EXACT PASS — "the quote IS the execution" (revert-extraction dry-run)
    //
    //  The ask-the-pool doctrine (quote fn == exec fn => cannot diverge),
    //  generalised to every concentrated venue: the only number
    //  that cannot diverge from the swap is the swap itself. We call the
    //  pool's REAL swap; our fallback intercepts the universal V3-shaped
    //  callback and reverts with the two deltas; the revert unwinds ALL
    //  state (stateless by construction) and we decode the exact output
    //  from the revert data. No tick math, no replication — both directions
    //  run the pool's own bytecode, so the replication-bug class is
    //  structurally impossible. Mirrors the official QuoterV2 / V4Quoter
    //  mechanism and the Router's universal execution fallback.
    // =========================================================================

    /// @dev Universal QUOTE callback: any V3-shaped pool callback
    ///      ((int256,int256,bytes), any selector) lands here and is answered
    ///      with a revert carrying the deltas. The Quoter never pays, never
    ///      holds funds, and no state can persist through this path.
    fallback() external {
        if (msg.data.length < 4 + 64) revert QuoterE(6);
        int256 a0; int256 a1;
        assembly { a0 := calldataload(4) a1 := calldataload(36) }
        // THE INPUT PROBE (bounty uid 3984, 2026-11-11). Armed by `_inputTaxed`, this callback
        // is the Router's seam, not a quote: the pool, run backwards, has just paid this frame
        // the leg's input token; the frame pays the pool what it holds of it and measures the
        // pool's delta, as `Router._v3Callback` pays a pool what it demands and refuses the
        // leg, RouterE(13), when the pool received less. The revert unwinds the payment.
        uint256 probe; address t;
        uint256 sP = TSLOT_PROBE_POOL; uint256 sT = TSLOT_PROBE_TOKEN;
        assembly { probe := tload(sP) t := tload(sT) }
        if (probe != 0 && msg.sender == address(uint160(probe))) {
            uint256 held = BPC.balanceOf(t, address(this));
            uint256 before = BPC.balanceOf(t, msg.sender);
            if (held != 0) BPC.safeTransfer(t, msg.sender, held);
            revert InputProbe(held != 0 && BPC.balanceOf(t, msg.sender) - before < held);
        }
        revert QuoteDeltas(a0, a1);
    }

    /// @dev Whether the venue SPOKE, and the deltas it spoke: `own` when `reason` is the
    ///      payload a quote callback reverted with, its deltas with it; (false, 0, 0) for any
    ///      other revert data. The one producer of the difference between a venue that was read
    ///      and pays nothing (own, with no output: the answer is 0) and a venue that could not
    ///      be asked (not own: `_priceLeg` keeps the plan's point). The tag tells our payload
    ///      apart from a pool's own revert data; it does not authenticate the pool, which can
    ///      call the callback with any deltas (the QuoterV2 trust model).
    function _ownDeltas(bytes memory reason) private pure returns (bool own, int256 d0, int256 d1) {
        if (reason.length != 68) return (false, 0, 0);
        if (bytes4(reason) != QuoteDeltas.selector) return (false, 0, 0);
        own = true;
        assembly { d0 := mload(add(reason, 36)) d1 := mload(add(reason, 68)) }
    }

    /// @notice A Gate wrapper's `quoteCall`, asked in a frame that always reverts; the Quoter's
    ///         own frame, refused to any other caller. Some venues price only by running the
    ///         swap: the Balancer V3 Vault's `quote` runs it and returns without unwinding it,
    ///         so within one eth_call the second pricing of a leg (`_fundedOut`, after `_exact`)
    ///         met the venue the first had moved and the exact scalar fell under delivery
    ///         (3330, 2026-10-27). The revert unwinds whatever the venue's simulation wrote, as
    ///         it unwinds the swaps `_simConc` and `_simV4` run; the answer travels in the revert
    ///         data. Under GATE_QUOTE_GAS; a failure is 0.
    function dryQuoteCall(address wrapper, bool zeroForOne, uint256 amtIn) external {
        if (msg.sender != address(this)) revert QuoterE(6);
        uint256 out;
        try IGateWrapperQ(wrapper).quoteCall{gas: GATE_QUOTE_GAS}(zeroForOne, amtIn) returns (uint256 o) {
            out = o;
        } catch {}
        revert GateQuoteCall(out);
    }

    /// @dev `dryQuoteCall`'s answer: 0 unless the frame reverted with its own payload (an
    ///      out-of-gas or an undecodable answer reverts it without one).
    function _dryQuoteCall(address wrapper, bool zeroForOne, uint256 amtIn) private returns (uint256 out) {
        try this.dryQuoteCall(wrapper, zeroForOne, amtIn) {} catch (bytes memory r) {
            if (r.length == 36 && bytes4(r) == GateQuoteCall.selector) {
                assembly { out := mload(add(r, 36)) }
            }
        }
    }

    /// @notice Exact-in dry-run on a concentrated pool (V3/Algebra family).
    ///         Returns the pool-computed output and whether the pool spoke (`_ownDeltas`):
    ///         (0, true) is a pool that ran the swap and pays nothing, (0, false) one that
    ///         refused the dry-run.
    function _simConc(address pool, bool zfo, uint256 amtIn)
        internal returns (uint256 out, bool spoke)
    {
        if (amtIn == 0 || amtIn > uint256(type(int256).max)) return (0, false);
        uint160 limit = zfo ? BPC.MIN_SQRT_PRICE_PLUS_ONE
                            : BPC.MAX_SQRT_PRICE_MINUS_ONE;
        try IConcPoolQ(pool).swap(address(this), zfo, int256(amtIn), limit, "")
            returns (int256, int256)
        {
            return (0, false); // cannot happen: we never pay; treat as no-quote
        } catch (bytes memory reason) {
            int256 a0; int256 a1;
            (spoke, a0, a1) = _ownDeltas(reason);
            int256 recv = zfo ? a1 : a0;
            if (recv < 0) out = uint256(-recv);
        }
    }

    /// @dev Whether the pool receives less of `tIn` than a payer sends it, measured where the
    ///      Router measures it (`_v3Callback`). A view frame holds no token and cannot pay one;
    ///      the dry-run doors can: the pool is run backwards on the leg's output, it pays this
    ///      frame `tIn` before it calls back (the order of UniswapV3Pool.swap and
    ///      AlgebraPool.swap), and the callback pays it back and measures. A pool that pays
    ///      nothing backwards leaves no measurement, and no measurement is not a tax.
    function _inputTaxed(address pool, bool zfo, address tIn, uint256 sizeOut)
        private returns (bool taxed)
    {
        if (sizeOut == 0 || sizeOut > uint256(type(int256).max)) return false;
        uint160 limit = zfo ? BPC.MAX_SQRT_PRICE_MINUS_ONE : BPC.MIN_SQRT_PRICE_PLUS_ONE;
        uint256 sP = TSLOT_PROBE_POOL; uint256 sT = TSLOT_PROBE_TOKEN;
        assembly { tstore(sP, pool) tstore(sT, tIn) }
        try IConcPoolQ(pool).swap(address(this), !zfo, int256(sizeOut), limit, "")
            returns (int256, int256)
        {} catch (bytes memory r) {
            if (r.length == 36 && bytes4(r) == InputProbe.selector) {
                uint256 w;
                assembly { w := mload(add(r, 36)) }
                taxed = w != 0;
            }
        }
        assembly { tstore(sP, 0) tstore(sT, 0) }
    }

    /// @dev True when a concentrated leg the Router will fund is paid in a token its pool
    ///      receives short of (`_inputTaxed`). Asked of the route its caller carries: the one
    ///      `_exact` scaled, or the plan's own route that the encode doors put in the bytes.
    function _inputTaxedIn(Route memory route) private returns (bool) {
        for (uint256 h; h < route.hops.length; ++h) {
            Hop memory hop = route.hops[h];
            for (uint256 l; l < hop.legs.length; ++l) {
                Leg memory leg = hop.legs[l];
                if (leg.amountIn != 0 && BPC.kindHas(leg.kind, BPC.A_CONC_POOL)
                        && _inputTaxed(leg.pool, leg.zeroForOne, hop.tokenIn, leg.expectedOut))
                    return true;
            }
        }
        return false;
    }

    /// @dev V4 QUOTE callback: the PoolManager calls this BY NAME during
    ///      unlock(). We run the REAL swap and revert with the deltas — the
    ///      official V4Quoter uses this exact mechanism. The revert unwinds
    ///      all PoolManager state; nothing persists, nothing is owed (the
    ///      lock dissolves with the revert).
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        address mgr = hub.v4PoolManager();
        if (msg.sender != mgr) revert QuoterE(6);
        // `lim` is zero for every leg but a price-limited one (`BPC.v4Limit`): its tick with bit
        // 255 set, as `Router._execV4Amt` encodes it, with the hop's window bar and the leg's floor.
        (IV4Q.V4PoolKey memory key, bool zfo, uint256 amt, uint256 lim, uint256 bar, uint256 floor)
            = abi.decode(data, (IV4Q.V4PoolKey, bool, uint256, uint256, uint256, uint256));
        // Neither leg goes past its reach (I-V4-REACH), as `BPC.v4Fill` runs them.
        (int256 ow, int256 rc) = lim == 0
            ? _v4Swap(mgr, key, zfo, amt, _v4FarSqrt(mgr, key, zfo))
            : _v4Rounds(mgr, key, zfo, amt, [lim, bar, floor]);
        if (zfo) revert QuoteDeltas(ow, rc);
        revert QuoteDeltas(rc, ow);
    }

    /// @dev The limit of an exact leg's one swap, as `BPC.v4Fill` takes it (I-V4-REACH): the stop
    ///      of one `BPC.v4Window` V4_WALK_DEEP_STEPS bitmap words wide, from the tick the pool is
    ///      at when the dry run runs.
    function _v4FarSqrt(address mgr, IV4Q.V4PoolKey memory key, bool zfo) private view returns (uint160 far) {
        (far, , ) = BPC.v4Window(
            mgr, BPC.computeV4PoolId(key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks),
            key.fee, key.tickSpacing * 256, zfo, zfo ? BPC.V4_MIN_TICK : BPC.V4_MAX_TICK);
    }

    /// @dev One exact-input V4 swap of `amt` up to the sqrt price `limit`, inside the unlock:
    ///      the pool's deltas, the side the swap owes (negative) and the side it receives.
    function _v4Swap(address mgr, IV4Q.V4PoolKey memory key, bool zfo, uint256 amt, uint160 limit)
        private returns (int256 ow, int256 rc)
    {
        IV4Q.SwapParams memory p = IV4Q.SwapParams({
            zeroForOne:        zfo,
            amountSpecified:   -int256(amt),   // negative = exact input (V4)
            sqrtPriceLimitX96: limit
        });
        int256 bd = IV4Q(mgr).swap(key, p, "");
        int256 d0 = int256(int128(bd >> 128));
        int256 d1 = int256(int128(bd));
        (ow, rc) = zfo ? (d0, d1) : (d1, d0);
    }

    /// @dev Where a price-limited leg stops, as the Router stops it: the quote-side text of
    ///      `BPC.v4Fill`, window by window on the same reads (`BPC.v4Window`,
    ///      `BPC.v4ValueAt`). A window that pays out nothing ends the leg; up to `floor` one that
    ///      pays goes on; past it a window must pay at least `bar` above what its input is worth
    ///      at the limit price. Returns the summed
    ///      deltas: what the leg owes (negative) and what it receives. `g` carries the leg's
    ///      terms: [0] its limit tick, [1] the window bar, [2] the floor.
    function _v4Rounds(address mgr, IV4Q.V4PoolKey memory key, bool zfo, uint256 amt, uint256[3] memory g)
        private returns (int256 owe, int256 recv)
    {
        bytes32 pid = BPC.computeV4PoolId(key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks);
        for (uint256 n; n < BPC.V4_WALK_DEEP_STEPS; ++n) {
            (uint160 stop, uint160 limSqrt, uint24 fee) =
                BPC.v4Window(mgr, pid, key.fee, key.tickSpacing, zfo, int24(uint24(g[0])));
            if (stop == 0) break;
            (int256 t, int256 o) = _v4Swap(mgr, key, zfo, amt - uint256(-owe), stop);
            owe += t;
            recv += o;
            if (uint256(-owe) >= amt || stop == limSqrt) break;
            if (o <= 0 || (uint256(-owe) >= g[2] && uint256(o) < BPC.v4ValueAt(uint256(-t), fee, limSqrt, zfo) + g[1])) break;
        }
    }

    /// @notice Exact-in dry-run on a V4 pool via unlock+revert. Mirrors the
    ///         Router execution exactly: same key construction (sortTokens of
    ///         hop tokenIn and auxId counterpart), same fail-closed policy
    ///         for delta-altering hooks and for paused hooks that run in the
    ///         swap. Returns 0 when the dry-run cannot
    ///         speak (caller falls back to the plan-time approximation).
    ///         `w` carries a price-limited fill's terms in and its input out: [0] the limit
    ///         (zero: one swap to the extreme price, `w` unread past it), [1] the window bar,
    ///         [2] the floor, [3] written with what the fill took.
    function _simV4(Leg memory leg, address tokenIn, uint256 amtIn, uint256[4] memory w)
        internal returns (uint256 out, bool spoke)
    {
        if (amtIn == 0 || amtIn > uint256(uint128(type(int128).max))) return (0, false);
        address mgr = hub.v4PoolManager();
        if (mgr == address(0)) return (0, false);
        if (leg.hooks != address(0) && BPC.hookAltersDeltas(leg.hooks)) return (0, false);
        // The sieve's second arm, as Router._execV4Amt asks it (RouterE(9)): a hook that
        // runs in the swap and that the Hub holds paused is refused, not dry-run (H13).
        if (BPC.hookRunsInSwap(leg.hooks) && hub.hookPaused(leg.hooks)) return (0, false);
        address tokenOther = address(uint160(uint256(leg.auxId)));
        if (tokenOther == address(0)) return (0, false);
        // Native pool: address(0) takes the side that IS the canonical WETH, asked of the
        // Router through the Hub - the Router's own producer (BPC.nativeMapVerified) on the
        // Router's own WETH, so the key priced here is the key `_execV4Amt` settles. Derived
        // from zeroForOne alone (v4LegCurrencies) a leg naming no WETH side was priced on
        // the pool its orientation pointed at while the Router refused it with RouterE(8)
        // (#52, seal 2026-10-21); such a leg is unquotable here.
        if (leg.kind == BPC.KIND_V4_NATIVE) {
            (tokenIn, tokenOther) = BPC.nativeMapVerified(tokenIn, tokenOther, hub.weth());
            if (tokenIn == address(0) && tokenOther == address(0)) return (0, false);
        }
        (address c0, address c1) = BPC.sortTokens(tokenIn, tokenOther);
        // Parity with the Router's BPX-2026-009 refusals: a leg whose direction is not
        // the direction of its tokens, or that names a pool its key does not derive
        // to, is unquotable, so preview and execution agree.
        if (leg.zeroForOne != (tokenIn == c0)) return (0, false);
        if (leg.pool != address(uint160(uint256(BPC.computeV4PoolId(c0, c1, leg.fee, leg.tickSpacing, leg.hooks))))) return (0, false);
        IV4Q.V4PoolKey memory key = IV4Q.V4PoolKey({
            currency0: c0, currency1: c1, fee: leg.fee,
            tickSpacing: leg.tickSpacing, hooks: leg.hooks
        });
        try IV4Q(mgr).unlock(abi.encode(key, leg.zeroForOne, amtIn, w[0], w[1], w[2]))
            returns (bytes memory)
        {
            return (0, false);
        } catch (bytes memory reason) {
            int256 d0; int256 d1;
            (spoke, d0, d1) = _ownDeltas(reason);
            int256 ow = leg.zeroForOne ? d0 : d1;
            if (ow < 0) w[3] = uint256(-ow);
            int256 rv = leg.zeroForOne ? d1 : d0;
            if (rv > 0) out = uint256(rv);
        }
    }

    /// @notice Truth-corrected plan: explore with the Solver (view formulas),
    ///         then re-price the chosen route by dry-running every
    ///         concentrated leg on the pool itself, propagating exact
    ///         amounts across hops. `exactOut` is the execution-grade NET
    ///         output: the dry-run total less the protocol fee, taken where the
    ///         Router takes it (anchor-hop input on a multi-hop route, the
    ///         output on a single hop) and rounded up as the Router does, so it is
    ///         the floor the Router honours in this block — derive userMinOut
    ///         from it. That holds where every leg's venue answered the
    ///         dry-run: a concentrated leg it could not ask (the pool refused;
    ///         no V4 manager, a fail-closed hook, an oversize amount) is priced
    ///         on the plan's own point, capped at it (Q1), not measured.
    ///         The returned `route` keeps the pool-math attestation
    ///         (totalOut/singleOut; on 2+ hops in the net-of-input-fee frame)
    ///         that the Router compares against;
    ///         the floor ratio chosen by the Solver is preserved and applied
    ///         to the exact total. Additive & opt-in:
    ///         no existing path is modified. Call via eth_call (non-view by
    ///         necessity, like the official quoters; reverts make it
    ///         state-free).
    function previewPlanExact(address tIn, address tOut, uint256 amountIn)
        external returns (Route memory route, uint256 exactOut)
    {
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, tOut, amountIn);
        return _exact(plan.best, amountIn);
    }

    /// @notice The registry fitness of a Gate wrapper: (vitality, depth18, psi), read through the
    ///         identity the Router's door and the kind-9 leg demand (BPC.gateWrapperLive). Zeros
    ///         unless `pool` is an admitted Gate's wrapper for (tA, tB, fee) with a live adapter.
    ///         The Gate's `vitalOf` is the one producer; the Quoter adds no figure of its own.
    function gateVitalOf(address pool, address tA, address tB, uint24 fee)
        external view returns (uint256 v, uint256 depth18, uint256 psi)
    {
        if (!BPC.gateWrapperLive(address(hub), pool, tA, tB, fee)) return (0, 0, 0);
        return IGateVitalQ(IGateWrapperQ(pool).gate()).vitalOf(pool);
    }

    /// @notice The Router's fee calendar for `hops`, asked of the one producer, `BPC.feeCalendar`:
    ///         `feeHop` is the first hop whose input is a registered bridge (`type(uint256).max`
    ///         when none is: every hop pays on its input) and `feeOnOut` marks a direct route
    ///         into a bridge, which pays on its output. The Quoter's routes are memory and the
    ///         producer reads `Hop[] calldata`; `_pack`, `_exact` and `_fundedOut` reach it
    ///         through this door (`this.feeCalendarOf`), so the scan is written once and the
    ///         crossing is paid only in an eth_call.
    function feeCalendarOf(Hop[] calldata hops, address tokenOut)
        external view returns (uint256 feeHop, bool feeOnOut)
    {
        return BPC.feeCalendar(address(hub), hops, tokenOut);
    }

    /// @notice The same execution-grade re-pricing as `previewPlanExact`, for a route built
    ///         off-chain instead of by the Solver. Gate legs (kind 9) are priced here through the
    ///         wrapper's adapter (Core.gateQuote); the Solver plans the Gate's live wrappers too
    ///         (Core.discoverWithGate) and the best door settles them. Call via eth_call.
    ///         A concentrated leg the dry-run cannot ask is priced on the route's own
    ///         `expectedOut`, capped at it: here that is the caller's number, not the Solver's.
    function previewRouteExact(Route memory route, uint256 amountIn)
        external returns (Route memory, uint256)
    {
        return _exact(route, amountIn);
    }

    function _exact(Route memory route, uint256 amountIn)
        private returns (Route memory, uint256 exactOut)
    {
        if (route.hops.length == 0) return (route, 0);
        // #44 (babayagaleet): on a multi-hop route the Router charges the fee on the INPUT of
        // the anchor hop (`Router:_execute`, same scan as `_pack`), and the next pool rounds on
        // the reduced amount; one deduction off the gross output over-promised by a wei. The
        // fee is modelled where it is charged. A single hop takes the output deduction below,
        // bounded by `_fundedOut` where the Router charges that hop on its input.
        // The anchor is `BPC.feeCalendar`'s, asked as `_pack` asks it: only at two hops or more.
        uint256 feeHop = type(uint256).max;
        bool feeOnOut;
        if (route.hops.length > 1)
            (feeHop, feeOnOut) =
                this.feeCalendarOf(route.hops, route.hops[route.hops.length - 1].tokenOut);
        // THE FLOOR'S FRAME (4007). The Solver attests `singleOutFloor` on the plan's output net
        // of the input fees (`BPC.netOfInputFees`, the one producer). On two hops or more the
        // walk below takes the same fees out of `carry`, so its gross output is in that net frame
        // and the floor is rescaled by the net plan figure, read here before the walk rewrites
        // the hops' `amountIn`. On one hop the walk takes no fee and the gross plan figure stays
        // the divisor. Net over gross, the floor the preview carried sat a fee below the attested
        // rate (fin2-router, 2026-11-11).
        uint256 planOut = route.hops.length > 1
            ? BPC.netOfInputFees(route.hops, route.totalOut, feeHop, feeOnOut)
            : route.totalOut;
        // THE FEE WALK (`_walk`): the same walk as `_fundedOut`, here with the fee only
        // where the Router takes it on two hops or more (a single hop takes its deduction below),
        // and writing each hop's and leg's figures into the returned route.
        uint256 walkOut = _walk(route, amountIn, feeHop, feeOnOut || route.hops.length == 1, true, 0);
        // The route keeps the POOL-MATH attestation: totalOut/singleOut are
        // what the Router compares realised leg output against, and the fee is
        // the Router's own deduction on the way out — exactly as `_pack` reads
        // `route.totalOut` gross and derives `netOut` from it.
        uint256 floorExact = planOut == 0
            ? 0 : BPC.mulDiv(route.singleOutFloor, walkOut, planOut);
        route.totalOut       = walkOut;
        route.singleOut      = walkOut;
        route.singleOutFloor = floorExact;
        route.hasSurplus     = walkOut > floorExact;
        // FEE-02 (register row PROTOCOL_FEE_BPS; PoC in the eighth disclosure
        // round, closed 2026-09-03). The scalar an integrator turns into
        // `userMinOut` must be NET: the Router charges PROTOCOL_FEE_BPS on
        // every route, so a dry-run total returned as "execution-grade" over-promised by
        // exactly the fee, and a minOut derived from it with a buffer under 28 bps
        // died in RouterE(5) every time. Rounded UP, so the preview never promises
        // a wei more than delivery.
        //
        // WHERE the fee is taken follows the Router (bounty #44, superseding FEE_01's
        // "one deduction on the output"): a single hop is deducted on its output here and
        // bounded by `_fundedOut` below; a multi-hop
        // route pays on the INPUT of its anchor hop - the first whose input is a
        // bridge - or on every hop when none is. Taken on the output instead, the
        // fee was priced through the later hops' curves and the preview could
        // promise more than delivery. The multi-hop deduction happens in `_walk`.
        // A SINGLE HOP IS NOT ALWAYS CHARGED ON ITS OUTPUT (2026-10-13). The Router takes the fee
        // off the output only on a direct route INTO a bridge; a direct route whose input is a
        // bridge, or that touches none, pays on its INPUT (`_chargeHopFee`, rounded up) and the
        // venue prices what is left. `_fundedOut` funds the returned route exactly as the Router
        // will and prices it on the venues, and takes the fee off the output where the calendar
        // puts it there: the calendar's answer, read once, for every route.
        //
        // THE DEDUCTION FOLLOWS THE CALENDAR (Base fork, USDC->DAI 10k at block 49800000,
        // 2026-11-13). Until then a single hop was deducted on its output whatever the calendar
        // said and the funded figure only bounded it from below. A venue's output is concave in
        // its input, so on an input-charged hop the venue priced on the net input pays MORE than
        // the gross output less the fee - by the curve's bend over the fee: 25.5 bps on that thin
        // DAI pool (6533.52 promised, 6550.18 delivered), 0.005 bps on a deep one - and a floor
        // taken from the scalar sat that far under the fill. The output deduction is applied
        // only where the Router applies it; elsewhere the scalar is the funded figure, the
        // Router's own, and the min below is the pin between the two producers
        // (SHARED_QUANTITIES.md, "the net output the exact door promises"). A multi-hop route
        // took its fee inside `_walk`, at the hop the Router takes it (#44), and its funded
        // figure is the same walk.
        // A walk that funded nothing promises 0 whatever a second walk says (the min below), so
        // no venue is asked again: over a route `_walk` zeroed, hop 0 would ask for 0.
        //
        // THE FIGURE IS FOR THE BYTES HANDED BACK (R1, 2026-12-09). The route above carries what
        // the walk measured and two things it did not: the caller's floor, rescaled, and the
        // caller's leg weights. The Router reads both, and refused 42 of 85 blind draws the door
        // had priced: the floor over what the venues pay (RouterE(5)), a leg whose share buys
        // nothing (RouterE(8)). So the funded walk is the ASKED one, on every calendar: 0 where
        // the Router would stop the returned route, and a route it stops has no figure.
        exactOut = walkOut == 0 ? 0 : _fundedOut(route, amountIn, walkOut);
        // Q3 AT THE EXACT DOORS (W3-F2, Luis_MZ, bounty). A leg the Router refuses (RouterE(9)
        // hook, RouterE(11) key, RouterE(8) native side) falls back to the plan's claim in
        // `_priceLeg`, and that claim was returned as execution-grade. Asked of `_pack`'s own
        // producer; the route keeps its attestation, the scalar says the Router will not fill.
        if (_hookRefusedIn(route)) exactOut = 0;
        // A TAXED INPUT INTO A CONCENTRATED LEG (bounty uid 3984, 2026-11-11). The Router pays
        // a V3-family pool and refuses the leg when the pool received less than it paid
        // (`_v3Callback`, RouterE(13): a taxed token is routed where the venue takes it). The
        // pool's own dry-run never pays, so no transfer was measured and the scalar promised
        // the fill. Measured here at the same seam, on the legs as the Router will fund them.
        if (exactOut != 0 && _inputTaxedIn(route)) exactOut = 0;
        // A POOL TWICE IN ONE HOP (opencode OC-07, 2026-10-27). Every leg above is priced against
        // the pool as it stands before the swap; the Router runs the legs in turn, and the second
        // meets the pool the first moved. On a V2 pair with a fee the split in sequence pays less
        // than the legs priced side by side (measured: 5 bps over delivery, one pair, an order of
        // 0.1% of its reserves), so the scalar over-promised. The Solver merges a pool's legs and
        // never plans it; a route built off-chain can. No exact figure: fail closed, as above.
        if (_poolTwiceInAHop(route)) exactOut = 0;
        return (route, exactOut);
    }

    /// @dev True when two legs of one hop name the same pool (a V4 leg: the same poolId).
    function _poolTwiceInAHop(Route memory route) private pure returns (bool) {
        for (uint256 h; h < route.hops.length; ++h) {
            Leg[] memory legs = route.hops[h].legs;
            for (uint256 i = 1; i < legs.length; ++i) {
                for (uint256 j; j < i; ++j) {
                    if (legs[i].pool == legs[j].pool) return true;
                }
            }
        }
        return false;
    }

    /// @dev What the Router delivers for `route` when it charges the protocol fee on an input:
    ///      `BPC.feeCalendar`, as `Router._execute` (`feeOnOut` for a direct route into a bridge,
    ///      else the first hop whose input is a bridge, else every hop), the same base
    ///      (hop 0: the order capped by the committed legs; later hops: what arrived), the same
    ///      round-up, the same pro-rata funding of the legs. The exact door's net figure:
    ///          0                              where the asked walk w is 0 (the Router stops the route)
    ///          walkOut - ceil(walkOut * fee)  where the calendar takes the fee off the output
    ///          min(walkOut, w)                where it takes it on an input (already off in `_walk`)
    ///      The calendar is read as the calendar, never off the figure: a funded figure of
    ///      uint256.max is a figure (EQ-S; until 2026-12-10 it read as "fee on the output").
    ///      Asked (`_walk`'s `ask`), so 0 on either calendar where the Router refuses the route:
    ///      E(route, a) != 0 only if the Router settles these bytes at (a, E). The route is the
    ///      one `_exact` has just written, so a leg funded with exactly what it was written at
    ///      keeps the venue's answer of that walk (`ask == 2`): same leg, same input, same call.
    function _fundedOut(Route memory route, uint256 amountIn, uint256 walkOut) private returns (uint256) {
        uint256 n = route.hops.length;
        // The Router's calendar, `BPC.feeCalendar` (no hop: no question asked, nothing charged).
        (uint256 feeHop, bool feeOnOut) =
            this.feeCalendarOf(route.hops, n == 0 ? address(0) : route.hops[n - 1].tokenOut);
        uint256 w = _walk(route, amountIn, feeHop, feeOnOut, false, 2);
        if (w == 0) return 0;
        if (feeOnOut) return walkOut - BPC.mulDivUp(walkOut, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
        return w < walkOut ? w : walkOut;
    }

    /// @dev Whether the Router settles `route` at `minOut` in this state (G7 base midtail-3:4):
    ///      each of its measured-output refusals, the delivery under the floor the bytes carry
    ///      (net of the fee, on the output too), the per-leg floor and the hop budget, asked of
    ///      the venues' dry-run on every fee calendar. With them two refusals the bytes decide
    ///      alone (R1): the route's own floor against what the venues pay, before the fee on the
    ///      output (`Router._execute`, `outCap < effMin`), and a pair leg funded with something
    ///      that buys nothing (`Router._execPairAmt`), both asked in `_walk`. Asked of the walk itself: `_fundedOut`
    ///      answers `_exact` against a walk already run; here none had run.
    function _settles(Route memory route, uint256 amountIn, uint256 minOut) private returns (bool) {
        uint256 n = route.hops.length;
        (uint256 feeHop, bool feeOnOut) =
            this.feeCalendarOf(route.hops, n == 0 ? address(0) : route.hops[n - 1].tokenOut);
        uint256 w = _walk(route, amountIn, feeHop, feeOnOut, false, 1);
        if (feeOnOut) w -= BPC.mulDivUp(w, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
        return w >= minOut;
    }

    /// @dev A hop of exact legs, funded as `_walk` funds it: each leg takes its declared share of
    ///      `carry` and is walked by `_walkLeg`. Returns the hop's output, the sum of the legs'
    ///      bounds and how many legs carry one. `bounded == type(uint256).max` is the refusal
    ///      (a leg the Router would stop, `_refused`): a count of legs never reaches it, so no
    ///      sum is read as a refusal. Out of `_walk`'s frame for the stack of the other code generations.
    function _fundExact(
        uint256[6] memory acc, Hop memory hop, uint256 carry, uint256 legSum, bool write, uint256 ask
    ) private returns (uint256 hopOut, uint256 hopBound, uint256 bounded) {
        for (uint256 l; l < hop.legs.length; l++) {
            Leg memory leg = hop.legs[l];
            uint256 legIn = legSum == 0 ? 0 : BPC.mulDiv(leg.amountIn, carry, legSum);
            (uint256 legOut, uint256 bound) = _walkLeg(acc, leg, hop, legIn, write, ask);
            if (_refused(legOut, bound)) return (0, 0, type(uint256).max);
            if (bound != 0) {
                hopBound += bound;
                ++bounded;
            }
            hopOut += legOut;
        }
    }

    /// @dev THE FEE WALK, the one producer of the exact door's funded figure and of `_settles`'s:
    ///      the route funded from `amountIn` as `Router._execute` funds it. At every hop the divisor is the
    ///      hop commitment, the legs' own sum, as in the Router (`_hopScaleImpactAndQuote` reads
    ///      `_legSum(hop)`, never `hop.amountIn`): Q773 (hop 1 on) and T04 (hop 0). A hop the
    ///      calendar charges on its input (`BPC.paysOnInput`) pays before its cap, rounded up, on
    ///      min(order, legs' sum) at hop 0 and on what arrived later (`_chargeHopFee`), then hop 0
    ///      is capped at the legs' sum (the quote-side twin of the Router's hop-0 cap: a plan the
    ///      Solver's capacity clamp cut is never priced at its pre-clamp size). A fee that takes
    ///      all that entered the hop leaves nothing to sell: 0, never a venue's answer for an input
    ///      of 0. `write` records each leg's and hop's funded input and output in the route,
    ///      0 in the hops such a fee left unfunded (`_unfund`). `ask` asks each leg and hop two of
    ///      the Router's measured refusals against the legs' bounds, `Router._execScaled`'s per-leg
    ///      floor and `_execute`'s hop budget, same constants, same referent: 0 at the first it
    ///      would refuse, as a walk the Router stops delivers nothing. The bound is the bytes'
    ///      attestation, read before `write` replaces it, lifted as `_execScaled` lifts it to the
    ///      covered share of the frame's quote (`_frameQuote`). `ask` asks the route a third, the
    ///      protocol floor (`Router._execute`, before the fee on the output): the last hop's gross
    ///      output against `BPC.routeFloorBps` of that hop's base, each leg's frame quote or,
    ///      where the frame prices none, its bound. The share is the Router's, from its own
    ///      producers (`BPC.wImp` on the impact the frame measures, `BPC.legShaveBps` on the
    ///      bytes' amounts), over every hop: the door holds no floor constant of its own.
    function _walk(
        Route memory route, uint256 amountIn, uint256 feeHop, bool feeOnOut, bool write, uint256 ask
    ) private returns (uint256 carry) {
        carry = amountIn;
        // The protocol floor's accumulators, in memory for the stack: [0] the route's impact
        // (`BPC.wImp` summed over every leg), [1] the hop's base (the last hop's stays), [2] the
        // hop holds a blind leg (`Router._execute`'s `hopBlind`), reset with [1].
        // [3..5] the frame referents of a price-limited hop's leg under `ask` (`_askLeg`).
        uint256[6] memory acc;
        for (uint256 h; h < route.hops.length; h++) {
            Hop memory hop = route.hops[h];
            uint256 legSum = _legSum(hop);
            if (BPC.paysOnInput(h, feeHop, feeOnOut)) {
                uint256 fee = BPC.mulDivUp(h == 0 && carry > legSum ? legSum : carry, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
                if (fee >= carry) {
                    if (write) _unfund(route.hops, h);
                    return 0;
                }
                carry -= fee;
            }
            if (h == 0 && carry > legSum) carry = legSum;
            uint256 hopOut;
            uint256 hopBound;
            uint256 bounded;
            (acc[1], acc[2]) = (0, 0);
            // A PRICE-LIMITED HOP (first leg carries `BPC.v4Limit`, exact legs behind it) is
            // funded as the Router funds its bytes (`_fundLimited`): the limited leg fills by
            // windows out of the hop's whole input and the exact legs share what it leaves.
            // Under `write` the legs are first written at their shares (`_writeShares`), and
            // the funding reads the written bytes, the ones the Router will be handed.
            if (hop.legs.length >= 2 && _limited(hop.legs[0])) {
                if (write) _writeShares(acc, hop, carry, legSum);
                (hopOut, hopBound, bounded) = _fundLimited(acc, hop, carry, h == 0, ask);
            } else {
                (hopOut, hopBound, bounded) = _fundExact(acc, hop, carry, legSum, write, ask);
            }
            if (bounded == type(uint256).max) return 0;
            // THE HOP BUDGET, IN WHOLE NUMBERS (2026-12-09). The Router's question is
            // `hopGot + slack < hopBound` over the integers. The slack is one average leg's and
            // never above `hopBound`, so the difference below is total over uint256 and the same
            // inequality; the sum is not, and since the exact door asks (R1) both of its terms can
            // be the caller's own claim: it left uint256 and the door answered with a panic
            // (test/QuoterHopBudgetInWholeNumbers.t.sol).
            if (hopBound != 0
                && hopOut < hopBound - BPC.mulDiv(hopBound / bounded, BPC.BPS - BPC.LEG_FLOOR_BPS, BPC.BPS)) return 0;
            // A BLIND LEG, as the Router reads it: off the last hop it is refused; on it the
            // hop's declared figure anchors the floor when it is the larger. Read before
            // `write` replaces it: the Router reads the bytes' figure.
            if (acc[2] != 0) {
                if (h + 1 != route.hops.length) return 0;
                if (hop.expectedOut > acc[1]) acc[1] = hop.expectedOut;
            }
            if (write) (hop.amountIn, hop.expectedOut) = (carry, hopOut);
            carry = hopOut;
        }
        // The route floors, as `Router._execute` reads them against what the venues paid: the
        // bytes' own (`singleOutFloor`) and the protocol's. A hop past 2**128 has no share
        // (`_routeFloorBps`): refused here, never a panic of the door.
        if (ask != 0) {
            uint256 floorBps = _routeFloorBps(route.hops, acc[0]);
            if (floorBps > BPC.BPS || carry < route.singleOutFloor) return 0;
            if (carry < BPC.mulDivUp(
                acc[1], floorBps, BPC.BPS)) return 0;
        }
    }

    /// @dev One leg of `_walk` at `legIn`, out of the walk's frame for the stack: priced, asked
    ///      where `ask` (`bound` is `_askLeg`'s, 0 where not asked) and written where `write`,
    ///      never once the bound refuses it. A refused leg is the pair (0, uint256.max), which
    ///      no answered leg is (`_refused`).
    ///      `ask == 2`: the bytes are this door's own writing (`_fundedOut`), and a leg funded
    ///      with exactly its written amount reads the answer written beside it; any other
    ///      funding asks the venue.
    function _walkLeg(uint256[6] memory acc, Leg memory leg, Hop memory hop, uint256 legIn, bool write, uint256 ask)
        private returns (uint256 legOut, uint256 bound)
    {
        legOut = ask == 2 && legIn == leg.amountIn
            ? leg.expectedOut : _priceLeg(leg, hop.tokenIn, hop.tokenOut, legIn);
        if (ask != 0) {
            // `Router._execPairAmt` refuses a pair leg whose input buys nothing (RouterE(8)); a
            // leg funded with nothing is skipped (`_execScaled`). Read at `legIn`, the Router's
            // funding, never at the bytes' amount: the fee can leave a 1-wei share unfunded.
            if (legIn != 0 && legOut == 0 && BPC.kindHas(leg.kind, BPC.A_RESERVES)) return (0, type(uint256).max);
            bound = _askLeg(acc, leg, hop, legIn);
            if (_underFloor(legOut, bound)) return (0, type(uint256).max);
        }
        if (write) (leg.amountIn, leg.expectedOut) = (legIn, legOut);
    }

    /// @dev THE LEG FLOOR, as `Router._execScaled` asks it of what a leg delivered:
    ///          refused(out, bound)  <=>  out < ceil(bound * LEG_FLOOR_BPS / BPS)
    ///      A leg with no bound is never refused (the right side is 0).
    function _underFloor(uint256 legOut, uint256 bound) private pure returns (bool) {
        return legOut < BPC.mulDivUp(bound, BPC.LEG_FLOOR_BPS, BPC.BPS);
    }

    /// @dev A REFUSAL IS NOT A FIGURE (EQ-S, 2026-12-10). `_walkLeg` reports a refused leg as the
    ///      pair (0, uint256.max). The pair is under the leg floor (`_underFloor`, 0 < the floor
    ///      of the largest bound, LEG_FLOOR_BPS being above 0) and every answered leg is at or
    ///      over it, so no answered leg is this pair, whatever it claims and whatever the venue
    ///      pays. Read off the bound alone, a leg funded in full that claimed uint256.max was a
    ///      refusal (test/QuoterHopBudgetInWholeNumbers.t.sol).
    function _refused(uint256 legOut, uint256 bound) private pure returns (bool) {
        return bound == type(uint256).max && legOut == 0;
    }

    /// @dev A hop's commitment, as `Router._legSum` reads it: the sum of its exact legs' inputs.
    ///      A price-limited leg fills out of the hop's whole input and is left out.
    function _legSum(Hop memory hop) private pure returns (uint256 c) {
        for (uint256 l; l < hop.legs.length; l++) if (!_limited(hop.legs[l])) c += hop.legs[l].amountIn;
    }

    /// @dev Whether `leg` carries a price limit (`BPC.v4Limit`).
    function _limited(Leg memory leg) private pure returns (bool on) {
        (on, ) = BPC.v4Limit(leg.auxId);
    }

    /// @dev A price-limited hop as `_walk` writes it: every leg at its share of `carry` over the
    ///      exact legs' sum, the limited first leg's never above `carry`, each with the venue's
    ///      dry-run at that share. The exact legs still sum to `carry`, less at most a wei per
    ///      leg, so the hop's commitment is what any hop's is.
    function _writeShares(uint256[6] memory acc, Hop memory hop, uint256 carry, uint256 legSum) private {
        for (uint256 l; l < hop.legs.length; l++) {
            uint256 legIn = legSum == 0 ? 0 : BPC.mulDiv(hop.legs[l].amountIn, carry, legSum);
            if (l == 0 && legIn > carry) legIn = carry;
            _walkLeg(acc, hop.legs[l], hop, legIn, true, 0);
        }
    }

    /// @dev A price-limited hop funded from `carry` as the Router funds its bytes, term by term:
    ///      the commitment (`_legSum`) and, at the first hop, its cap; the limited leg's floor,
    ///      its share of the input; the window bar, MIN_SPLIT_IMPROVEMENT_PPM of what the exact
    ///      legs declare (`Router._v4Bar`); the fill by windows on the pool itself (`_simV4`,
    ///      `_v4Rounds`); and the exact legs on what is left, each at its share
    ///      (`Router._carry`). Under `ask` each leg is asked on the Router's referents
    ///      (`_askLeg`). Returns the hop's output and `_walk`'s bound sums, the count
    ///      `type(uint256).max` at the first leg the Router would refuse (as `_fundExact`).
    function _fundLimited(uint256[6] memory acc, Hop memory hop, uint256 carry, bool first, uint256 ask)
        private returns (uint256 hopOut, uint256 hopBound, uint256 bounded)
    {
        uint256 s = _legSum(hop);
        if (first && carry > s) carry = s;
        if (s == 0) s = 1;
        uint256[4] memory w = _limitedTerms(hop, carry, s);
        (hopOut, ) = _simV4(hop.legs[0], hop.tokenIn, carry, w);
        if (ask != 0) {
            (acc[3], acc[4], acc[5]) = (w[2], w[3] < w[2] ? w[3] : w[2], w[2] == 0 ? 1 : w[2]);
            hopBound = _askLeg(acc, hop.legs[0], hop, w[3]);
            if (_underFloor(hopOut, hopBound)) return (0, 0, type(uint256).max);
            if (hopBound != 0) bounded = 1;
        }
        for (uint256 i = 1; i < hop.legs.length; i++) {
            if (ask != 0) (acc[3], acc[4], acc[5]) = (BPC.mulDiv(hop.legs[i].amountIn, carry, s), carry - w[3], carry);
            (uint256 legOut, uint256 bound) =
                _walkLeg(acc, hop.legs[i], hop, BPC.mulDiv(hop.legs[i].amountIn, carry - w[3], s), false, ask);
            if (_refused(legOut, bound)) return (0, 0, type(uint256).max);
            if (bound != 0) { hopBound += bound; ++bounded; }
            hopOut += legOut;
        }
        acc[5] = 0;
    }

    /// @dev The terms a price-limited hop's first leg fills under, out of `_fundLimited`'s frame
    ///      for the stack: [0] its limit tick with bit 255 set, [1] the window bar, [2] its
    ///      floor (its share of `carry` over the commitment `s`); [3] is `_simV4`'s to write.
    function _limitedTerms(Hop memory hop, uint256 carry, uint256 s) private pure returns (uint256[4] memory w) {
        Leg[] memory legs = hop.legs;
        (, int24 tick) = BPC.v4Limit(legs[0].auxId);
        w[0] = (uint256(1) << 255) | uint256(uint24(tick));
        for (uint256 i = 1; i < legs.length; i++) w[1] += legs[i].expectedOut;
        w[1] = BPC.mulDiv(w[1], MIN_SPLIT_IMPROVEMENT_PPM, 1_000_000);
        w[2] = BPC.mulDiv(legs[0].amountIn, carry, s);
    }

    /// @dev The hops from `h` on, which a fee that ate the carry left unfunded: every
    ///      hop's and leg's input and output written 0, the figures the Router funds them with,
    ///      never the plan's. No venue is asked.
    function _unfund(Hop[] memory hops, uint256 h) private pure {
        for (; h < hops.length; h++) {
            Hop memory hop = hops[h];
            (hop.amountIn, hop.expectedOut) = (0, 0);
            for (uint256 l; l < hop.legs.length; l++) (hop.legs[l].amountIn, hop.legs[l].expectedOut) = (0, 0);
        }
    }

    /// @dev One leg under `ask`, as the Router asks it. The bound `Router._execScaled` holds it
    ///      to: the attestation at `legIn`, never under MIN_QUOTE_COVERAGE_BPS of the frame's
    ///      quote (`_frameQuote`); the bound itself, never a signal (the floor is asked of it
    ///      by the caller, `_underFloor`). And the leg's protocol-floor terms into
    ///      `_walk`'s accumulators: its `BPC.wImp` share of the route's impact, its share of the
    ///      hop's base (the frame quote, or the bound where the frame prices none: there no lift
    ///      moves the bound, the covered share of 0 being 0) and its squared amount; and into
    ///      acc[2] whether it is blind as `Router._execute` reads it (`hopBlind`: funded, with
    ///      no attestation and no frame quote).
    ///      In a price-limited hop (`acc[5] != 0`) the referents are the Router's: the frame is
    ///      measured at `acc[3]` (the limited leg's floor, an exact leg's share of the hop's
    ///      whole input) and its quote carried to what the leg is funded with, `acc[4]` over
    ///      `acc[5]` (`Router._carry`); the attestation reads `legIn`, never past `acc[3]`.
    function _askLeg(uint256[6] memory acc, Leg memory leg, Hop memory hop, uint256 legIn)
        private view returns (uint256 bound)
    {
        uint256 at = legIn;
        uint256 amt = legIn;
        if (acc[5] != 0) {
            at = acc[3];
            if (amt > at) amt = at;
        }
        bound = (leg.expectedOut != 0 && leg.amountIn != 0)
            ? BPC.mulDiv(leg.expectedOut, amt, leg.amountIn) : 0;
        (uint256 q, uint256 imp) = _frameQuote(leg, hop.tokenIn, hop.tokenOut, at);
        if (acc[5] != 0) q = BPC.mulDiv(q, acc[4], acc[5]);
        uint256 legSum = _legSum(hop);
        acc[0] += BPC.wImp(imp, leg.amountIn, hop.legs.length, legSum == 0 ? 1 : legSum);
        acc[1] += q != 0 ? q : bound;
        if (legIn != 0 && leg.expectedOut == 0 && q == 0) acc[2] = 1;
        uint256 covered = BPC.mulDiv(
            q, BPC.MIN_QUOTE_COVERAGE_BPS, BPC.BPS);
        if (bound < covered) bound = covered;
    }

    /// @dev The protocol floor's share of the route, as `Router._execute` composes it: over every
    ///      hop, `BPC.legShaveBps` of the bytes' leg amounts and the declared legs, with the
    ///      route's impact `impactAcc`, into `BPC.routeFloorBps`. `type(uint256).max`, a share
    ///      no route has, where a hop's amounts sum past 2**128: `BPC.legShaveBps` squares the
    ///      sum checked and the Router's own swap reverts there (`Router._execute`, `a * a`).
    function _routeFloorBps(Hop[] memory hops, uint256 impactAcc) private pure returns (uint256) {
        uint256 legShv;
        uint256 declaredLegs;
        for (uint256 h; h < hops.length; h++) {
            Leg[] memory legs = hops[h].legs;
            uint256 sA;
            uint256 sA2;
            for (uint256 l; l < legs.length; l++) {
                uint256 a = legs[l].amountIn;
                unchecked { sA += a; }
                if ((a | sA) >> 128 != 0) return type(uint256).max;
                sA2 += a * a;
            }
            legShv += BPC.legShaveBps(sA, sA2);
            declaredLegs += legs.length;
        }
        return BPC.routeFloorBps(impactAcc, declaredLegs, legShv);
    }

    /// @dev The quote and the raw impact the Router measures in-frame for a leg at `legIn`, from
    ///      the Router's own producers, kind by kind as `Router._hopScaleImpactAndQuote` asks
    ///      them: `BPC.legQuoteImpact` for the pair-shaped and concentrated kinds; `BPC.v4LegOut`
    ///      on the key `Router._v4LegQuote` derives for a single-tick leg, at the default impact;
    ///      no quote and the default impact for a kind the frame does not price.
    ///      `Router._execScaled` never lets a leg's bound rest under MIN_QUOTE_COVERAGE_BPS of
    ///      the quote, whatever the bytes attest, and `Router._execute` anchors the protocol
    ///      floor on it.
    function _frameQuote(Leg memory leg, address tIn, address tOut, uint256 legIn)
        private view returns (uint256 q, uint256 imp)
    {
        imp = BPC.DEFAULT_IMPACT_BPS;
        if (BPC.kindHasAny(leg.kind, BPC.A_RESERVES | BPC.A_CONC_POOL)) {
            (q, imp, ) = BPC.legQuoteImpact(leg, tIn, tOut, legIn);
        } else if (BPC.kindHas(leg.kind, BPC.A_CONC_SING)) {
            address other = address(uint160(uint256(leg.auxId)));
            if (other == address(0)) return (0, imp);
            if (leg.kind == BPC.KIND_V4_NATIVE) {
                (tIn, other) = BPC.nativeMapVerified(tIn, other, hub.weth());
                if (tIn == address(0) && other == address(0)) return (0, imp);
            }
            (address t0, address t1) = BPC.sortTokens(tIn, other);
            q = BPC.v4LegOut(hub.v4PoolManager(),
                BPC.computeV4PoolId(t0, t1, leg.fee, leg.tickSpacing, leg.hooks),
                legIn, leg.fee, leg.tickSpacing, leg.zeroForOne);
        }
    }

    /// @dev One leg priced at `legIn`, through the venue itself where it can be asked. The
    ///      single pricing step of `previewPlanExact`, shared by its two passes (the plan as
    ///      committed, and the plan as the Router will fund it once the fee is taken).
    function _priceLeg(Leg memory leg, address tIn, address tOut, uint256 legIn)
        private returns (uint256 legOut)
    {
        // Whether the venue spoke (`_ownDeltas`). The kinds priced by a view have always spoken:
        // their 0 is their answer.
        bool spoke = true;
        if (BPC.kindHas(leg.kind, BPC.A_CONC_POOL)) {
            (legOut, spoke) = _simConc(leg.pool, leg.zeroForOne, legIn);
        } else if (leg.kind == BPC.KIND_V2) {
            // DEDUP BP-14/P4: price via the ONE Core dispatcher — the
            // same deployed library bytecode the Solver links — not a
            // local re-implementation of the V2 branch. The 0 -> 30
            // bps fee default now lives in universalQuote alone
            // (parity pinned by test/CoreV2QuoteParity.t.sol). The
            // ctx carries coordinates only. NOTE: structural
            // quote==exec coherence holds for Solver<->Quoter here;
            // the Router keeps its own inlined copies (gas/stack) —
            // compile-time coherence, registered in the Seam Register.
            // THE TWO TOKENS ARE COORDINATES NOW (bounty #85, Remember
            // Me): the KIND_V2 arm asks whether the pair holds the
            // reserves it declares, and that question reads both
            // balances. Left at address(0) they read as zero holdings,
            // and every honest V2 leg of a preview would quote 0.
            QuoteCtx memory qc;
            qc.kind       = BPC.KIND_V2;
            qc.pool       = leg.pool;
            qc.zeroForOne = leg.zeroForOne;
            qc.fee        = leg.fee;
            qc.tokenIn    = tIn;
            qc.tokenOther = tOut;
            (legOut, , , ) = BPC.universalQuoteRank(qc, legIn, type(uint256).max, false);
        } else if (BPC.kindHas(leg.kind, BPC.A_CONC_SING)) {
            uint256[4] memory w;
            (legOut, spoke) = _simV4(leg, tIn, legIn, w);
        } else if (leg.kind == BPC.KIND_EXTERNAL) {
            // A Gate wrapper is priced by its own adapter through the ONE producer the Solver
            // plans with (BPC.gateQuote: the Router's identity, BPC.gateWrapperLive, then the
            // view `quote` under GATE_QUOTE_GAS), then here only the eth_call `quoteCall` when
            // the view has no answer, asked in a frame that reverts (`dryQuoteCall`, 3330): a
            // venue that prices by running the swap leaves nothing behind for the next pricing.
            // A failure is 0, never the plan's point. A pool that is
            // not an admitted Gate's wrapper for this hop and fee, or whose family has no live
            // adapter, prices 0. Each adapter answer runs under GATE_QUOTE_GAS, so one leg
            // cannot spend the whole quote's gas.
            bool live;
            (live, legOut, ) = BPC.gateQuote(
                address(hub), leg.pool, tIn, tOut, leg.fee, leg.zeroForOne, legIn, false);
            if (live && legOut == 0) {
                legOut = _dryQuoteCall(leg.pool, leg.zeroForOne, legIn);
            }
        } else {
            // SOLIDLY — priced via the ONE Core dispatcher, exactly like
            // the V2 branch above (DEDUP BP-14/P4). universalQuote's
            // KIND_SOLIDLY arm asks the pool itself first, through the
            // executor's own producer (solidlyAskOut: the pair's number
            // less the wei the executor leaves it, so quote == execution
            // by construction); a fork without the selector
            // falls to the replicated curve at the live fee with a
            // 200 bps under-ask; a pool that answers nothing quotes 0.
            // Every arm lands AT or BELOW execution truth. The previous
            // linear rescale walked the TANGENT of a concave curve and
            // OVERSTATED whenever carry outgrew the plan (reported at up
            // to ~907 bps on a thin pool) — pinned RED-first by
            // test/QuoterOverQuote.t.sol. Tombstone kinds
            // also land here and quote 0 (universalQuote's fail-closed
            // default) because the ctx carries the LEG's kind: it used to be
            // forced to KIND_SOLIDLY, which priced any unknown kind on the
            // Solidly arm. NOTE: a FRESH ctx — the `qc`
            // above is PINNED to KIND_V2, and reusing it would price
            // Solidly on the constant-product arm. tokenIn is REQUIRED
            // (getAmountOut is direction-keyed on it); tokenOther feeds
            // the depth read (discarded here) and, with tokenIn, the
            // held-reserves check of bounty #85.
            QuoteCtx memory sc;
            sc.kind       = leg.kind;
            sc.pool       = leg.pool;
            sc.zeroForOne = leg.zeroForOne;
            sc.fee        = leg.fee;
            sc.stable     = leg.stable;
            sc.tokenIn    = tIn;
            sc.tokenOther = tOut;
            (legOut, , , ) = BPC.universalQuoteRank(sc, legIn, type(uint256).max, false);
        }
        // THE PLAN'S POINT, FOR A VENUE THAT COULD NOT BE ASKED AND FOR NO OTHER (Q1). A dry-run
        // the venue refused, or that could not be put to it (no manager, a hook failed closed,
        // an oversize amount), leaves one known point: the plan's (amountIn, expectedOut). AMM
        // output is concave: the linear rescale is the chord BELOW that point (understates:
        // safe) and the tangent ABOVE it (overstates), so the ratio is capped at 1: the leg may
        // keep the plan's own claim, never exceed it. A venue that SPOKE keeps its answer, 0
        // included: a pool that ran the swap and pays nothing has answered 0, and the plan's
        // point is not a second opinion on it (an emptied book priced at the route's own
        // claim, for an order the Router refuses; test/QuoterDryRunZeroIsAnAnswer.t.sol).
        if (!spoke) {
            uint256 base = leg.amountIn == 0 ? 1 : leg.amountIn;
            legOut = BPC.mulDiv(leg.expectedOut, legIn > base ? base : legIn, base);
        }
    }

    function bridgeAt(uint8 i) external view returns (address) { return hub.bridge(i); }
    function bridgesCount() external view returns (uint8) { return hub.bridgeCount(); }
    function isBridge(address t) external view returns (bool) { return hub.isBridgeToken(t); }
}

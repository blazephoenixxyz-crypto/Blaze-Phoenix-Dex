// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

// TWO HOOKLESS V4 BOOKS RANKED ABOVE 2^128 - 1: WHAT THE CORE ANSWERS FOR ONE OF THEM AT EACH
// BAR, AND WHICH OF THE TWO THE GATE KEEPS (v4walk c53-c55, I-BAR, the pair the c48 review asked
// for around the operator [ibar-5]).
//
// `Solver._quoteOnce` answers a hookless V4 book's single from the record of the scan's one walk,
// read at the bar the gate hands it (`BPC.atBar(w.out, w.rank, w.hi, w.cp, bar)`, bar = the best
// rank so far). Reading the record at bar 0 instead gives the same choice wherever the lemma
// `cp != 0 => rank <= cp` holds, and the lemma holds for every walk ranked at or under
// 2^128 - 1. Above it the ceiling at the promise's end saturates (`_v4Ceil`: max(2^128 - 1, out))
// while the walk's own figure does not, so `rank > cp` exists and the two readings can part.
//
// THE IDENTITY (what the single's answer is, for every rank, saturated or not): for every hop,
// every hookless V4 book b the scan walked and every bar the gate reaches b with,
//     single(b, order, bar) == universalQuoteRank(ctx(b), order, bar)
// the quote the Core gives at THAT bar, as before the record existed (2262f5f).
//
// THE PAIR: two hookless books of one pair, asked token0 to token1 at a price near 2^60, an
// order worth about 1.5 * 2^128 of token1.
//   A (fee 3000, spacing 60): one deep range; the order ends in its first stretch. Rank ~0.997000
//     of the order at the price: at or above 2^128 - 1.
//   B (fee 100, spacing 1): sixteen thin stretches over 29 ticks (2^90 of liquidity a position
//     against 2^126: its promise is next to nothing), then a deep range. Where its promise ends
//     the rest is worth more than 2^128 - 1, so its ceiling saturates there; its deep rank is
//     ~0.997005 of the order: above A's, by under the split gate's margin (25 ppm), so no split
//     of the two clears the gate either.
//
// WHAT THIS FILE GUARDS
//   1. The Core half of the identity, on a book whose rank is above its ceiling. The pair is
//      measured off the Core's own walk (`_isThePair`), and B is quoted at the two bars a gate
//      can reach it with: at the empty bar (0) the Core answers B's deep rank; at A's rank, which
//      B's saturated ceiling does not clear, it answers B's promise.
//   2. The limit of the rule, pinned as it measures: the gate's single for this pair is B, by
//      address, and not A; the hop promises B's output.
//
// THE LIMIT OF THE RULE, SAID AND NOT HIDDEN: where ranks pass 2^128 - 1 the single the gate
// keeps depends on which book its loop reaches first. Reached at the empty bar, B answers its
// deep rank and A does not outrank it: B keeps the hop. Reached after A, B would answer its
// promise and A would keep it. Only the first order is built here.
//   Measured at 63db7cb (c54): both books reach the singles' loop (a probe past the band reports
//   two kept), and the leg is the same book, not A, on the shipped tree and with [ibar-5] applied
//   (`atBar(.., 0)` in `_quoteOnce`). This file adds the comparison with B's address.
//   Read off `_buildHop` and `atBar`, NOT measured: that B holds the loop's first seat. At the
//   first seat the bar is 0, so `atBar(.., bar)` and `atBar(.., 0)` are one call: [ibar-5] is
//   equivalent there, and this file does NOT kill it. The scene with A in the first seat was not
//   built; [ibar-5] stays documented as alive in `.github/scripts/mutants.py`.
//   If `the gate's single is not B` goes red with A as the leg, the seats swapped and this pair
//   became the scene that tells [ibar-5] from the shipped code: register the operator against it.
//   With sixteen positions of 1e6 instead of 2^90 (the c53 scene) the hop is entered with one
//   candidate (measured, c54): B is gone before the band, and nothing above is asked.
// Out of reach of a swap either way: a V4 swap settles an int128.

import {BlazePhoenixCore as BPC, QuoteCtx, RoutePlan} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {SqFixture} from "./SqSameAnswer.t.sol";

contract SingleBarAtASaturatedCeilingTest is SqFixture {
    int24 constant T0 = 415860;             // sqrt price ~2^30: token1 per token0 ~2^60
    int24 constant THIN = 29;               // B's sixteen thin stretches end 29 ticks down
    uint128 constant DEEP = uint128(1 << 126);
    uint128 constant TOP = uint128(1 << 90);  // B's top, per position: thin, and not dust to the funnel
    uint256 constant ORDER = 45e19;
    uint256 constant CAP = type(uint128).max;

    address pA;
    address pB;
    QuoteCtx cA;
    QuoteCtx cB;

    function setUp() public {
        _deploy();
        // The books hold what they quote: more than 2^128 - 1 raw units of each token.
        MockERC20(tA).mint(address(mgr), 1e40);
        MockERC20(tB).mint(address(mgr), 1e40);
    }

    function _open(uint24 fee, int24 ts) internal returns (bytes32 pid, QuoteCtx memory c) {
        pid = BPC.computeV4PoolId(tA, tB, fee, ts, address(0));
        mgr.initialize(pid, mgr.sqrtAt(T0), T0, fee);
        c = QuoteCtx({
            kind: BPC.KIND_V4, pool: address(uint160(uint256(pid))), zeroForOne: true, fee: fee,
            tickSpacing: ts, stable: false, tokenIn: tA, tokenOther: tB, hooks: address(0),
            v4Manager: address(mgr), hub: address(0), decIn1: 18, decOther1: 18
        });
    }

    function _bookA() internal {
        (bytes32 pid, QuoteCtx memory c) = _open(3000, 60);
        mgr.addPosition(pid, -887220, 887220, 60, DEEP);
        pA = c.pool;
        cA = c;
        hub.seedPool(pA, BPC.KIND_V4, 3000, address(0), tA, tB);
    }

    function _bookB() internal {
        (bytes32 pid, QuoteCtx memory c) = _open(100, 1);
        for (int24 k = 1; k < 16; ++k) mgr.addPosition(pid, T0 - k, T0 + 1, 1, TOP);
        mgr.addPosition(pid, T0 - THIN, T0 + 1, 1, TOP);
        mgr.addPosition(pid, -887272, T0 - THIN, 1, DEEP);
        pB = c.pool;
        cB = c;
        hub.seedPool(pB, BPC.KIND_V4, 100, address(0), tA, tB);
    }

    /// The scan's walk of a book for the order: out, rank, hi, cp, and where it stopped.
    function _walk(QuoteCtx memory c) internal view returns (uint256[5] memory q) {
        uint160 st;
        (, , st, , q[0], q[1], q[2], q[3]) = BPC.v4StopQuote(c, ORDER);
        q[4] = st;
    }

    /// The pair is the one the header describes, measured off the Core's own walk.
    function _isThePair() internal view returns (uint256[5] memory a, uint256[5] memory b) {
        a = _walk(cA);
        b = _walk(cB);
        assertEq(a[4], 0, "A's deep walk stopped short: the scan takes it out of the gate");
        assertEq(b[4], 0, "B's deep walk stopped short: the scan takes it out of the gate");
        assertGe(a[1], CAP, "A's rank is under 2^128 - 1: the lemma still holds, nothing to ask");
        assertLt(b[0], CAP, "B's promise is not under 2^128 - 1");
        assertEq(b[3], CAP, "B's ceiling at its promise's end did not saturate");
        assertGt(b[1], a[1], "B's deep rank is not above A's");
        assertLt(b[1] - a[1], a[1] * 25 / 1_000_000, "B outranks A by more than the split gate's margin");
    }

    function _single(RoutePlan memory p) internal pure returns (address pool, uint256 out) {
        require(p.best.hops.length == 1, "the plan is not one hop");
        require(p.best.hops[0].legs.length == 1, "the hop is not a single");
        return (p.best.hops[0].legs[0].pool, p.best.hops[0].expectedOut);
    }

    /// The Core quotes B at the two bars a gate can reach it with (its deep rank at the empty
    /// bar, its promise at A's rank), and the gate's single for the pair is B, not A. The oracle
    /// of the first half is the Core's quote at each bar, not the record; the second half is the
    /// limit of the rule as it measures (see the header).
    function test_TwoSaturatedBooks_TheCoreCutsBAtAsRank_AndTheGateKeepsB() public {
        _bookA();
        _bookB();
        (uint256[5] memory a, uint256[5] memory b) = _isThePair();
        assertTrue(pA != pB, "the two books share an address: the leg cannot be told apart");

        (uint256 o, , uint256 r, ) = BPC.universalQuoteRank(cB, ORDER, 0, false);
        assertEq(o, b[0], "the Core's quote of B at the empty bar promises another output");
        assertEq(r, b[1], "the Core's quote of B at the empty bar does not rank B at its deep rank");

        (o, , r, ) = BPC.universalQuoteRank(cB, ORDER, a[1], false);
        assertEq(o, b[0], "the Core's quote of B at A's rank promises another output");
        assertEq(r, b[0], "the Core's quote of B at A's rank ranks B above its promise");

        (address pool, uint256 out) = _single(solver.findBestRoutePlan(tA, tB, ORDER));
        assertTrue(pool != pA, "the gate's single is A: the seats swapped (see the header)");
        assertEq(pool, pB, "the gate's single is not B");
        assertEq(out, b[0], "the hop does not promise B's output");
    }
}

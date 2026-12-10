// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

// A WALK'S QUOTE AT ANY BAR IS ITS QUOTE AT BAR 0, CUT BACK AT ONE POINT (v4walk T2, I-BAR).
//
// THE IDENTITY: for every hookless singleton context c, every amount a and every bar b,
//     universalQuoteRank(c, a, b) == atBar(out, rank, hi, cp, b)
// with (out, rank, hi, cp) what ONE walk at bar 0 answers (`BPC.v4StopQuote(c, a)`), and the
// same walk's stop what the book's own swap does up to the price it stopped at (the manager's
// `specSwap` of `a`, limited at `sStop`: the input it spends, the output it pays), asked of
// every walk of this file, in both directions, the blind fuzz included (`_stopIsTheBooks` in
// `_holds`; [ibar-9] zeroForOne, [ibar-10] oneForZero). `BPC.v4Stop` is that same answer
// projected, so it is no oracle of it (review c48, A1: four asserts against it could not fail).
// RED at 500e8e6 for the oneForZero half (`13332944490462850 != 13332944490462852` on the first
// cut row): the book priced its ticks one Q96 unit under the pool's table, so a limit set at
// the walk's stop lay one unit past the book's tick and its swap took one more stretch, a wei
// of input and a wei of fee (F-c49-1; the seam is pinned in test/CoreWalkStopSeam.t.sol).
// Every other family's quote does not read `bar` at all: it is `atBar` with
// `cp == 0`. The Solver's scan walks each hookless V4 book once for
// the hop's input and its single reads the quote at its bar off that walk (`_quoteOnce`).
//
// WHAT COUNTS AS A FAILURE (written before the first run): any of `out`, `rank`, `hi` differing
// at any bar of {0, 1, cp - 1, cp, cp + 1, out, rank, hi, a drawn one, max - 1, max}, in either
// direction, on any book drawn below; on the cut rows, a stop the book's own swap does not
// reproduce to the wei; a hooked key that answers.
// The books are drawn from the seed, not chosen: fee, spacing, the number of one-spacing dust
// ranges either side of the price (0 to 300: a walk that ends before the promise does, one that
// passes it, one the deep limit cuts), a tail behind them, and a book with no liquidity at its
// price. No walk was run to pick them.
//
// RED: no tree before the fix has `v4StopQuote`; the identity is pinned by its mutants
// ([ibar-*] in .github/scripts/mutants.py) and the three regimes below.
//
// THE LEMMA THE SOLVER'S RECORD STANDS ON: for every walk, cp != 0 => rank <= cp. `cp` is the
// promise plus the unspent rest valued at the price where the promise ends, rounded UP
// (`_v4Ceil`); every later stretch pays at a price no better, rounded down. While it holds, a
// bar that cuts the ranking (cp <= bar) cuts one that was not above the bar anyway, so the
// record's answer to the single does not depend on the bar it is read at ([ibar-5] is
// equivalent only while rank <= 2^128 - 1 and is NOT killed above it, see mutants.py). Asserted on every walk of this file (`_holds`) and to the last
// wei on a row of consecutive amounts whose rest is dust (`_lastWei`). RED: with the ceiling
// rounded down ([ibar-7], [ibar-8]) the row has a walk whose ranking is one wei over cp.
// Domain: rank < 2^128 (the ceiling saturates there; no book of this file pays that much).

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC, QuoteCtx} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";

contract CoreWalkQuoteAtAnyBarTest is Test {
    MockV4WindowManager mgr;
    address t0;
    address t1;
    address constant HOOK = address(uint160(1) << 100);
    uint256 constant MAX = type(uint256).max;

    function setUp() public {
        mgr = new MockV4WindowManager();
        address a = address(new MockERC20("A", "A"));
        address b = address(new MockERC20("B", "B"));
        (t0, t1) = a < b ? (a, b) : (b, a);
    }

    /// A book off `w`: `dust` one-spacing ranges either side of tick 0, a tail behind each
    /// side, and liquidity at the price unless `gap`.
    function _book(uint256 w, uint256 dust, bool gap) internal returns (QuoteCtx memory c) {
        uint24 fee = [uint24(100), 500, 3000, 10_000, 999_999][w % 5];
        int24 ts = [int24(1), 10, 60, 200][(w >> 8) % 4];
        bytes32 pid = BPC.computeV4PoolId(t0, t1, fee, ts, address(0));
        mgr.initialize(pid, BPC.sqrtPriceAtTick(0), 0, fee);
        uint128 liq = uint128(1e18 * (1 + (w >> 16) % 1e6));
        if (!gap) mgr.addPosition(pid, -ts, ts, ts, liq * 10);
        int24 edge = ts * int24(int256(dust + 1));
        for (int24 t = ts; t < edge; t += ts) {
            mgr.addPosition(pid, t, t + ts, ts, liq);
            mgr.addPosition(pid, -t - ts, -t, ts, liq);
        }
        int24 tail = ts * int24(int256((w >> 40) % 400));
        if (tail != 0) {
            mgr.addPosition(pid, edge, edge + tail, ts, liq / 7 + 1);
            mgr.addPosition(pid, -edge - tail, -edge, ts, liq / 7 + 1);
        }
        c = QuoteCtx({
            kind: BPC.KIND_V4, pool: address(uint160(uint256(pid))), zeroForOne: true, fee: fee,
            tickSpacing: ts, stable: false, tokenIn: t0, tokenOther: t1, hooks: address(0),
            v4Manager: address(mgr), hub: address(0), decIn1: 18, decOther1: 18
        });
    }

    function _flip(QuoteCtx memory c) internal pure {
        (c.zeroForOne, c.tokenIn, c.tokenOther) = (!c.zeroForOne, c.tokenOther, c.tokenIn);
    }

    function _at(QuoteCtx memory c, uint256 amt, uint256[4] memory q, uint256 bar) internal view {
        (uint256 o, , uint256 r, uint256 h) = BPC.universalQuoteRank(c, amt, bar, false);
        (uint256 o2, uint256 r2, uint256 h2) = BPC.atBar(q[0], q[1], q[2], q[3], bar);
        assertEq(o2, o, "atBar promises another output than the quote at this bar");
        assertEq(r2, r, "atBar ranks another output than the quote at this bar");
        assertEq(h2, h, "atBar has another ceiling than the quote at this bar");
    }

    /// The stop half against the book, not against `BPC.v4Stop` (the same answer, projected):
    /// the manager's own swap of `amt`, limited at the price the walk says it stopped at, spends
    /// what the walk says it spent and pays what it ranked. No stop, no spend. The fee is the
    /// drawn one (these books charge no protocol fee).
    function _stopIsTheBooks(QuoteCtx memory c, uint256 amt) internal view {
        (uint256 sr, uint256 u, uint160 st, uint24 f, , , , ) = BPC.v4StopQuote(c, amt);
        if (amt != 0) assertEq(f, c.fee, "the walk charged another fee than the book's");
        if (st == 0) {
            assertEq(u, 0, "a walk with no stop reports a spend");
            return;
        }
        // The singleton takes amounts it can settle in int128; above that the swap is not asked.
        if (amt > type(uint128).max) return;
        bytes32 pid = BPC.computeV4PoolId(t0, t1, c.fee, c.tickSpacing, address(0));
        (uint256 used, uint256 paid, uint160 spEnd, , ) = mgr.specSwap(pid, amt, f, c.tickSpacing, c.zeroForOne, st);
        assertEq(spEnd, st, "precondition: the book's swap did not reach the walk's stop");
        assertEq(u, used, "the walk's stop spent another input than the book's swap to that price");
        assertEq(sr, paid, "the walk's stop ranks another output than the book's swap to that price");
    }

    /// The identity on one context and one amount, at every bar of the list. Returns the walk.
    function _holds(QuoteCtx memory c, uint256 amt, uint256 drawn) internal view returns (uint256[4] memory q) {
        (, , , , uint256 out, uint256 rank, uint256 hi, uint256 cp) = BPC.v4StopQuote(c, amt);
        assertTrue(cp == 0 || rank <= cp, "the ranking passes the ceiling at the promise's end");
        q = [out, rank, hi, cp];
        uint256[11] memory bars = [0, 1, cp == 0 ? 0 : cp - 1, cp, cp == MAX ? MAX : cp + 1, out, rank, hi, drawn, MAX - 1, MAX];
        for (uint256 i; i < bars.length; ++i) _at(c, amt, q, bars[i]);
        _stopIsTheBooks(c, amt);
    }

    function testFuzz_IBar_EveryBookEveryAmountEveryBar(uint256 w, uint256 drawn) public {
        uint256 dust = [uint256(0), 3, 17, 40, 300][(w >> 24) % 5];
        QuoteCtx memory c = _book(w, dust, (w >> 32) % 4 == 0);
        uint256 amt = (w >> 48) % 16 == 0 ? [uint256(0), 1, type(uint128).max, MAX][(w >> 52) % 4] : (1 + (w >> 56) % 9) * 10 ** ((w >> 64) % 40);
        _holds(c, amt, drawn);
        _flip(c);
        _holds(c, amt, drawn);
        c.hooks = HOOK;
        (uint256 sr, uint256 u, uint160 st, , uint256 out, uint256 rank, uint256 hi, uint256 cp) = BPC.v4StopQuote(c, amt);
        assertEq(sr | u | st | out | rank | hi | cp, 0, "a hooked key answers: no walk models its hook");
    }

    /// Regime 1: the walk ends before the promise does. No bar moves its quote.
    function test_IBar_EndsBeforeThePromise_NoCheckpoint() public {
        // 1e12 against 1e19 of liquidity at the price: the first stretch takes it all.
        uint256[4] memory q = _holds(_book(0, 3, false), 1e12, 7);
        assertGt(q[0], 0, "precondition: the book quotes nothing");
        assertEq(q[3], 0, "precondition: this walk reached the promise's end");
        assertEq(q[1], q[0], "a walk that ended inside the promise ranks above it");
    }

    /// Regime 2: the walk passes the promise's end and finishes. The bar cuts it back exactly
    /// from `cp` on, and not one wei under it.
    function test_IBar_PassesThePromise_TheBarCutsFromCpOn() public {
        QuoteCtx memory c = _book(0, 40, false);
        uint256[4] memory q = _holds(c, 1e24, 7);
        assertGt(q[3], 0, "precondition: this walk did not reach the promise's end");
        assertGt(q[1], q[0], "precondition: nothing was walked past the promise");
        (, , uint256 under, ) = BPC.universalQuoteRank(c, 1e24, q[3] - 1, false);
        (, , uint256 at, uint256 hiAt) = BPC.universalQuoteRank(c, 1e24, q[3], false);
        assertEq(under, q[1], "a bar one under cp cut the ranking");
        assertEq(at, q[0], "a bar at cp did not cut the ranking back to the promise");
        assertEq(hiAt, q[3], "a walk cut at the bar does not answer cp as its ceiling");
    }

    /// Regime 3: the deep limit cuts the walk (`hi > rank`), and at the highest bar the
    /// ceiling is the settlement bound, not cp.
    function test_IBar_CutAtTheDeepLimit_AndTheHighestBar() public {
        QuoteCtx memory c = _book(0, 300, false);
        uint256[4] memory q = _holds(c, 1e27, 7);
        assertGt(q[2], q[1], "precondition: the deep limit does not cut this walk");
        (, , uint160 st, , , , , ) = BPC.v4StopQuote(c, 1e27);
        assertGt(st, 0, "precondition: this walk has no stop, the book's swap was not asked");
        _stopIsTheBooks(c, 1e27);
        (, , , uint256 hiMax) = BPC.universalQuoteRank(c, 1e27, MAX, false);
        assertEq(hiMax, type(uint128).max, "the highest bar's ceiling is not the settlement bound");
        assertTrue(q[3] != hiMax, "precondition: cp is the settlement bound, the row cannot tell them apart");
        _flip(c);
        (, , st, , , , , ) = BPC.v4StopQuote(c, 1e27);
        assertGt(st, 0, "precondition: the oneForZero walk has no stop, the book's swap was not asked");
        _stopIsTheBooks(c, 1e27);
    }

    /// The lemma to the last wei. `first` is the least amount whose walk passes the promise's end
    /// (found, not chosen); the 256 amounts from it leave 1, 2, 3... wei past the promise, against
    /// a stretch that moves no price for them: the ranking sits one wei under the ceiling whenever
    /// the fee leaves no fraction, and never over it.
    function _lastWei(QuoteCtx memory c) internal view {
        uint256 none = 1;
        uint256 first = 1e24;
        assertEq(_cp(c, none), 0, "precondition: one wei passes the promise's end");
        assertGt(_cp(c, first), 0, "precondition: 1e24 does not pass the promise's end");
        while (first - none > 1) {
            uint256 mid = (none + first) / 2;
            if (_cp(c, mid) == 0) none = mid; else first = mid;
        }
        uint256 tight;
        for (uint256 k; k < 256; ++k) {
            (, , , , , uint256 rank, , uint256 cp) = BPC.v4StopQuote(c, first + k);
            assertGt(cp, 0, "precondition: an amount of the row ends before the promise does");
            assertLe(rank, cp, "the ranking passes the ceiling at the promise's end");
            if (cp - rank <= 1) ++tight;
        }
        assertGt(tight, 0, "precondition: no walk of the row ranks one wei under its ceiling");
    }

    function _cp(QuoteCtx memory c, uint256 amt) internal view returns (uint256 cp) {
        (, , , , , , , cp) = BPC.v4StopQuote(c, amt);
    }

    function test_IBar_RankNeverPassesCp_ToTheLastWei_ZeroForOne() public {
        _lastWei(_book(3, 17, false));
    }

    function test_IBar_RankNeverPassesCp_ToTheLastWei_OneForZero() public {
        QuoteCtx memory c = _book(3, 17, false);
        _flip(c);
        _lastWei(c);
    }

    /// The seam: a book with no liquidity at its price quotes zeros at every bar, and its walk
    /// still stops where `v4Stop` says. Two questions, one walk.
    function test_IBar_NoLiquidityAtThePrice_QuotesZerosButStops() public {
        QuoteCtx memory c = _book(0, 300, true);
        uint256[4] memory q = _holds(c, 1e27, 7);
        assertEq(q[0] | q[1] | q[2] | q[3], 0, "a book with no liquidity at its price quotes");
        (uint256 sr, , uint160 st, ) = BPC.v4Stop(c, 1e27);
        assertGt(sr, 0, "precondition: the walk past the gap found nothing");
        assertGt(st, 0, "precondition: the walk past the gap was not cut");
        _stopIsTheBooks(c, 1e27);
        _flip(c);
        (sr, , st, ) = BPC.v4Stop(c, 1e27);
        assertGt(sr, 0, "precondition: the oneForZero walk past the gap found nothing");
        assertGt(st, 0, "precondition: the oneForZero walk past the gap was not cut");
        _stopIsTheBooks(c, 1e27);
    }
}

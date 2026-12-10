// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

// F-c50-1, measured. A price-limited V4 leg fills window by window (`BPC.v4Window`): each window
// stops V4_WALK_DEEP_STEPS spacings past the pool's TICK. The deep walk (`BPC.v4StopQuote`) takes
// V4_WALK_DEEP_STEPS STEPS from the pool's PRICE. The two are not the same length: this file
// counts the steps of the book's own swap over a window (the loop of v4-core's Pool.swap, one
// step per stretch) and the initialized ticks it crosses, and asks the walk, at the state a
// window leaves, for the book's own swap to the walk's stop.
//
// Measured (red at 3d206b4 when written as the natspec of `v4Window` reads, "one window crosses
// at most V4_WALK_DEEP_STEPS stretches": "steps of the second window: 257 > 256"):
//   - going down, spacing 1, every tick initialized: a window is 257 steps and 257 crossings,
//     the first one and every later one; the walk's stop is one tick short of the window's;
//   - going up, spacing 1: 256 steps, 256 crossings, the walk's stop is the window's;
//   - spacing 10, the pool's tick off the spacing: 257 steps and 256 crossings, both ways.
// So a window is at most V4_WALK_DEEP_STEPS + 1 steps of the pool's swap. The walk stays the
// book's own swap to its stop at the state a window leaves (input and output to the wei), and
// the leg (`BPC.v4Fill`) is its windows. Nothing in src reads a window as 256 steps.
//
// The count is taken in the test only: `CountingBook` runs the mock's own `_step` in the mock's
// own loop and returns how many times it ran; the crossings are counted from the bitmap between
// the tick before and the tick after, with no reference to the loop.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC, QuoteCtx} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";

contract CountingBook is MockV4WindowManager {
    /// @notice `specSwap`, loop for loop, returning how many steps it took.
    function stepsOf(bytes32 pid, uint256 amt, uint24 fee, int24 ts, bool zfo, uint160 limit)
        external view returns (uint256 n, uint256 used, uint256 out, uint160 spEnd)
    {
        Walk memory w;
        (w.sp, w.tick) = slot0(pid);
        w.L = liquidity(pid);
        w.rem = amt;
        w.c = int256(w.tick) / int256(ts);
        if (w.tick < 0 && int256(w.tick) % int256(ts) != 0) w.c--;
        if (!zfo) w.c++;
        while (n < SCAN && w.rem > 0 && w.sp != limit) {
            ++n;
            if (_step(w, pid, fee, ts, zfo, limit)) break;
        }
        return (n, w.used, w.out, w.sp);
    }

    /// @notice The initialized ticks k with lo < k <= hi.
    function initIn(bytes32 pid, int24 ts, int24 lo, int24 hi) external view returns (uint256 n) {
        for (int256 k = int256(lo) + 1; k <= hi; ++k) {
            if (k % ts == 0 && _isInit(pid, k / ts)) ++n;
        }
    }

    /// @notice The tick of a price, and whether the price is exactly that tick's.
    function tickOf(uint160 sp) external pure returns (int24 t, bool exact) {
        t = _tickAt(sp, -20_000, 20_000);
        exact = sqrtAt(t) == sp;
    }
}

/// The bench: the book, one window filled by hand and counted, the walk asked at a state.
abstract contract V4WindowBench is Test {
    CountingBook book;
    address t0;
    address t1;
    uint24 constant FEE = 3000;
    uint256 constant AMT = 1e24;          // far more than any window here takes
    int24 constant EDGE = 560;            // spacings of book either side of tick 0
    uint256 constant DEEP = BPC.V4_WALK_DEEP_STEPS;

    struct Win { uint160 stop; uint256 steps; uint256 crossed; uint256 used; uint256 out; int24 tickA; int24 tickB; }

    function setUp() public {
        book = new CountingBook();
        address a = address(new MockERC20("A", "A"));
        address b = address(new MockERC20("B", "B"));
        (t0, t1) = a < b ? (a, b) : (b, a);
    }

    /// Every spacing multiple in [-EDGE, EDGE] spacings initialized, the liquidity changing at
    /// each one; the price half way up tick `tick0`.
    function _book(int24 ts, int24 tick0) internal returns (bytes32 pid) {
        pid = BPC.computeV4PoolId(t0, t1, FEE, ts, address(0));
        uint160 a = BPC.sqrtPriceAtTick(tick0);
        uint160 b = BPC.sqrtPriceAtTick(tick0 + 1);
        book.initialize(pid, a + (b - a) / 2, tick0, FEE);
        for (int24 k = -EDGE; k < EDGE; ++k) {
            uint256 m = 1 + (uint256(int256(k + EDGE)) % 3);
            book.addPosition(pid, k * ts, (k + 1) * ts, ts, uint128(1e18 * m));
        }
    }

    function _ctx(bytes32 pid, int24 ts, bool zfo) internal view returns (QuoteCtx memory c) {
        c = QuoteCtx({
            kind: BPC.KIND_V4, pool: address(uint160(uint256(pid))), zeroForOne: zfo, fee: FEE,
            tickSpacing: ts, stable: false, tokenIn: zfo ? t0 : t1, tokenOther: zfo ? t1 : t0, hooks: address(0),
            v4Manager: address(book), hub: address(0), decIn1: 18, decOther1: 18
        });
    }

    /// One swap of the book to `limit`, as `BPC._v4Swap` asks it.
    function _swap(int24 ts, bool zfo, uint160 limit) internal returns (uint256 used, uint256 out) {
        int256 bd = book.swap(
            MockV4WindowManager.V4PoolKey(t0, t1, FEE, ts, address(0)),
            MockV4WindowManager.SwapParams(zfo, -int256(AMT), limit), "");
        int256 d0 = int256(int128(bd >> 128));
        int256 d1 = int256(int128(bd));
        (used, out) = zfo ? (uint256(-d0), uint256(d1)) : (uint256(-d1), uint256(d0));
    }

    /// The next window of a leg limited at `lim`, filled by hand: the stop `BPC.v4Window` gives,
    /// the steps the book's swap takes to it and the initialized ticks it crosses.
    function _window(bytes32 pid, int24 ts, bool zfo, int24 lim) internal returns (Win memory w) {
        (w.stop, , ) = BPC.v4Window(address(book), pid, FEE, ts, zfo, lim);
        assertTrue(w.stop != 0, "precondition: the window is empty");
        (, w.tickA) = book.slot0(pid);
        uint160 e;
        (w.steps, w.used, w.out, e) = book.stepsOf(pid, AMT, FEE, ts, zfo, w.stop);
        assertEq(e, w.stop, "precondition: the window's swap stopped short of the window's stop");
        (uint256 u, uint256 o) = _swap(ts, zfo, w.stop);
        assertEq(u, w.used, "instrument: the counted loop spent another input than the book's swap");
        assertEq(o, w.out, "instrument: the counted loop paid another output than the book's swap");
        uint160 sp;
        (sp, w.tickB) = book.slot0(pid);
        assertEq(sp, w.stop, "precondition: the book is not at the window's stop");
        w.crossed = zfo ? book.initIn(pid, ts, w.tickB, w.tickA) : book.initIn(pid, ts, w.tickA, w.tickB);
    }

    /// The deep walk asked at the book's state now is the book's own swap to the walk's stop
    /// (input spent, output paid). Returns the stop's tick and the steps the book takes to it.
    function _walkIsTheBooks(bytes32 pid, int24 ts, bool zfo) internal view returns (int24 stopTick, uint256 steps) {
        (uint256 rank, uint256 u, uint160 st, uint24 f, , , , ) = BPC.v4StopQuote(_ctx(pid, ts, zfo), AMT);
        assertTrue(st != 0, "precondition: the walk did not stop short of the input");
        assertEq(f, FEE, "the walk charged another fee than the book's");
        (uint256 n, uint256 used, uint256 paid, uint160 e) = book.stepsOf(pid, AMT, f, ts, zfo, st);
        assertEq(e, st, "precondition: the book's swap did not reach the walk's stop");
        assertEq(u, used, "the walk's stop spent another input than the book's swap to that price");
        assertEq(rank, paid, "the walk's stop ranks another output than the book's swap to that price");
        bool exact;
        (stopTick, exact) = book.tickOf(st);
        assertTrue(exact, "the walk's stop is not the price of a tick");
        steps = n;
    }

    function _tick(uint160 sp) internal view returns (int24 t) {
        bool exact;
        (t, exact) = book.tickOf(sp);
        assertTrue(exact, "a window's stop is not the price of a tick");
    }

}

contract V4WindowStretchesTest is V4WindowBench {
    // ── going down, spacing 1, every tick initialized ───────────────────────

    /// The first window lands exactly on the price of tick -256 and leaves the tick one under.
    function _firstDown(bytes32 pid) internal returns (Win memory w1) {
        w1 = _window(pid, 1, true, -540);
        assertEq(_tick(w1.stop), -256, "the first window does not stop at the price of tick -256");
        assertEq(w1.tickB, -257, "landing on a tick's price going down leaves the tick one under");
    }

    function test_GoingDown_FirstWindow_Steps() public {
        bytes32 pid = _book(1, 0);
        Win memory w1 = _firstDown(pid);
        assertEq(w1.steps, DEEP + 1, "steps of the first window");
    }

    function test_GoingDown_FirstWindow_Crossed() public {
        bytes32 pid = _book(1, 0);
        Win memory w1 = _firstDown(pid);
        assertEq(w1.crossed, DEEP + 1, "ticks crossed by the first window");
    }

    function test_GoingDown_SecondWindow_Steps() public {
        bytes32 pid = _book(1, 0);
        _firstDown(pid);
        Win memory w2 = _window(pid, 1, true, -540);
        assertEq(w2.steps, DEEP + 1, "steps of the second window");
    }

    function test_GoingDown_SecondWindow_Crossed() public {
        bytes32 pid = _book(1, 0);
        _firstDown(pid);
        Win memory w2 = _window(pid, 1, true, -540);
        assertEq(w2.crossed, DEEP + 1, "ticks crossed by the second window");
    }

    /// At the state the first window leaves, the walk is the book's swap to the walk's stop.
    function test_GoingDown_WalkAfterAnExactLanding_IsTheBooksSwap() public {
        bytes32 pid = _book(1, 0);
        _firstDown(pid);
        (, uint256 n) = _walkIsTheBooks(pid, 1, true);
        assertEq(n, DEEP, "the walk's stop is not V4_WALK_DEEP_STEPS steps of the book");
    }

    function test_GoingDown_WalkStopsOneTickShortOfTheSecondWindow() public {
        bytes32 pid = _book(1, 0);
        _firstDown(pid);
        (int24 walkTick, ) = _walkIsTheBooks(pid, 1, true);
        Win memory w2 = _window(pid, 1, true, -540);
        assertEq(walkTick, _tick(w2.stop) + 1, "going down the walk does not stop one tick short of the window");
    }

    /// The walk asked at the plan's state (the price inside tick 0) against the first window.
    function test_GoingDown_WalkStopsOneTickShortOfTheFirstWindow() public {
        bytes32 pid = _book(1, 0);
        (int24 walkTick, uint256 n) = _walkIsTheBooks(pid, 1, true);
        assertEq(n, DEEP, "the walk's stop is not V4_WALK_DEEP_STEPS steps of the book");
        Win memory w1 = _firstDown(pid);
        assertEq(walkTick, _tick(w1.stop) + 1, "going down the walk does not stop one tick short of the window");
    }

    /// The leg itself (`BPC.v4Fill`, limited at tick -513) is the two windows filled by hand.
    function test_GoingDown_TheLegOfTwoWindows_IsTheTwoByHand() public {
        bytes32 pid = _book(1, 0);
        uint256 id = vm.snapshotState();
        Win memory w1 = _window(pid, 1, true, -513);
        Win memory w2 = _window(pid, 1, true, -513);
        assertEq(_tick(w2.stop), -513, "the second window does not stop at the limit");
        vm.revertToState(id);
        bytes memory data = abi.encode(
            t0, t1, FEE, int24(1), address(0), true, AMT, bytes(""),
            (uint256(1) << 255) | uint256(uint24(int24(-513))), uint256(0), AMT);
        (, , uint256 owe, uint256 recv) = BPC.v4Fill(address(book), data);
        assertEq(book.swapCount(), 2, "the leg is not two windows");
        assertEq(owe, w1.used + w2.used, "the leg owes another input than its two windows by hand");
        assertEq(recv, w1.out + w2.out, "the leg receives another output than its two windows by hand");
        (uint160 sp, int24 tick) = book.slot0(pid);
        assertEq(sp, w2.stop, "the leg does not end at the second window's stop");
        assertEq(tick, -514, "the leg does not leave the tick one under its limit");
    }

    // ── going up, spacing 1 ─────────────────────────────────────────────────

    function test_GoingUp_SecondWindow_StepsAndCrossed() public {
        bytes32 pid = _book(1, 0);
        Win memory w1 = _window(pid, 1, false, 540);
        assertEq(_tick(w1.stop), 256, "the first window does not stop at the price of tick 256");
        assertEq(w1.tickB, 256, "landing on a tick's price going up leaves that tick");
        (int24 walkTick, uint256 n) = _walkIsTheBooks(pid, 1, false);
        assertEq(n, DEEP, "the walk's stop is not V4_WALK_DEEP_STEPS steps of the book");
        Win memory w2 = _window(pid, 1, false, 540);
        assertEq(w1.steps, DEEP, "steps of the first window");
        assertEq(w2.steps, DEEP, "steps of the second window");
        assertEq(w2.crossed, DEEP, "ticks crossed by the second window");
        assertEq(walkTick, _tick(w2.stop), "tick of the walk's stop, tick of the window's stop");
    }

    // ── spacing 10, the pool's tick off the spacing ─────────────────────────

    function test_Spacing10_GoingDown_FirstWindow_Steps() public {
        bytes32 pid = _book(10, 3);
        Win memory w1 = _window(pid, 10, true, -5400);
        assertEq(w1.steps, DEEP + 1, "steps of the first window");
    }

    function test_Spacing10_GoingDown_FirstWindow_Crossed() public {
        bytes32 pid = _book(10, 3);
        Win memory w1 = _window(pid, 10, true, -5400);
        assertEq(w1.crossed, DEEP, "ticks crossed by the first window");
    }

    function test_Spacing10_GoingUp_FirstWindow_Steps() public {
        bytes32 pid = _book(10, 3);
        Win memory w1 = _window(pid, 10, false, 5400);
        assertEq(w1.steps, DEEP + 1, "steps of the first window");
    }

    function test_Spacing10_GoingUp_FirstWindow_Crossed() public {
        bytes32 pid = _book(10, 3);
        Win memory w1 = _window(pid, 10, false, 5400);
        assertEq(w1.crossed, DEEP, "ticks crossed by the first window");
    }
}

// The bound asked blind over the family (c52). For every spacing, initial tick, direction, place
// of the price in its tick, density of the book and limit:
//   P1  steps of the book's swap over one window  <= V4_WALK_DEEP_STEPS + 1
//   P2  initialized ticks one window crosses      <= V4_WALK_DEEP_STEPS + 1
// and, for a book with every spacing multiple initialized and the limit out of reach, the count
// itself (P3): a step ends on a spacing multiple or on the stop, and the half-open tick interval
// of V4_WALK_DEEP_STEPS spacings holds exactly V4_WALK_DEEP_STEPS multiples, so
//   steps   == V4_WALK_DEEP_STEPS + (going down || the tick is off the spacing ? 1 : 0)
//   crossed == V4_WALK_DEEP_STEPS + (going down && the tick is on the spacing ? 1 : 0)
// (going down from a price that is an initialized tick's own, the first step is that tick's
// crossing, of zero length: v4-core's loop takes it, and so does the book). Seeds and runs were
// written down before the first run; 64 runs a test, each building a book of up to 1120 positions.
contract V4WindowBoundFuzzTest is V4WindowBench {
    int24 constant FAR = EDGE - 5;        // spacings: a limit two windows from any start never reach

    function _ts(uint256 s) internal pure returns (int24) { return int24(int256(bound(s, 1, 200))); }

    function _tick0(int256 s, int24 ts) internal pure returns (int24) {
        return int24(bound(s, -40 * int256(ts), 40 * int256(ts)));
    }

    /// The price `pos` quarters up tick `tick0`: 0 is the tick's own price.
    function _priceIn(int24 tick0, uint256 pos) internal pure returns (uint160) {
        uint160 a = BPC.sqrtPriceAtTick(tick0);
        uint160 b = BPC.sqrtPriceAtTick(tick0 + 1);
        return a + uint160((uint256(b - a) * pos) / 4);
    }

    /// A book over [-EDGE, EDGE) spacings of positions `gap` spacings wide laid end to end (an
    /// initialized tick every `gap` spacings, the liquidity changing at each), the price `sp`.
    function _bookAt(int24 ts, int24 tick0, uint160 sp, int24 gap) internal returns (bytes32 pid) {
        pid = BPC.computeV4PoolId(t0, t1, FEE, ts, address(0));
        book.initialize(pid, sp, tick0, FEE);
        for (int24 k = -EDGE; k < EDGE; k += gap) {
            int24 hi = k + gap > EDGE ? EDGE : k + gap;
            uint256 m = 1 + (uint256(int256((k + EDGE) / gap)) % 3);
            book.addPosition(pid, k * ts, hi * ts, ts, uint128(1e18 * m));
        }
    }

    function _bound(Win memory w) internal pure {
        assertLe(w.steps, DEEP + 1, "P1: a window is more than V4_WALK_DEEP_STEPS + 1 steps of the book's swap");
        assertLe(w.crossed, DEEP + 1, "P2: a window crosses more than V4_WALK_DEEP_STEPS + 1 initialized ticks");
    }

    /// One window of a full book, the limit out of reach: the bound, then the count itself.
    function _exact(bytes32 pid, int24 ts, bool zfo) internal {
        Win memory w = _window(pid, ts, zfo, zfo ? -FAR * ts : FAR * ts);
        _bound(w);
        bool off = int256(w.tickA) % int256(ts) != 0;
        assertEq(w.steps, DEEP + ((zfo || off) ? 1 : 0), "P3: steps of a window of a full book");
        assertEq(w.crossed, DEEP + ((zfo && !off) ? 1 : 0), "P3: ticks crossed by a window of a full book");
    }

    /// What the windows so far owe the book, paid as the Router pays it (sync, transfer, settle):
    /// the book holds one currency of debt at a time and a turn owes the other one. The pool's
    /// price, tick and liquidity are not touched.
    function _settle() internal {
        address cur = book.pendingCur();
        book.sync(cur);
        MockERC20(cur).mint(address(book), book.pendingOwe());
        book.settle();
    }

    /// forge-config: default.fuzz.runs = 64
    /// forge-config: release.fuzz.runs = 64
    function testFuzz_FullBook_TwoWindows_AreTheCountOfTheirSpacingMultiples(
        uint256 tsSeed, int256 tickSeed, uint256 posSeed, bool zfo, bool turn
    ) public {
        int24 ts = _ts(tsSeed);
        int24 tick0 = _tick0(tickSeed, ts);
        bytes32 pid = _bookAt(ts, tick0, _priceIn(tick0, bound(posSeed, 0, 3)), 1);
        _exact(pid, ts, zfo);
        _settle();
        _exact(pid, ts, turn ? !zfo : zfo);
    }

    /// The pool just initialized at the price of a tick (price == sqrtPriceAtTick(tick)), the
    /// tick on the spacing (`onSpacing`) or wherever it falls.
    /// forge-config: default.fuzz.runs = 64
    /// forge-config: release.fuzz.runs = 64
    function testFuzz_JustInitializedAtATicksPrice_TwoWindows_AreTheCount(
        uint256 tsSeed, int256 tickSeed, bool onSpacing, bool zfo, bool turn
    ) public {
        int24 ts = _ts(tsSeed);
        int24 tick0 = onSpacing ? int24(bound(tickSeed, -40, 40)) * ts : _tick0(tickSeed, ts);
        bytes32 pid = _bookAt(ts, tick0, BPC.sqrtPriceAtTick(tick0), 1);
        (uint160 sp, int24 tick) = book.slot0(pid);
        assertTrue(sp == BPC.sqrtPriceAtTick(tick) && tick == tick0, "precondition: the pool is not at its tick's price");
        _exact(pid, ts, zfo);
        _settle();
        _exact(pid, ts, turn ? !zfo : zfo);
    }

    /// Any density of book (an initialized tick every 1..300 spacings), any limit 1..515 spacings
    /// of ticks away: every window of the leg, to its end, keeps the bound.
    /// forge-config: default.fuzz.runs = 64
    /// forge-config: release.fuzz.runs = 64
    function testFuzz_AnyBookAnyLimit_EveryWindowKeepsTheBound(
        uint256 tsSeed, int256 tickSeed, uint256 mix, uint256 limSeed, bool zfo
    ) public {
        int24 ts = _ts(tsSeed);
        int24 tick0 = _tick0(tickSeed, ts);
        bytes32 pid = _bookAt(ts, tick0, _priceIn(tick0, mix % 4), int24(int256(1 + (mix >> 8) % 300)));
        int24 d = int24(int256(bound(limSeed, 1, 515 * uint256(int256(ts)))));
        uint256 n = _legKeepsTheBound(pid, ts, zfo, zfo ? tick0 - d : tick0 + d);
        assertGt(n, 0, "precondition: no window ran");
        assertLt(n, 4, "precondition: the leg did not end in three windows");
    }

    function _legKeepsTheBound(bytes32 pid, int24 ts, bool zfo, int24 lim) internal returns (uint256 n) {
        for (; n < 4; ++n) {
            (uint160 st, , ) = BPC.v4Window(address(book), pid, FEE, ts, zfo, lim);
            if (st == 0) break;
            _bound(_window(pid, ts, zfo, lim));
        }
    }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// I-V4-REACH, blind. No V4 leg moves a pool's price further from where it finds it than the
// deepest walk can have read (V4_WALK_DEEP_STEPS bitmap words of 256 spacings), whatever a third
// party did to the book between the plan and the fill. The scenes of
// test/V4TailLimitedLeg.t.sol pin it at spacing 1 with no hook; here the cell is drawn:
//
//   spacing {1, 10, 60, 200} x hook {none, a key coordinate} x both directions
//   x the book after the plan {emptied, emptied but for one dust position over the whole range,
//     real near the price and real far from it} x {the book alone, the book beside a V2 rival}
//   x the third party's push, in ticks: 0, 1, R - 1, R, R + 1, the last tick, and two drawn.
//
// For every case, counted apart:
//   P1p  the price after the order is not past the price of (tick before -+ the reach): the
//        reach is a bound on the PRICE
//   P1   |tick after the order - tick before it| <= the reach, and one more going down: a swap
//        that ends on a tick going down leaves slot0's index one under it (the line's `P1` is
//        the count without the one more; the claim is `P1x`)
//   P2   the Router and the Hub hold neither token
//   P3   the exact door's dry run, asked in the same state, answers what the order settles when
//        the order carries the route the door hands back; an order the Router refuses settles 0,
//        and the dry run answers 0 (I-SPOKE). `qa` on the line says the door answered at all.
//        The door's answer is the pair (route, amount): it re-attests every leg. The plan's own
//        route, kept from before the third party moved the book, still carries the plan's
//        attestations, and the Router refuses it with RouterE(5) whatever the door answers:
//        134 of this sweep's 768 cases while the order carried the plan's route (30f8d0e).
//   S    P1, P1p and P2 speak of an order that settled: a refused order moves no tick, leaves
//        nothing behind, and passes the three unasked. Each cell prints an `S` line, the orders
//        settled and the orders settled and paid (q > 0) of its 8 over the book alone and of
//        its 8 beside the rival, and asks for one paid order in each half. One half is empty by
//        construction and is asked to be: the emptied book alone (`_notVacuous`).
//        Red on b7f6e5f (no half declared empty): the 2 emptied-book cells of spacing 1 with no
//        hook, 0 of 8 orders settled over the book alone.
// Red on c68f2dc: P3, 8 of the 16 cases of the first cell (an exact leg alone over a book
// emptied after the plan: the order refused, the dry run 94962383630398235, the route's own
// claim), measured with the order carrying the route the door hands back (this file over
// c68f2dc; 3 of 16 over the dust book and 2 of 16 over the real one, same spacing, hook and
// direction). Green since 8f57d00 (I-SPOKE).
// The reach is 256 * 256 * spacing for an exact leg and 256 * (256 * spacing + 1) for a
// price-limited one. The mock manager never calls a hook: a hook here is a coordinate of the key.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixQuoter} from "../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Route, Leg} from "../src/BlazePhoenixCore.sol";
import {MockV2Pair} from "./mocks/MockV2Pair.sol";
import {PathologicalERC20} from "./mocks/PathologicalERC20.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";

contract V4ReachBlindTest is Test {
    uint256 constant Q96 = 0x1000000000000000000000000;
    int24 constant MIN_TICK = -887_272;
    int24 constant MAX_TICK = 887_272;
    uint256 constant X = 1e17;
    /// The sweep's seed when REACH_SEED is not set: the one drawn from the clock for the first run.
    uint256 constant SEED = 1796810394201141305;

    struct Cell { uint256 si; bool hooked; bool z; uint256 book; bool rival; int24 push; uint256 salt; }
    struct Out {
        uint256 kind; bool ok; int24 tA; int24 tB; uint256 reach; uint256 got; uint256 q;
        bool p1; bool p1x; bool p1p; bool p2; bool p3; bool qa;
    }

    MockV4WindowManager mgr;
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    BlazePhoenixRouter router;
    BlazePhoenixQuoter quoter;
    address user = address(0xB0B);

    address tIn;
    address tOut;
    address x0;
    address x1;
    bool zfo;
    uint160 sp0;
    bytes32 pid;
    int24 s;
    address hk;
    int24[] ticks;

    function setUp() public {
        mgr = new MockV4WindowManager();
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(mgr));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        quoter = new BlazePhoenixQuoter(address(hub), address(solver));
        router = new BlazePhoenixRouter(address(hub), address(solver), address(this), address(0xFEE1), address(0xFEE2));
        hub.setRoles(address(router), address(solver), address(quoter));
    }

    function _sp(uint256 si) internal pure returns (int24) {
        return si == 0 ? int24(1) : si == 1 ? int24(10) : si == 2 ? int24(60) : int24(200);
    }

    function _cfg(bool wantZfo) internal {
        PathologicalERC20 o = new PathologicalERC20("OUT", "OUT", 18);
        PathologicalERC20 i;
        for (uint256 k; ; ++k) {
            require(k < 64, "token order");
            i = new PathologicalERC20("IN", "IN", 18);
            if ((address(i) < address(o)) == wantZfo) break;
        }
        (tIn, tOut, zfo) = (address(i), address(o), wantZfo);
        (x0, x1) = zfo ? (tIn, tOut) : (tOut, tIn);
        sp0 = BPC.sqrtPriceAtTick(0);
        i.mint(address(mgr), 1e30);
        o.mint(address(mgr), 1e30);
        i.mint(user, 1e30);
        vm.prank(user);
        i.approve(address(router), type(uint256).max);
    }

    function _book(uint256 si, bool hooked) internal {
        s = _sp(si);
        hk = hooked ? address(uint160(0xB00C) << 16) : address(0);
        pid = BPC.computeV4PoolId(x0, x1, 100, s, hk);
        mgr.initialize(pid, sp0, 0, 100);
    }

    function _pos(int24 lo, int24 hi, uint128 l) internal {
        mgr.addPosition(pid, lo, hi, s, l);
        ticks.push(lo);
        ticks.push(hi);
    }

    /// Every position the bench added, taken out: the liquidity, the ticks and their bitmap words.
    function _wipe() internal {
        uint256 base = uint256(keccak256(abi.encode(pid, uint256(6))));
        mgr.setSlot(bytes32(base + 3), bytes32(0));
        for (uint256 i; i < ticks.length; ++i) {
            int24 t = ticks[i];
            mgr.setSlot(keccak256(abi.encode(int256(t), bytes32(base + 4))), bytes32(0));
            mgr.setSlot(keccak256(abi.encode(int256((t / s) >> 8), bytes32(base + 5))), bytes32(0));
        }
    }

    /// A V2 pair 5 units deep at the market price, the side the user buys 300 bps short.
    function _rival() internal {
        uint256 r0 = 5e18;
        uint256 r1 = 5e18;
        if (zfo) r1 = r1 * 9700 / 10000;
        else r0 = r0 * 9700 / 10000;
        MockV2Pair p = new MockV2Pair(x0, x1);
        PathologicalERC20(x0).mint(address(p), r0);
        PathologicalERC20(x1).mint(address(p), r1);
        p.setReserves(uint112(r0), uint112(r1));
        hub.seedPool(address(p), BPC.KIND_V2, 30, address(0), x0, x1);
    }

    /// 0: the plan has no V4 leg; 1: an exact one; 2: a price-limited one.
    function _kind(Route memory r) internal pure returns (uint256 k) {
        for (uint256 h; h < r.hops.length; ++h) {
            for (uint256 j; j < r.hops[h].legs.length; ++j) {
                Leg memory l = r.hops[h].legs[j];
                if (l.kind != BPC.KIND_V4) continue;
                if ((uint256(l.auxId) >> 184) & 1 != 0) return 2;
                k = 1;
            }
        }
    }

    function _held() internal view returns (bool) {
        return PathologicalERC20(tIn).balanceOf(address(router)) == 0
            && PathologicalERC20(tOut).balanceOf(address(router)) == 0
            && PathologicalERC20(tIn).balanceOf(address(hub)) == 0
            && PathologicalERC20(tOut).balanceOf(address(hub)) == 0;
    }

    function runCase(Cell memory c) internal returns (Out memory o) {
        _cfg(c.z);
        _book(c.si, c.hooked);
        if (c.book == 2) {
            _pos(-600, 600, 2e18);
            int24 d = int24(int256(600 * (2 + c.salt % 1476)));
            if (zfo) _pos(-d - 600, -d, 2e18);
            else _pos(d, d + 600, 2e18);
        } else {
            _pos(-19800, 19800, 2e18);
        }
        if (c.rival) {
            _rival();
            int24 f = zfo ? -300 * s : int24(0);
            for (int24 i; i < 300; ++i) _pos(f + i * s, f + (i + 1) * s, 1);
        }
        hub.addV4(x0, x1, 100, s, hk);
        Route memory r = solver.findBestRoutePlan(tIn, tOut, X).best;
        o.kind = _kind(r);
        o.reach = o.kind == 2 ? 256 * (256 * uint256(uint24(s)) + 1) : 65536 * uint256(uint24(s));
        if (c.book != 2) {
            _wipe();
            if (c.book == 1) {
                int24 al = MAX_TICK / s * s;
                uint256 e = c.salt % 3;
                mgr.addPosition(pid, -al, al, s, e == 0 ? uint128(1) : e == 1 ? uint128(1e3) : uint128(1e9));
            }
        }
        if (c.push != 0) {
            mgr.swap(MockV4WindowManager.V4PoolKey(x0, x1, 100, s, hk),
                MockV4WindowManager.SwapParams(!zfo, -1e27, BPC.sqrtPriceAtTick(zfo ? c.push : -c.push)), "");
        }
        // The order carries the route the door hands back, never the plan's own: the door
        // re-attests every leg in the state it was asked in.
        try quoter.previewRouteExact(r, X) returns (Route memory b, uint256 a) { (o.qa, o.q) = (true, a); r = b; } catch {}
        (, o.tA) = mgr.slot0(pid);
        vm.prank(user);
        (bool ok, bytes memory ret) =
            address(router).call(abi.encodeCall(router.swapExactIn, (r, X, 1, user, block.timestamp + 1)));
        uint160 spB;
        (spB, o.tB) = mgr.slot0(pid);
        o.ok = ok;
        if (ok) o.got = abi.decode(ret, (uint256));
        int256 dt = int256(o.tB) - int256(o.tA);
        o.p1 = uint256(dt < 0 ? -dt : dt) <= o.reach;
        o.p1x = uint256(dt < 0 ? -dt : dt) <= o.reach + (zfo ? 1 : 0);
        int256 edge = zfo ? int256(o.tA) - int256(o.reach) : int256(o.tA) + int256(o.reach);
        if (edge < MIN_TICK) edge = MIN_TICK;
        if (edge > MAX_TICK) edge = MAX_TICK;
        uint160 spE = BPC.sqrtPriceAtTick(int24(edge));
        o.p1p = zfo ? spB >= spE : spB <= spE;
        o.p2 = _held();
        o.p3 = o.q == o.got;
    }

    function _b(bool v) internal pure returns (string memory) { return v ? "1" : "0"; }

    function _line(Cell memory c, Out memory o) internal pure returns (string memory) {
        return string.concat(
            string.concat("C s=", vm.toString(_sp(c.si)), " h=", _b(c.hooked), " z=", _b(c.z), " b=", vm.toString(c.book),
                " r=", _b(c.rival), " push=", vm.toString(c.push), " salt=", vm.toString(c.salt)),
            string.concat(" kind=", vm.toString(o.kind), " ok=", _b(o.ok), " tA=", vm.toString(o.tA), " tB=", vm.toString(o.tB),
                " reach=", vm.toString(o.reach)),
            string.concat(" P1=", _b(o.p1), " P1x=", _b(o.p1x), " qa=", _b(o.qa), " P1p=", _b(o.p1p), " P2=", _b(o.p2), " P3=", _b(o.p3),
                " got=", vm.toString(o.got), " q=", vm.toString(o.q)));
    }

    /// The third party's push for draw `k` of a cell: the six edges, then two drawn.
    function _push(uint256 seed, uint256 cell, uint256 k, int24 sp) internal pure returns (int24) {
        uint256 r = 65536 * uint256(uint24(sp));
        if (r > 887270) r = 887270;
        if (k < 2) return int24(int256(k));
        if (k < 5) return int24(int256(r + k - 3));
        if (k == 5) return 887271;
        uint256 top = k == 6 && 2 * r < 887271 ? 2 * r : 887271;
        return int24(int256(uint256(keccak256(abi.encode(seed, cell, k))) % (top + 1)));
    }

    function _sweep(uint256 si, bool hooked, bool z, uint256 book) internal {
        uint256 seed = vm.envOr("REACH_SEED", SEED);
        uint256[4] memory bad;
        // Per half of the cell (0 the book alone, 1 the book beside the rival): orders settled,
        // and orders settled that were paid (q > 0).
        uint256[2][2] memory live;
        for (uint256 rv; rv < 2; ++rv) {
            uint256 cell = (((si * 2 + (hooked ? 1 : 0)) * 2 + (z ? 1 : 0)) * 3 + book) * 2 + rv;
            for (uint256 k; k < 8; ++k) {
                Cell memory c = Cell(si, hooked, z, book, rv == 1, _push(seed, cell, k, _sp(si)),
                    uint256(keccak256(abi.encode(seed, cell, k, "salt"))) % 1e9);
                uint256 snap = vm.snapshotState();
                Out memory o = runCase(c);
                vm.revertToState(snap);
                emit log_string(_line(c, o));
                if (!o.p1x) ++bad[0];
                if (!o.p1p) ++bad[1];
                if (!o.p2) ++bad[2];
                if (!o.p3) ++bad[3];
                if (o.ok) {
                    ++live[rv][0];
                    if (o.q > 0) ++live[rv][1];
                }
            }
        }
        emit log_string(string.concat(
            string.concat("S s=", vm.toString(_sp(si)), " h=", _b(hooked), " z=", _b(z), " b=", vm.toString(book)),
            string.concat(" alone=", vm.toString(live[0][0]), " alonePaid=", vm.toString(live[0][1]),
                " beside=", vm.toString(live[1][0]), " besidePaid=", vm.toString(live[1][1]), " of=8")));
        assertEq(bad[1], 0, "P1p: a leg moved the price past its reach");
        assertEq(bad[0], 0, "P1: a leg moved slot0's tick further than its reach and the one tick under it");
        assertEq(bad[2], 0, "P2: the Router or the Hub holds a token");
        assertEq(bad[3], 0, "P3: the dry run answered other than what the order settled");
        _notVacuous(book, live);
    }

    /// P1, P1p and P2 speak of an order that settled: an order the Router refuses moves no tick
    /// and leaves nothing behind, and passes the three without having been asked. So each half of
    /// a cell shows at least one order that settled and was paid, or is empty by construction
    /// and says so.
    function _notVacuous(uint256 book, uint256[2][2] memory live) internal pure {
        if (book == 0) {
            // Empty by construction: `_wipe()` took every position out of the book (runCase,
            // `c.book != 2`), the dust position goes back at `c.book == 1` only, and this half
            // has no rival (`c.rival`). Nothing on the route pays, so the Router refuses all 8
            // orders: the claim asked here is P3, the dry run answers 0.
            assertEq(live[0][0], 0, "the emptied book alone is declared empty, and an order settled over it");
        } else {
            assertGt(live[0][1], 0, "vacuous: no order settled and was paid over the book alone, P1 and P2 were not asked");
        }
        assertGt(live[1][1], 0, "vacuous: no order settled and was paid beside the rival, P1 and P2 were not asked");
    }

    /// The same four claims on a cell, a salt and a push all drawn from one word.
    function testFuzz_NoV4LegLeavesItsReach(uint256 w) public {
        Cell memory c = Cell(w & 3, (w >> 2) & 1 == 1, (w >> 3) & 1 == 0, (w >> 4) % 3, (w >> 8) & 1 == 1,
            int24(int256((w >> 16) % 887272)), (w >> 64) % 1e9);
        Out memory o = runCase(c);
        assertTrue(o.p1p, string.concat("P1p ", _line(c, o)));
        assertTrue(o.p1x, string.concat("P1 ", _line(c, o)));
        assertTrue(o.p2, string.concat("P2 ", _line(c, o)));
        assertTrue(o.p3, string.concat("P3 ", _line(c, o)));
    }

    // C3. A book nobody touched, with real liquidity for about 0.6 of the order near the price,
    // then a hole of `hole` spacings (256 or more: at least one whole bitmap word with nothing in
    // it), then real liquidity again. What the plan promises for the leg is what the order
    // settles, or less: the fill never leaves unfilled a stretch the plan counted. The oracle is
    // the pool's own swap with no reach on it (`specSwap` to the extreme price): of the order's
    // input for the promise (the plan is asked with the input before the door's fee), of what
    // the door hands the leg for the fill.
    function _holes(bool z) internal {
        uint24[13] memory hs = [uint24(256), 257, 1024, 20000, 64000, 256, 4096, 60000, 256, 2000, 14000, 256, 4000];
        uint8[13] memory sis = [0, 0, 0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3];
        uint256 bad;
        for (uint256 n; n < 13; ++n) {
            uint256 snap = vm.snapshotState();
            _cfg(z);
            _book(sis[n], false);
            int24 d = 600 + int24(hs[n]) * s;
            _pos(-600, 600, 2e18);
            if (zfo) _pos(-d - 600, -d, 2e18);
            else _pos(d, d + 600, 2e18);
            hub.addV4(x0, x1, 100, s, hk);
            Route memory r = solver.findBestRoutePlan(tIn, tOut, X).best;
            uint256 prom = _kind(r) == 0 ? 0 : r.hops[0].legs[0].expectedOut;
            uint160 far = z ? BPC.MIN_SQRT_PRICE_PLUS_ONE : BPC.MAX_SQRT_PRICE_MINUS_ONE;
            (, uint256 gross, , , ) = mgr.specSwap(pid, X, 100, s, z, far);
            (, uint256 full, , , ) = mgr.specSwap(pid, X - BPC.mulDivUp(X, BPC.PROTOCOL_FEE_BPS, BPC.BPS), 100, s, z, far);
            uint256 q;
            try quoter.previewRouteExact(r, X) returns (Route memory, uint256 a) { q = a; } catch {}
            uint256 b0 = PathologicalERC20(tIn).balanceOf(user);
            vm.prank(user);
            (bool ok, bytes memory ret) =
                address(router).call(abi.encodeCall(router.swapExactIn, (r, X, 1, user, block.timestamp + 1)));
            uint256 got = ok ? abi.decode(ret, (uint256)) : 0;
            (, int24 tB) = mgr.slot0(pid);
            emit log_string(string.concat(
                string.concat("H s=", vm.toString(s), " z=", _b(z), " hole=", vm.toString(uint256(hs[n])),
                    " kind=", vm.toString(_kind(r)), " legs=", vm.toString(r.hops.length == 0 ? 0 : r.hops[0].legs.length)),
                string.concat(" promise=", vm.toString(prom), " poolGross=", vm.toString(gross), " poolNet=", vm.toString(full), " got=", vm.toString(got), " q=", vm.toString(q),
                    " paid=", vm.toString(b0 - PathologicalERC20(tIn).balanceOf(user)), " tB=", vm.toString(tB))));
            if (got != full || q != got || prom > gross) ++bad;
            vm.revertToState(snap);
        }
        assertEq(bad, 0, "an order left unfilled what the pool pays its input, settled other than its dry run, or was promised more than the pool pays");
    }

    function test_BookWithAHoleOf256SpacingsOrMore_TheOrderFillsWhatThePoolPaysItsInput_ZeroForOne() public { _holes(true); }
    function test_BookWithAHoleOf256SpacingsOrMore_TheOrderFillsWhatThePoolPaysItsInput_OneForZero() public { _holes(false); }

    // The stratified sweep: one test a (spacing, hook, direction, book), 16 cases each.
    function test_BlindSweep_Spacing1_NoHook_ZeroForOne_EmptiedBook() public { _sweep(0, false, true, 0); }
    function test_BlindSweep_Spacing1_NoHook_ZeroForOne_DustBook() public { _sweep(0, false, true, 1); }
    function test_BlindSweep_Spacing1_NoHook_ZeroForOne_RealNearAndFar() public { _sweep(0, false, true, 2); }
    function test_BlindSweep_Spacing1_NoHook_OneForZero_EmptiedBook() public { _sweep(0, false, false, 0); }
    function test_BlindSweep_Spacing1_NoHook_OneForZero_DustBook() public { _sweep(0, false, false, 1); }
    function test_BlindSweep_Spacing1_NoHook_OneForZero_RealNearAndFar() public { _sweep(0, false, false, 2); }
    function test_BlindSweep_Spacing1_Hooked_ZeroForOne_EmptiedBook() public { _sweep(0, true, true, 0); }
    function test_BlindSweep_Spacing1_Hooked_ZeroForOne_DustBook() public { _sweep(0, true, true, 1); }
    function test_BlindSweep_Spacing1_Hooked_ZeroForOne_RealNearAndFar() public { _sweep(0, true, true, 2); }
    function test_BlindSweep_Spacing1_Hooked_OneForZero_EmptiedBook() public { _sweep(0, true, false, 0); }
    function test_BlindSweep_Spacing1_Hooked_OneForZero_DustBook() public { _sweep(0, true, false, 1); }
    function test_BlindSweep_Spacing1_Hooked_OneForZero_RealNearAndFar() public { _sweep(0, true, false, 2); }
    function test_BlindSweep_Spacing10_NoHook_ZeroForOne_EmptiedBook() public { _sweep(1, false, true, 0); }
    function test_BlindSweep_Spacing10_NoHook_ZeroForOne_DustBook() public { _sweep(1, false, true, 1); }
    function test_BlindSweep_Spacing10_NoHook_ZeroForOne_RealNearAndFar() public { _sweep(1, false, true, 2); }
    function test_BlindSweep_Spacing10_NoHook_OneForZero_EmptiedBook() public { _sweep(1, false, false, 0); }
    function test_BlindSweep_Spacing10_NoHook_OneForZero_DustBook() public { _sweep(1, false, false, 1); }
    function test_BlindSweep_Spacing10_NoHook_OneForZero_RealNearAndFar() public { _sweep(1, false, false, 2); }
    function test_BlindSweep_Spacing10_Hooked_ZeroForOne_EmptiedBook() public { _sweep(1, true, true, 0); }
    function test_BlindSweep_Spacing10_Hooked_ZeroForOne_DustBook() public { _sweep(1, true, true, 1); }
    function test_BlindSweep_Spacing10_Hooked_ZeroForOne_RealNearAndFar() public { _sweep(1, true, true, 2); }
    function test_BlindSweep_Spacing10_Hooked_OneForZero_EmptiedBook() public { _sweep(1, true, false, 0); }
    function test_BlindSweep_Spacing10_Hooked_OneForZero_DustBook() public { _sweep(1, true, false, 1); }
    function test_BlindSweep_Spacing10_Hooked_OneForZero_RealNearAndFar() public { _sweep(1, true, false, 2); }
    function test_BlindSweep_Spacing60_NoHook_ZeroForOne_EmptiedBook() public { _sweep(2, false, true, 0); }
    function test_BlindSweep_Spacing60_NoHook_ZeroForOne_DustBook() public { _sweep(2, false, true, 1); }
    function test_BlindSweep_Spacing60_NoHook_ZeroForOne_RealNearAndFar() public { _sweep(2, false, true, 2); }
    function test_BlindSweep_Spacing60_NoHook_OneForZero_EmptiedBook() public { _sweep(2, false, false, 0); }
    function test_BlindSweep_Spacing60_NoHook_OneForZero_DustBook() public { _sweep(2, false, false, 1); }
    function test_BlindSweep_Spacing60_NoHook_OneForZero_RealNearAndFar() public { _sweep(2, false, false, 2); }
    function test_BlindSweep_Spacing60_Hooked_ZeroForOne_EmptiedBook() public { _sweep(2, true, true, 0); }
    function test_BlindSweep_Spacing60_Hooked_ZeroForOne_DustBook() public { _sweep(2, true, true, 1); }
    function test_BlindSweep_Spacing60_Hooked_ZeroForOne_RealNearAndFar() public { _sweep(2, true, true, 2); }
    function test_BlindSweep_Spacing60_Hooked_OneForZero_EmptiedBook() public { _sweep(2, true, false, 0); }
    function test_BlindSweep_Spacing60_Hooked_OneForZero_DustBook() public { _sweep(2, true, false, 1); }
    function test_BlindSweep_Spacing60_Hooked_OneForZero_RealNearAndFar() public { _sweep(2, true, false, 2); }
    function test_BlindSweep_Spacing200_NoHook_ZeroForOne_EmptiedBook() public { _sweep(3, false, true, 0); }
    function test_BlindSweep_Spacing200_NoHook_ZeroForOne_DustBook() public { _sweep(3, false, true, 1); }
    function test_BlindSweep_Spacing200_NoHook_ZeroForOne_RealNearAndFar() public { _sweep(3, false, true, 2); }
    function test_BlindSweep_Spacing200_NoHook_OneForZero_EmptiedBook() public { _sweep(3, false, false, 0); }
    function test_BlindSweep_Spacing200_NoHook_OneForZero_DustBook() public { _sweep(3, false, false, 1); }
    function test_BlindSweep_Spacing200_NoHook_OneForZero_RealNearAndFar() public { _sweep(3, false, false, 2); }
    function test_BlindSweep_Spacing200_Hooked_ZeroForOne_EmptiedBook() public { _sweep(3, true, true, 0); }
    function test_BlindSweep_Spacing200_Hooked_ZeroForOne_DustBook() public { _sweep(3, true, true, 1); }
    function test_BlindSweep_Spacing200_Hooked_ZeroForOne_RealNearAndFar() public { _sweep(3, true, true, 2); }
    function test_BlindSweep_Spacing200_Hooked_OneForZero_EmptiedBook() public { _sweep(3, true, false, 0); }
    function test_BlindSweep_Spacing200_Hooked_OneForZero_DustBook() public { _sweep(3, true, false, 1); }
    function test_BlindSweep_Spacing200_Hooked_OneForZero_RealNearAndFar() public { _sweep(3, true, false, 2); }
}

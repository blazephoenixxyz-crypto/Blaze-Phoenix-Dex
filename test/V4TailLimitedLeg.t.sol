// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// A hookless V4 book whose deep walk stops short of the hop's input (`BPC.v4Stop`) has more book
// than its quote verified. The Solver may seat it as a price-limited first leg ahead of the exact
// plan built without it: the leg spends out of the hop's whole input down to the last tick whose
// rate still pays the exact plan's average rate (`BPC.v4LimitTick`), and the exact legs share
// what it leaves.
//
// Unit: `v4LimitTick` is the last tick, in the swap's direction, that pays the bar, and refuses a
// bar the stop rate no longer pays. End to end: the book rides once, first and limited, its limit
// pays the exact plan's average, the order spends its whole input and settles at least what
// either the book or the exact plan alone would; a book that verified only dust rides no limit.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixQuoter} from "../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Route, RoutePlan, Leg, Hop, QuoteCtx, PoolInfo} from "../src/BlazePhoenixCore.sol";
import {MockV2Pair} from "./mocks/MockV2Pair.sol";
import {PathologicalERC20} from "./mocks/PathologicalERC20.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";
import {MockV3Pool} from "./mocks/MockV3Pool.sol";
import {MockSolidlyPair} from "./mocks/MockSolidlyPair.sol";

contract V4TailLimitedLegTest is Test {
    uint256 constant Q96 = 0x1000000000000000000000000;
    int24 constant MIN_TICK = -887_272;
    int24 constant MAX_TICK = 887_272;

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
    uint256 gain1;
    uint256 mIn;   // one unit of tokenIn
    int24 p0;      // the market tick
    uint160 sp0;
    address pairE;
    bytes32 pidH;
    uint24 feeE = 30;   // E's row fee: the cold funnel seats the candidates by it. The scenes use 30 and 300, and
                        // at both E is a 30 bps book: a row above 100 bps is replaced by 30 (`_keep`)

    function setUp() public {
        mgr = new MockV4WindowManager();
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(mgr));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        quoter = new BlazePhoenixQuoter(address(hub), address(solver));
        router = new BlazePhoenixRouter(address(hub), address(solver), address(this), address(0xFEE1), address(0xFEE2));
        hub.setRoles(address(router), address(solver), address(quoter));
    }

    // ── v4LimitTick ──────────────────────────────────────────────────────────

    function _rate(uint24 fee, int24 t, bool z0) internal pure returns (uint256) {
        return BPC.v4ValueAt(1e18, fee, BPC.sqrtPriceAtTick(t), z0);
    }

    /// The bar is the rate at a tick t0: the limit is the last tick, in the swap's direction,
    /// whose rate still pays it; the next tick past it pays less.
    function testFuzz_LimitTickIsTheLastTickThatPaysTheBar(int256 t, uint256 f, bool z0) public pure {
        int24 t0 = int24(bound(t, -200_000, 200_000));
        uint24 fee = uint24(bound(f, 0, 999_999));
        uint256 z = _rate(fee, t0, z0);
        (bool ok, int24 lim) = BPC.v4LimitTick(z, fee, BPC.sqrtPriceAtTick(t0), z0);
        assertTrue(ok, "a bar the stop rate pays is refused");
        assertGe(_rate(fee, lim, z0), z, "the limit tick pays less than the bar");
        if (z0) {
            assertLe(lim, t0, "the limit stops short of a tick that pays");
            if (lim > MIN_TICK) assertLt(_rate(fee, lim - 1, z0), z, "the tick past the limit still pays");
        } else {
            assertGe(lim, t0, "the limit stops short of a tick that pays");
            if (lim < MAX_TICK) assertLt(_rate(fee, lim + 1, z0), z, "the tick past the limit still pays");
        }
    }

    /// A zero bar is paid everywhere: the limit is the end of the tick range.
    function test_ZeroBarRunsToTheEndOfTheRange() public pure {
        (bool ok, int24 lim) = BPC.v4LimitTick(0, 3000, BPC.sqrtPriceAtTick(0), true);
        assertTrue(ok);
        assertEq(lim, MIN_TICK);
        (ok, lim) = BPC.v4LimitTick(0, 3000, BPC.sqrtPriceAtTick(0), false);
        assertTrue(ok);
        assertEq(lim, MAX_TICK);
    }

    /// One unit over the rate at the stop is refused; the rate itself is paid.
    function testFuzz_BarAboveTheStopRateIsRefused(int256 t, uint256 f, uint256 j, bool z0) public pure {
        int24 t0 = int24(bound(t, -200_000, 200_000));
        uint24 fee = uint24(bound(f, 0, 999_999));
        uint160 s = BPC.sqrtPriceAtTick(t0);
        s += uint160(bound(j, 0, BPC.sqrtPriceAtTick(t0 + 1) - s - 1));
        uint256 z = BPC.v4ValueAt(1e18, fee, s, z0);
        (bool ok, ) = BPC.v4LimitTick(z + 1, fee, s, z0);
        assertFalse(ok, "a bar the stop rate does not pay is accepted");
        (ok, ) = BPC.v4LimitTick(z, fee, s, z0);
        assertTrue(ok, "the stop rate itself is refused");
    }

    // ── the Solver seats a stopped book as a limited first leg ───────────────

    function _cfg(uint8 dIn, bool wantZfo) internal {
        PathologicalERC20 o = new PathologicalERC20("OUT", "OUT", 18);
        PathologicalERC20 i;
        for (uint256 k; ; ++k) {
            require(k < 64, "token order");
            i = new PathologicalERC20("IN", "IN", dIn);
            if ((address(i) < address(o)) == wantZfo) break;
        }
        tIn = address(i);
        tOut = address(o);
        zfo = wantZfo;
        (x0, x1) = zfo ? (tIn, tOut) : (tOut, tIn);
        mIn = 10 ** dIn;
        // raw price token1/token0 = 10^(d1-d0); log_1.0001(1e12) = 276324 -> 276400
        p0 = dIn == 18 ? int24(0) : zfo ? int24(276400) : int24(-276400);
        // The book's price is the Core's own price at p0: the mock's power-series sqrt sits
        // below TickMath at large ticks, which reads as a book whose tick disagrees with its price.
        sp0 = BPC.sqrtPriceAtTick(p0);
        i.mint(address(mgr), 1e30);
        o.mint(address(mgr), 1e30);
        i.mint(user, 1e30);
        vm.prank(user);
        i.approve(address(router), type(uint256).max);
    }

    /// E: a V2 pair `k` units deep at the market price, the side the user buys `bps` short.
    function _pairE(uint256 k, uint256 bps) internal {
        uint256 r0 = k * (zfo ? mIn : 1e18);
        uint256 r1 = BPC.mulDiv(BPC.mulDiv(r0, sp0, Q96), sp0, Q96);
        if (zfo) r1 = r1 * (10000 - bps) / 10000;
        else r0 = r0 * (10000 - bps) / 10000;
        MockV2Pair p = new MockV2Pair(x0, x1);
        PathologicalERC20(x0).mint(address(p), r0);
        PathologicalERC20(x1).mint(address(p), r1);
        p.setReserves(uint112(r0), uint112(r1));
        hub.seedPool(address(p), BPC.KIND_V2, feeE, address(0), x0, x1);
        pairE = address(p);
    }

    /// H: a hookless book at the market, fee 100, spacing 1, holding about 2 units of tokenOut
    /// over +-20000 ticks, with a row of 300 one-wei positions on the order's side, `gap` ticks
    /// from the price, so its deep walk stops short of the order: at once with no gap, after
    /// the real fill of `gap` + 255 ticks otherwise.
    function _bookH(int24 gap) internal {
        pidH = BPC.computeV4PoolId(x0, x1, 100, 1, address(0));
        mgr.initialize(pidH, sp0, p0, 100);
        uint256 l = zfo ? BPC.mulDiv(2e18, Q96, sp0) : BPC.mulDiv(2e18, sp0, Q96);
        mgr.addPosition(pidH, p0 - 20000, p0 + 20000, 1, uint128(l));
        int24 f = zfo ? p0 - gap - 300 : p0 + gap;
        for (int24 t = f; t < f + 300; ++t) mgr.addPosition(pidH, t, t + 1, 1, 1);
        hub.addV4(x0, x1, 100, 1, address(0));
    }

    /// T: `delta` ticks better than the market, fee 500, a row of 300 one-wei positions and,
    /// inside its first tick, real liquidity that fills about `probe` of tokenIn.
    function _bookT(int24 delta, uint256 probe) internal returns (bytes32 pid) {
        int24 pt = zfo ? p0 + delta : p0 - delta;
        pid = BPC.computeV4PoolId(x0, x1, 500, 1, address(0));
        uint160 sl = mgr.sqrtAt(pt);
        uint160 su = mgr.sqrtAt(pt + 1);
        if (zfo) mgr.initialize(pid, su - 1, pt, 500);
        else mgr.initialize(pid, sl, pt, 500);
        int24 f = zfo ? pt - 299 : pt;
        for (int24 t = f; t < f + 300; ++t) mgr.addPosition(pid, t, t + 1, 1, 1);
        uint256 l = zfo ? BPC.mulDiv(BPC.mulDiv(probe, sl, Q96), su, su - sl) : BPC.mulDiv(probe, Q96, su - sl);
        mgr.addPosition(pid, pt, pt + 1, 1, uint128(l + 1));
        hub.addV4(x0, x1, 500, 1, address(0));
    }

    /// D: `delta` ticks better than the market, fee 500, about 5 units of tokenOut of real
    /// liquidity that all sits behind the price but for about `probe` of tokenIn, and ahead of
    /// it a row of 300 one-wei positions: a book that weighs as much as E and whose walk
    /// verifies dust.
    function _bookD(int24 delta, uint256 probe) internal returns (bytes32 pid) {
        int24 pt = zfo ? p0 + delta : p0 - delta;
        pid = BPC.computeV4PoolId(x0, x1, 500, 1, address(0));
        uint160 sl = mgr.sqrtAt(pt);
        uint160 su = mgr.sqrtAt(pt + 1);
        uint256 l = zfo ? BPC.mulDiv(5e18, Q96, sl) : BPC.mulDiv(5e18, sl, Q96);
        if (zfo) {
            mgr.initialize(pid, sl + uint160(BPC.mulDiv(BPC.mulDiv(probe, sl, Q96), sl, l)), pt, 500);
            mgr.addPosition(pid, pt, pt + 20000, 1, uint128(l));
        } else {
            mgr.initialize(pid, su - uint160(BPC.mulDiv(probe, Q96, l)), pt, 500);
            mgr.addPosition(pid, pt - 19999, pt + 1, 1, uint128(l));
        }
        int24 f = zfo ? pt - 299 : pt;
        for (int24 t = f; t < f + 300; ++t) mgr.addPosition(pid, t, t + 1, 1, 1);
        hub.addV4(x0, x1, 500, 1, address(0));
    }

    function _v2Out(uint256 amt) internal view returns (uint256) {
        uint256 rIn = PathologicalERC20(tIn).balanceOf(pairE);
        uint256 rOut = PathologicalERC20(tOut).balanceOf(pairE);
        // E's book at 30 bps. A V2 pair has no fee getter, so its fee is its row's: here the row
        // is 30, or 300, which is above the 100 bps ceiling and is replaced by 30 (`_keep`).
        return amt * 9970 * rOut / (rIn * 10000 + amt * 9970);
    }

    function _realIn(uint256 x) internal pure returns (uint256) {
        return x - BPC.mulDivUp(x, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
    }

    function _limited(Leg memory l) internal pure returns (bool) {
        return (uint256(l.auxId) >> 184) & 1 != 0;
    }

    /// One hop, H and E: H rides once, first and price-limited; every unit it may fill pays the
    /// exact plan's average rate; the order spends exactly X and settles at least what H alone
    /// or E alone would.
    function _seated(uint8 dIn, bool wantZfo, int24 gap) internal {
        _cfg(dIn, wantZfo);
        _pairE(5, 300);
        _bookH(gap);
        uint256 x = mIn / 10;
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertEq(r.hops.length, 1, "one hop");
        Leg[] memory legs = r.hops[0].legs;
        assertGt(legs.length, 1, "the limited leg rides alone");
        address h = address(uint160(uint256(pidH)));
        assertEq(legs[0].pool, h, "the stopped book is not the first leg");
        assertTrue(_limited(legs[0]), "the stopped book rides with no price limit");
        for (uint256 k = 1; k < legs.length; ++k) {
            assertTrue(legs[k].pool != h, "the stopped book rides twice");
            assertFalse(_limited(legs[k]), "a second limited leg");
        }
        // The limit pays E's average over the hop's input (the bar), and the tick past it
        // does not pay it (1 % either way covers E's quote margin).
        uint256 bar = BPC.mulDivUp(_v2Out(r.hops[0].amountIn), 1e18, r.hops[0].amountIn);
        (, int24 lim) = BPC.v4Limit(legs[0].auxId);
        assertGe(_rate(100, lim, zfo) * 100, bar * 99, "the limit pays less than the exact plan's average");
        assertLt(_rate(100, zfo ? lim - 1 : lim + 1, zfo) * 100, bar * 101, "the limit stops short of the bar");
        uint256 twinH;
        (, twinH, , , ) = mgr.specSwap(pidH, _realIn(x), 100, 1, zfo,
            zfo ? BPC.MIN_SQRT_PRICE_PLUS_ONE : BPC.MAX_SQRT_PRICE_MINUS_ONE);
        uint256 twinE = _v2Out(_realIn(x));
        uint256 b0 = PathologicalERC20(tIn).balanceOf(user);
        vm.prank(user);
        uint256 got = router.swapExactIn(r, x, 1, user, block.timestamp + 1);
        emit log_named_uint("got", got);
        emit log_named_uint("twin_book_alone", twinH);
        emit log_named_uint("twin_exact_alone", twinE);
        assertEq(b0 - PathologicalERC20(tIn).balanceOf(user), x, "the order spent other than its input");
        assertGe(got, twinH, "the hop settles less than the book alone");
        assertGe(got, twinE, "the hop settles less than the exact plan alone");
    }

    function test_StoppedBookRidesLimitedFirst_18_18_ZeroForOne() public { _seated(18, true, 0); }
    function test_StoppedBookRidesLimitedFirst_18_18_OneForZero() public { _seated(18, false, 0); }
    function test_StoppedBookRidesLimitedFirst_6_18_ZeroForOne() public { _seated(6, true, 0); }
    function test_StoppedBookRidesLimitedFirst_6_18_OneForZero() public { _seated(6, false, 0); }

    // The row starts 250 ticks from the price: the walk verifies about half the order before
    // it stops, a quote the exact plan would seat as a leg of its own. The book rides once.
    function test_HalfVerifiedBookRidesOnlyAsTheLimitedLeg_18_18_ZeroForOne() public { _seated(18, true, 250); }
    function test_HalfVerifiedBookRidesOnlyAsTheLimitedLeg_18_18_OneForZero() public { _seated(18, false, 250); }
    function test_HalfVerifiedBookRidesOnlyAsTheLimitedLeg_6_18_ZeroForOne() public { _seated(6, true, 250); }
    function test_HalfVerifiedBookRidesOnlyAsTheLimitedLeg_6_18_OneForZero() public { _seated(6, false, 250); }

    /// H with no exact plan beside it: there is no average rate to limit it by, so it rides as
    /// the one leg it always was, once and with no limit.
    function _alone(bool wantZfo) internal {
        _cfg(18, wantZfo);
        _bookH(250);
        uint256 x = mIn / 10;
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertEq(r.hops.length, 1, "one hop");
        Leg[] memory legs = r.hops[0].legs;
        assertEq(legs.length, 1, "the stopped book rides twice");
        assertEq(legs[0].pool, address(uint160(uint256(pidH))), "the stopped book is not the leg");
        assertFalse(_limited(legs[0]), "a limit with no exact plan to set it");
        uint256 twinH;
        (, twinH, , , ) = mgr.specSwap(pidH, _realIn(x), 100, 1, zfo,
            zfo ? BPC.MIN_SQRT_PRICE_PLUS_ONE : BPC.MAX_SQRT_PRICE_MINUS_ONE);
        vm.prank(user);
        uint256 got = router.swapExactIn(r, x, 1, user, block.timestamp + 1);
        assertGe(got, twinH, "the hop settles less than the book alone");
    }

    function test_StoppedBookAloneRidesOnceUnlimited_ZeroForOne() public { _alone(true); }
    function test_StoppedBookAloneRidesOnceUnlimited_OneForZero() public { _alone(false); }

    /// T verified only dust (its probe and a row of one-wei positions): its verified rank does
    /// not pay the bar over the input it verified, so no leg rides with a limit, although the
    /// rate where its walk stopped is far above the bar.
    function _dustStaysOut(bool wantZfo, bool deep) internal {
        _cfg(18, wantZfo);
        _pairE(5, 0);
        if (deep) _bookD(1000, 1000);
        else _bookT(1000, 10);
        uint256 x = mIn / 10;
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        for (uint256 a; a < r.hops.length; ++a)
            for (uint256 k; k < r.hops[a].legs.length; ++k)
                assertFalse(_limited(r.hops[a].legs[k]), "a book that verified only dust rides limited");
        vm.prank(user);
        uint256 got = router.swapExactIn(r, x, 1, user, block.timestamp + 1);
        assertGe(got, _v2Out(_realIn(x)), "the hop settles less than the exact plan alone");
    }

    function test_DustVerifiedBookRidesNoLimit_ZeroForOne() public { _dustStaysOut(true, false); }
    function test_DustVerifiedBookRidesNoLimit_OneForZero() public { _dustStaysOut(false, false); }

    // The same dust, verified by a book as heavy as E: nothing drops it before the hop is
    // built, and its verified rank alone keeps it from riding with a limit.
    function test_HeavyBookThatVerifiedDustRidesNoLimit_ZeroForOne() public { _dustStaysOut(true, true); }
    function test_HeavyBookThatVerifiedDustRidesNoLimit_OneForZero() public { _dustStaysOut(false, true); }

    // ── the exact door funds a price-limited hop as the Router funds its bytes ──

    /// The Solver's plan for `s` = 0.1 unit over H and E, re-priced by the exact door at
    /// `x` = s * num / den, then settled by the Router on the bytes the door wrote, in the
    /// same state. Shape: the exact legs are written at their shares of the hop's input, the
    /// limited leg at its own, never above the input. Promise: never above what settles, and
    /// within `tol` of it.
    function _promise(uint8 dIn, bool wantZfo, int24 gap, uint256 num, uint256 den, uint256 tol) internal {
        _cfg(dIn, wantZfo);
        _pairE(5, 300);
        _bookH(gap);
        Route memory r = solver.findBestRoutePlan(tIn, tOut, mIn / 10).best;
        _held(r, mIn / 10 * num / den, tol);
    }

    function _held(Route memory r, uint256 x, uint256 tol) internal returns (uint256 out, uint256 got) {
        Leg[] memory legs = r.hops[0].legs;
        assertTrue(legs.length > 1 && _limited(legs[0]), "no price-limited hop to fund");
        uint256 a0 = legs[0].amountIn;
        uint256 s;
        for (uint256 k = 1; k < legs.length; ++k) s += legs[k].amountIn;
        Route memory w;
        (w, out) = quoter.previewRouteExact(r, x);
        {
            uint256 c = w.hops[0].amountIn;
            Leg[] memory wl = w.hops[0].legs;
            uint256 sw;
            for (uint256 k = 1; k < wl.length; ++k) sw += wl[k].amountIn;
            assertLe(sw, c, "the exact legs are written above the hop's input");
            assertGe(sw + (wl.length - 1), c, "the exact legs are written short of the hop's input");
            emit log_named_uint("written_short", c - sw);
            emit log_named_uint("written_total", w.totalOut);
            uint256 share = BPC.mulDiv(a0, c, s);
            assertEq(wl[0].amountIn, share > c ? c : share, "the limited leg is not written at its share");
        }
        uint256 b0 = PathologicalERC20(tIn).balanceOf(user);
        vm.prank(user);
        got = router.swapExactIn(w, x, 1, user, block.timestamp + 1);
        emit log_named_uint("promised", out);
        emit log_named_uint("settled", got);
        emit log_named_uint("spent", b0 - PathologicalERC20(tIn).balanceOf(user));
        assertLe(out, got, "the exact door promised more than the Router settled");
        assertLe(got - out, tol, "the exact door's promise is slack");
    }

    function test_ExactDoorPromisesWhatALimitedHopSettles_AtThePlan_ZeroForOne() public { _promise(18, true, 0, 1, 1, 0); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_AtThePlan_OneForZero() public { _promise(18, false, 0, 1, 1, 0); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_AtThePlan_6_18() public { _promise(6, true, 250, 1, 1, 0); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_ATenthOfThePlan() public { _promise(18, true, 0, 1, 10, 0); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_TwiceThePlan() public { _promise(18, false, 250, 2, 1, 0); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_AWeiUnderThePlan() public {
        _cfg(18, true);
        _pairE(5, 300);
        _bookH(250);
        _held(solver.findBestRoutePlan(tIn, tOut, mIn / 10).best, mIn / 10 - 1, 0);
    }
    function test_ExactDoorPromisesWhatALimitedHopSettles_AWeiOverThePlan() public {
        _cfg(18, false);
        _pairE(5, 300);
        _bookH(0);
        _held(solver.findBestRoutePlan(tIn, tOut, mIn / 10).best, mIn / 10 + 1, 0);
    }

    // ── where the floor and the bar decide the stop, not the limit ───────────

    function _exactSum(Route memory r) internal pure returns (uint256 s) {
        Leg[] memory legs = r.hops[0].legs;
        for (uint256 k = 1; k < legs.length; ++k) s += legs[k].amountIn;
    }

    /// The fat order: 100 units over H and an E 5000 units deep. One window of H (256 ticks,
    /// `t1` of input) gains less over its value at the limit than the bar, a share of what the
    /// exact legs are written to pay, so the limited fill stops where its floor and its bar say
    /// and not at its limit.
    function _fat(bool wantZfo, int24 gap) internal returns (Route memory r, uint256 s, uint256 t1) {
        _cfg(18, wantZfo);
        _pairE(5000, 300);
        _bookH(gap);
        r = solver.findBestRoutePlan(tIn, tOut, 100 * mIn).best;
        assertTrue(r.hops[0].legs.length > 1 && _limited(r.hops[0].legs[0]), "no price-limited hop to fund");
        s = _exactSum(r);
        uint256 o1;
        (t1, o1, , , ) = mgr.specSwap(pidH, 100 * mIn, 100, 1, zfo, BPC.sqrtPriceAtTick(zfo ? p0 - 256 : p0 + 256));
        (, int24 lim) = BPC.v4Limit(r.hops[0].legs[0].auxId);
        uint256 atLimit = BPC.v4ValueAt(t1, 100, BPC.sqrtPriceAtTick(lim), zfo);
        emit log_named_uint("plan_limited_in", r.hops[0].legs[0].amountIn);
        emit log_named_uint("plan_exact_in", s);
        emit log_named_uint("window_in", t1);
        gain1 = o1 > atLimit ? o1 - atLimit : 0;
        emit log_named_uint("window_gain", gain1);
        emit log_named_int("limit_tick", lim);
    }

    /// The bar the Router reads from the bytes the door writes at `x`.
    function _logBar(Route memory r, uint256 x) internal {
        (Route memory w, ) = quoter.previewRouteExact(r, x);
        uint256 e;
        for (uint256 k = 1; k < w.hops[0].legs.length; ++k) e += w.hops[0].legs[k].expectedOut;
        emit log_named_uint("written_exact_out", e);
        emit log_named_uint("written_limited_out", w.hops[0].legs[0].expectedOut);
        emit log_named_uint("written_limited_in", w.hops[0].legs[0].amountIn);
        emit log_named_uint("written_hop_in", w.hops[0].amountIn);
    }

    function _fatAt(bool wantZfo, int24 gap, uint256 a0Num, uint256 a0Den, uint256 a0Extra, bool atExactSum) internal {
        (Route memory r, uint256 s, uint256 t1) = _fat(wantZfo, gap);
        r.hops[0].legs[0].amountIn = t1 * a0Num / a0Den + a0Extra;
        uint256 x = atExactSum ? s : 100 * mIn;
        _logBar(r, x);
        _held(r, x, 0);
    }

    // A floor under one window: the fill stops at the first window that no longer pays the bar.
    function test_ExactDoorStopsALimitedFillWhereAWindowNoLongerPaysTheBar_ZeroForOne() public { _fatAt(true, 0, 1, 2, 0, false); }
    function test_ExactDoorStopsALimitedFillWhereAWindowNoLongerPaysTheBar_OneForZero() public { _fatAt(false, 0, 1, 2, 0, false); }

    // A floor of two windows: the first window does not pay the bar and the fill goes on.
    function test_ExactDoorFillsALimitedLegUpToItsFloor_ZeroForOne() public { _fatAt(true, 0, 2, 1, 0, false); }
    function test_ExactDoorFillsALimitedLegUpToItsFloor_OneForZero() public { _fatAt(false, 0, 2, 1, 0, false); }

    // The order is the plan's exact sum: the hop's input is that less the protocol fee, the
    // floor scales down with it, and a share a thousandth over one window lands under it.
    function test_ExactDoorScalesTheFloorWithTheHopInput_ZeroForOne() public { _fatAt(true, 0, 1001, 1000, 0, true); }
    function test_ExactDoorScalesTheFloorWithTheHopInput_OneForZero() public { _fatAt(false, 0, 1001, 1000, 0, true); }

    /// The bar the Router reads at `x` (a share of what the exact legs are written to pay) and
    /// the one the limited leg's own written output would add to it.
    function _barsAt(Route memory r, uint256 x) internal returns (uint256 bar, uint256 barAll) {
        (Route memory w, ) = quoter.previewRouteExact(r, x);
        uint256 e;
        for (uint256 k = 1; k < w.hops[0].legs.length; ++k) e += w.hops[0].legs[k].expectedOut;
        bar = BPC.mulDiv(e, 25, 1_000_000);
        barAll = BPC.mulDiv(e + w.hops[0].legs[0].expectedOut, 25, 1_000_000);
    }

    /// The order where the first window's gain sits between the bar the exact legs set and the
    /// bar with the limited leg's own output in it: a band of ~0.02 units, found by bisection.
    function _barEdge(bool wantZfo) internal {
        (Route memory r, , uint256 t1) = _fat(wantZfo, 0);
        r.hops[0].legs[0].amountIn = 2 * t1;
        uint256 lo = mIn;
        uint256 hi = 100 * mIn;
        (uint256 bLo, ) = _barsAt(r, lo);
        (uint256 bHi, ) = _barsAt(r, hi);
        assertLe(bLo, gain1, "the bar at one unit is over the first window's gain");
        assertGt(bHi, gain1, "the bar at the plan is under the first window's gain");
        while (hi - lo > mIn / 1000) {
            uint256 mid = (lo + hi) / 2;
            (uint256 b, ) = _barsAt(r, mid);
            if (b <= gain1) lo = mid;
            else hi = mid;
        }
        (uint256 bar, uint256 barAll) = _barsAt(r, lo);
        emit log_named_uint("edge_x", lo);
        emit log_named_uint("edge_bar", bar);
        emit log_named_uint("edge_bar_all", barAll);
        assertLe(bar, gain1, "the first window does not pay the exact legs' bar");
        assertGt(barAll, gain1, "the limited leg's own output does not move the bar past the gain");
        _held(r, lo, 0);
    }

    // The bar is read off the exact legs alone: at the edge the first window pays it, and would
    // not if the limited leg's own output were in it.
    function test_ExactDoorReadsTheWindowBarOffTheExactLegs_ZeroForOne() public { _barEdge(true); }
    function test_ExactDoorReadsTheWindowBarOffTheExactLegs_OneForZero() public { _barEdge(false); }

    // The limited leg written at twice the exact sum is funded at the hop's input, no more.
    function _overHop(bool wantZfo, int24 gap) internal {
        _cfg(18, wantZfo);
        _pairE(5, 300);
        _bookH(gap);
        Route memory r = solver.findBestRoutePlan(tIn, tOut, mIn / 10).best;
        assertTrue(r.hops[0].legs.length > 1 && _limited(r.hops[0].legs[0]), "no price-limited hop to fund");
        r.hops[0].legs[0].amountIn = 2 * _exactSum(r);
        _held(r, mIn / 10, 0);
    }

    function test_ExactDoorFundsALimitedLegNoHigherThanTheHopInput_ZeroForOne() public { _overHop(true, 0); }
    function test_ExactDoorFundsALimitedLegNoHigherThanTheHopInput_OneForZero() public { _overHop(false, 250); }

    // Two exact pairs whose shares do not divide the hop's input, a wei under the plan.
    function _twoExact(bool wantZfo, uint256 under) internal { _twoExactInto(wantZfo, under, false); }

    function _twoExactInto(bool wantZfo, uint256 under, bool intoBridge) internal {
        _cfg(18, wantZfo);
        if (intoBridge) hub.addBridge(tOut);
        _pairE(3, 250);
        _pairE(5, 300);
        _bookH(0);
        Route memory r = solver.findBestRoutePlan(tIn, tOut, mIn / 10).best;
        emit log_named_uint("legs", r.hops[0].legs.length);
        assertTrue(r.hops[0].legs.length > 2 && _limited(r.hops[0].legs[0]), "no price-limited hop over two exact legs");
        _held(r, _exactSum(r) - under, 0);
    }

    function test_ExactDoorPromisesWhatALimitedHopSettles_TwoExactLegs_AWeiUnderTheirSum_ZeroForOne() public { _twoExact(true, 1); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_TwoExactLegs_AWeiUnderTheirSum_OneForZero() public { _twoExact(false, 1); }

    // ── the stopped book's seat: every exact candidate keeps its own context ──
    //
    // The scan (`Solver._v4Stops`) hands the exact build the quote contexts (`QuoteCtx`) of the
    // exact candidates, seat for seat: ctx_ex[j] = ctx(ex[j]). The cold funnel seats the candidates by fee, rising
    // (`_rankedPools`), so with E's row at 30 the stopped book H (100) sits LAST and the exact
    // list is a prefix of the hop's: a context taken from the hop's list at the exact list's
    // seat is then the right one by coincidence. With E's row above H's, H sits ahead of E and
    // E's seat among the exact candidates (0) is not its seat in the hop (1): a context read at
    // the wrong seat is H's, and E's leg would be H's quote under E's name.
    // Red with [morf-SQ2-23] (the exact build handed the hop's list) and with [morf-SQ2-25]
    // (the exact seat filled from the same seat of the hop's list); green at 5e7c94b.

    /// H's seat among the pair's candidates and their count, by hand from the Hub's own rows.
    /// The funnel (`Solver._rankedPools`) orders the rows by psi, falling (a psi of 0 counts as
    /// 1), and breaks a tie by the row's fee, rising: seat(H) = #{j : psi_j > psi_H, or
    /// psi_j == psi_H and fee_j < fee_H}. A row tied with H on both would leave the seat to the
    /// order of discovery, which this count does not know: such a bench is refused.
    function _seatOfH() internal view returns (uint256 seat, uint256 n) {
        PoolInfo[] memory rows = hub.getActivePools(tIn, tOut);
        n = rows.length;
        address h = address(uint160(uint256(pidH)));
        uint256 ih = n;
        for (uint256 j; j < n; ++j) if (rows[j].pool == h) ih = j;
        assertLt(ih, n, "the stopped book has no row");
        uint256 ph = hub.getPsi(h, rows[ih].token0, rows[ih].token1);
        if (ph == 0) ph = 1;
        for (uint256 j; j < n; ++j) {
            if (j == ih) continue;
            uint256 pj = hub.getPsi(rows[j].pool, rows[j].token0, rows[j].token1);
            if (pj == 0) pj = 1;
            assertTrue(pj != ph || rows[j].fee != rows[ih].fee, "a row tied with H on psi and fee: its seat is the order of discovery");
            if (pj > ph || (pj == ph && rows[j].fee < rows[ih].fee)) ++seat;
        }
    }

    /// H in the first seat, E behind it: the same hop as `_seated`, to the same oracle (E's own
    /// average rate bounds the limit; the order settles at least what E alone would).
    function _seatedAhead(uint8 dIn, bool wantZfo, int24 gap) internal {
        feeE = 300;
        _seated(dIn, wantZfo, gap);
        (uint256 seat, uint256 n) = _seatOfH();
        assertEq(n, 2, "precondition: the pair's candidates are H and E");
        assertEq(seat, 0, "precondition: H is not in the first seat");
        Hop memory hop = solver.findBestRoutePlan(tIn, tOut, mIn / 10).best.hops[0];
        assertEq(hop.legs.length, 2, "precondition: one limited leg and E");
        assertEq(hop.legs[1].pool, pairE, "the exact leg is not E");
        assertEq(hop.legs[1].expectedOut, _v2Out(hop.legs[1].amountIn), "E's leg is not E's own quote of its input");
    }

    function test_StoppedBookSeatedAheadOfAnExactPairLeavesThePairItsOwnQuote_18_18_ZeroForOne() public { _seatedAhead(18, true, 0); }
    function test_StoppedBookSeatedAheadOfAnExactPairLeavesThePairItsOwnQuote_18_18_OneForZero() public { _seatedAhead(18, false, 0); }
    function test_StoppedBookSeatedAheadOfAnExactPairLeavesThePairItsOwnQuote_6_18_ZeroForOne() public { _seatedAhead(6, true, 250); }
    function test_StoppedBookSeatedAheadOfAnExactPairLeavesThePairItsOwnQuote_6_18_OneForZero() public { _seatedAhead(6, false, 250); }

    /// H between two exact pairs (rows at 30, 100, 300): the exact list is the hop's with its
    /// middle seat taken out, so the pair behind H moves one seat down in it.
    function _seatedBetween(bool wantZfo) internal {
        _cfg(18, wantZfo);
        _pairE(3, 250);
        feeE = 300;
        _pairE(5, 300);
        _bookH(0);
        (uint256 seat, uint256 n) = _seatOfH();
        assertEq(n, 3, "precondition: the pair's candidates are H and the two exact pairs");
        assertEq(seat, 1, "precondition: H is not in the middle seat");
        Hop memory hop = solver.findBestRoutePlan(tIn, tOut, mIn / 10).best.hops[0];
        assertEq(hop.legs.length, 3, "no price-limited hop over the two exact pairs");
        assertTrue(_limited(hop.legs[0]), "the stopped book rides with no price limit");
        uint256 sum;
        bool behind;
        for (uint256 k = 1; k < 3; ++k) {
            assertFalse(_limited(hop.legs[k]), "a second limited leg");
            sum += hop.legs[k].amountIn;
            if (hop.legs[k].pool == pairE) {
                behind = true;
                assertEq(hop.legs[k].expectedOut, _v2Out(hop.legs[k].amountIn), "the pair behind H is not quoted by its own book");
            }
        }
        assertTrue(behind, "the pair seated behind H left the hop");
        assertEq(sum, hop.amountIn, "the exact legs do not carry the hop's input");
    }

    function test_StoppedBookSeatedBetweenTwoExactPairsLeavesEachItsOwnQuote_ZeroForOne() public { _seatedBetween(true); }
    function test_StoppedBookSeatedBetweenTwoExactPairsLeavesEachItsOwnQuote_OneForZero() public { _seatedBetween(false); }

    // ── the seat drawn: wherever the stopped book sits, every exact leg is its own book's ──
    //
    // THE IDENTITY (the seat scenes above are six points of it): for every hop with a
    // price-limited first leg and every exact leg l of that hop,
    //     l.expectedOut == Q(l.pool's own book, l.amountIn).
    // The draw: the direction, tokenIn's decimals (18 or 6), H's gap (0 or 250 ticks: `_drawn`), one to
    // three exact books, and for each its family (a V2 pair or a volatile Solidly pair), its row
    // fee on either side of H's 100 (the cold funnel seats by it), its depth (3 to 5 units) and
    // how short of the market it pays (250 to 300 bps). The oracle is the book itself, never the
    // Solver: the V2 pair's constant product at its row's fee (`_keep`), the Solidly pair's own
    // `getAmountOut`. A V2 pair has no fee getter: the row is the one source of its fee.
    // c61 wrote the V2 book at 30 bps whatever the row, and the blind draw went red on its first
    // row of 50 (`C61_WORD`); measured in c62, that leg is x*y=k at 50 bps to the wei.

    struct Seat { address pool; bool solidly; bool behind; uint256 keep; }

    /// What a V2 pair keeps of its input, in parts of 10000, by its row's fee in bps, written
    /// out for the four rows the draw uses: a row of 1 to 100 bps is the pair's fee; a row above
    /// that ceiling is not believed, and the pair is a 30 bps book.
    function _keep(uint24 rowFee) internal pure returns (uint256) {
        if (rowFee == 30) return 9970;
        if (rowFee == 50) return 9950;
        if (rowFee == 300 || rowFee == 500) return 9970;
        revert("a row fee the oracle has no book for");
    }

    /// An exact pair of either family, `k` units deep at the market price, the side the user
    /// buys `bps` short, its row carrying `fee`.
    function _exact(bool solidly, uint24 fee, uint256 k, uint256 bps) internal returns (address p) {
        uint256 r0 = k * (zfo ? mIn : 1e18);
        uint256 r1 = BPC.mulDiv(BPC.mulDiv(r0, sp0, Q96), sp0, Q96);
        if (zfo) r1 = r1 * (10000 - bps) / 10000;
        else r0 = r0 * (10000 - bps) / 10000;
        p = solidly ? address(new MockSolidlyPair(x0, x1, false)) : address(new MockV2Pair(x0, x1));
        PathologicalERC20(x0).mint(p, r0);
        PathologicalERC20(x1).mint(p, r1);
        MockV2Pair(p).setReserves(uint112(r0), uint112(r1));   // one selector on both mocks
        hub.seedPool(p, solidly ? BPC.KIND_SOLIDLY : BPC.KIND_V2, fee, address(0), x0, x1);
    }

    /// What the book itself answers for `amt` of tokenIn. A Solidly pair is asked its own
    /// `getAmountOut` less one wei, the margin of its K check (`BPC.solidlyAskOut`, the one
    /// producer of that ask): measured in c61, the pair's raw answer is one wei over the leg.
    function _own(Seat memory s, uint256 amt) internal view returns (uint256) {
        if (s.solidly) return MockSolidlyPair(s.pool).getAmountOut(amt, tIn) - 1;
        return _cp(s.pool, amt, s.keep);
    }

    /// The hop the word `w` draws; `behind` counts the exact books whose row sits behind H's.
    function _drawn(uint256 w) internal returns (Route memory r, Seat[] memory es, uint256 behind) {
        _cfg((w >> 1) & 1 == 0 ? 18 : 6, w & 1 == 0);
        es = new Seat[](1 + ((w >> 3) & 31) % 3);
        for (uint256 j; j < es.length; ++j) {
            uint256 b = w >> (8 + 16 * j);
            uint24 fee = [uint24(30), 50, 300, 500][(b >> 1) & 3];
            if (fee > 100) ++behind;
            es[j] = Seat(_exact(b & 1 != 0, fee, 3 + ((b >> 3) & 3) % 3, 250 + ((b >> 5) & 63) % 51), b & 1 != 0, fee > 100, _keep(fee));
        }
        // H's gap is drawn only beside ONE exact book: measured on the sixteen fixed words (c61),
        // a half-verified H (gap 250) beside two or three exact books rode in no limited hop (8 of
        // 8), and beside one it did (2 of 2); with no gap it did beside one to three (6 of 6).
        // And only when H's stop rate still pays that book's bar (c63): a bar above the stop rate
        // is refused by `v4LimitTick`, and H then rides as an ordinary leg, with no limit (the
        // scenes `_stopUnderTheBar` below; the blind draw went red on a V2 pair of row 50, 5
        // units, 250 bps short). Both sides are written by hand: the bar is the book's own
        // answer for the hop's input, the stop rate is the rate at the tick where the walk stops.
        bool pays = es.length == 1 && _bar(es[0], mIn / 10) <= _rate(100, _stopTick(250), zfo);
        _bookH(pays && (w >> 2) & 1 != 0 ? int24(250) : int24(0));
        r = solver.findBestRoutePlan(tIn, tOut, mIn / 10).best;
    }

    /// The bar a lone exact book sets: its own answer for `x`, per 1e18 of input, rounded up.
    function _bar(Seat memory s, uint256 x) internal view returns (uint256) {
        return BPC.mulDivUp(_own(s, x), 1e18, x);
    }

    /// The tick where H's deep walk stops when its row of one-wei positions starts `gap` ticks
    /// from the price. A bench table, measured in c63 and pinned by `_stopUnderTheBar` in each of
    /// the four configurations the draw uses: 254 ticks into the row, and 255 for a book that
    /// starts at tick 0 and is walked upwards.
    function _stopTick(int24 gap) internal view returns (int24) {
        if (zfo) return p0 - gap - 254;
        return p0 + gap + (p0 == 0 ? int24(255) : int24(254));
    }

    function _isLimitedHop(Route memory r) internal view returns (bool) {
        if (r.hops.length != 1 || r.hops[0].legs.length < 2) return false;
        return r.hops[0].legs[0].pool == address(uint160(uint256(pidH))) && _limited(r.hops[0].legs[0]);
    }

    function _word(uint256 i) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode("seat", i)));
    }

    /// A draw that built no limited hop, in one word: i << 80, hops << 76, legs << 72, first leg
    /// is H << 71, first leg limited << 70, exact books << 64, the word's low 56 bits.
    function _shape(Route memory r, uint256 i, uint256 n) internal view returns (uint256 s) {
        s = (i << 80) | (r.hops.length << 76) | (n << 64) | (_word(i) & ((1 << 56) - 1));
        if (r.hops.length == 0 || r.hops[0].legs.length == 0) return s;
        Leg[] memory l = r.hops[0].legs;
        s |= l.length << 72;
        if (l[0].pool == address(uint160(uint256(pidH)))) s |= 1 << 71;
        if (_limited(l[0])) s |= 1 << 70;
    }

    function _seatOf(Seat[] memory es, address pool) internal pure returns (uint256 j) {
        while (j < es.length && es[j].pool != pool) ++j;
    }

    // The word the blind draw went red on (c61): oneForZero, tokenIn of 6 decimals, no gap, a V2
    // pair (row 50, 3 units, 261 bps short) and a Solidly pair (row 50, 4 units, 252 bps short).
    uint256 constant C61_WORD = 3137788183778075303764596687600176456188498962193150576675087075;
    // The same word with the two rows at 30 (bits 9-10 and 25-26 cleared): the same two pairs.
    uint256 constant C61_WORD_ROWS_30 = 3137788183778075303764596687600176456188498962193150576641532131;

    /// x*y=k by hand: `amt` in, the pair keeping `keep` parts in 10000 of it.
    function _cp(address pool, uint256 amt, uint256 keep) internal view returns (uint256) {
        uint256 rIn = PathologicalERC20(tIn).balanceOf(pool);
        uint256 rOut = PathologicalERC20(tOut).balanceOf(pool);
        return amt * keep * rOut / (rIn * 10000 + amt * keep);
    }

    function _legOf(Route memory r, address pool) internal pure returns (Leg memory) {
        Leg[] memory legs = r.hops[0].legs;
        for (uint256 k = 1; k < legs.length; ++k) if (legs[k].pool == pool) return legs[k];
        revert("the book rides in no exact leg");
    }

    /// The c61 red as a scene. A V2 pair whose row is 50 bps is quoted as a 50 bps book, to the
    /// wei, and strictly under the 30 bps book c61's oracle asked of it; the Solidly pair beside
    /// it is its own answer less one wei, whatever its row. Red at 38ea123 only in the oracle:
    /// `41233731519176651 != 41315441368049734` was this V2 leg against 9970.
    function test_ExactV2PairBesideTheStoppedBookIsQuotedAtItsRowFee_Row50_TheC61Word() public {
        (Route memory r, Seat[] memory es, ) = _drawn(C61_WORD);
        assertTrue(_isLimitedHop(r), "the c61 word built no price-limited hop");
        Leg memory v2 = _legOf(r, es[0].pool);
        assertEq(v2.expectedOut, _cp(es[0].pool, v2.amountIn, 9950), "the V2 leg is not its pair's book at the row's 50 bps");
        assertLt(v2.expectedOut, _cp(es[0].pool, v2.amountIn, 9970), "the row's fee left the V2 leg's quote");
        Leg memory so = _legOf(r, es[1].pool);
        assertEq(so.expectedOut, MockSolidlyPair(es[1].pool).getAmountOut(so.amountIn, tIn) - 1, "the Solidly leg is not its pair's answer less one wei");
    }

    /// The same two pairs with their rows at 30: the V2 leg is the 30 bps book.
    function test_ExactV2PairBesideTheStoppedBookIsQuotedAtItsRowFee_Row30_TheSamePairs() public {
        (Route memory r, Seat[] memory es, ) = _drawn(C61_WORD_ROWS_30);
        assertTrue(_isLimitedHop(r), "the word built no price-limited hop");
        Leg memory v2 = _legOf(r, es[0].pool);
        assertEq(v2.expectedOut, _cp(es[0].pool, v2.amountIn, 9970), "the V2 leg is not its pair's book at the row's 30 bps");
        Leg memory so = _legOf(r, es[1].pool);
        assertEq(so.expectedOut, MockSolidlyPair(es[1].pool).getAmountOut(so.amountIn, tIn) - 1, "the Solidly leg is not its pair's answer less one wei");
    }

    /// THE REACH OF THE LIMITED LEG (c63). A half-verified H whose verified walk pays the lone
    /// pair's bar on average, but whose stop rate does not: the last tick that pays the bar sits
    /// before the stop, a leg limited there could not spend what the walk verified, and
    /// `v4LimitTick` refuses. H rides as an ordinary leg and no leg carries a limit. The pair
    /// is the one the blind draw went red on at 1052918 (row 50, 5 units, 250 bps short); the
    /// same pair 300 bps short sets a bar the stop rate pays, and H rides limited.
    function _stopUnderTheBar(uint8 dIn, bool wantZfo) internal {
        _cfg(dIn, wantZfo);
        Seat memory e = Seat(_exact(false, 50, 5, 250), false, false, 9950);
        _bookH(250);
        uint256 x = mIn / 10;
        (uint256 rank, uint256 used, uint160 st, uint24 f) = BPC.v4Stop(QuoteCtx({
            kind: BPC.KIND_V4, pool: address(uint160(uint256(pidH))), zeroForOne: zfo, fee: 100, tickSpacing: 1,
            stable: false, tokenIn: tIn, tokenOther: tOut, hooks: address(0), v4Manager: address(mgr),
            hub: address(0), decIn1: 0, decOther1: 0
        }), x);
        uint256 stopRate = _rate(100, _stopTick(250), zfo);
        assertEq(BPC.v4ValueAt(1e18, f, st, zfo), stopRate, "precondition: the walk stops at another tick than the draw's rule reads");
        uint256 z = _bar(e, x);
        assertGe(rank, BPC.mulDivUp(z, used, 1e18), "precondition: the verified walk does not pay the bar on average");
        assertGt(z, stopRate, "precondition: the stop rate pays the bar");
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertEq(r.hops.length, 1, "one hop");
        Leg[] memory legs = r.hops[0].legs;
        assertEq(legs.length, 2, "the book and the pair do not share the hop");
        for (uint256 k; k < legs.length; ++k) assertFalse(_limited(legs[k]), "a leg is limited where the stop rate is under the bar");
        // The same book beside the same pair 300 bps short: the stop rate pays that bar.
        _cfg(dIn, wantZfo);
        e = Seat(_exact(false, 50, 5, 300), false, false, 9950);
        _bookH(250);
        assertLe(_bar(e, x), _rate(100, _stopTick(250), zfo), "precondition: the stop rate does not pay the lower bar");
        r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertTrue(_isLimitedHop(r), "the stop rate pays the bar and the book rides no limit");
    }

    function test_HalfVerifiedBookWhoseStopRateIsUnderTheBarRidesNoLimit_18_18_ZeroForOne() public { _stopUnderTheBar(18, true); }
    function test_HalfVerifiedBookWhoseStopRateIsUnderTheBarRidesNoLimit_18_18_OneForZero() public { _stopUnderTheBar(18, false); }
    function test_HalfVerifiedBookWhoseStopRateIsUnderTheBarRidesNoLimit_6_18_ZeroForOne() public { _stopUnderTheBar(6, true); }
    function test_HalfVerifiedBookWhoseStopRateIsUnderTheBarRidesNoLimit_6_18_OneForZero() public { _stopUnderTheBar(6, false); }

    function testFuzz_StoppedBookAtAnySeatLeavesEveryExactLegItsOwnQuote(uint256 w) public {
        (Route memory r, Seat[] memory es, ) = _drawn(w);
        assertTrue(_isLimitedHop(r), "the draw built no price-limited hop");
        Leg[] memory legs = r.hops[0].legs;
        for (uint256 k = 1; k < legs.length; ++k) {
            uint256 j = _seatOf(es, legs[k].pool);
            assertLt(j, es.length, "a leg that is none of the hop's exact books");
            assertFalse(_limited(legs[k]), "a second limited leg");
            assertEq(legs[k].expectedOut, _own(es[j], legs[k].amountIn), "an exact leg is not its own book's quote of its input");
        }
    }

    /// The draw is not blind: sixteen fixed words build a price-limited hop each, seat H first,
    /// in the middle and last by the row fees, and ride a pair of each family behind it.
    function test_TheSeatDrawReachesEverySeatAndBothFamiliesBehindTheBook() public {
        uint256 first;
        uint256 middle;
        uint256 last;
        uint256 v2Behind;
        uint256 soBehind;
        uint256 bad;
        for (uint256 i; i < 16; ++i) {
            (Route memory r, Seat[] memory es, uint256 behind) = _drawn(_word(i));
            if (!_isLimitedHop(r)) {
                if (bad == 0) bad = _shape(r, i, es.length);
                bad |= 1 << (96 + i);
                continue;
            }
            if (behind == es.length) ++first;
            else if (behind == 0) ++last;
            else ++middle;
            Leg[] memory legs = r.hops[0].legs;
            for (uint256 k = 1; k < legs.length; ++k) {
                uint256 j = _seatOf(es, legs[k].pool);
                if (j < es.length && es[j].behind) {
                    if (es[j].solidly) ++soBehind;
                    else ++v2Behind;
                }
            }
        }
        // Bits 96..111: the draws with no limited hop; below, the first one's shape (`_shape`).
        assertEq(bad, 0, "a fixed draw built no price-limited hop");
        assertGt(first, 0, "no draw seats H first");
        assertGt(middle, 0, "no draw seats H in the middle");
        assertGt(last, 0, "no draw seats H last");
        assertGt(v2Behind, 0, "no V2 pair rides behind H");
        assertGt(soBehind, 0, "no Solidly pair rides behind H");
    }

    /// One point of the identity in the other family: H ahead of a volatile Solidly pair.
    function test_StoppedBookSeatedAheadOfASolidlyPairLeavesThePairItsOwnQuote() public {
        _cfg(18, true);
        Seat memory so = Seat(_exact(true, 300, 5, 300), true, true, 0);
        _bookH(0);
        Route memory r = solver.findBestRoutePlan(tIn, tOut, mIn / 10).best;
        assertTrue(_isLimitedHop(r), "no price-limited hop over the Solidly pair");
        Leg[] memory legs = r.hops[0].legs;
        assertEq(legs.length, 2, "precondition: one limited leg and the Solidly pair");
        assertEq(legs[1].pool, so.pool, "the exact leg is not the Solidly pair");
        assertEq(legs[1].expectedOut, _own(so, legs[1].amountIn), "the Solidly pair's leg is not its own quote of its input");
    }

    // The same hop seven wei under, and into a bridge: the fee comes off the written output there.
    function test_ExactDoorPromisesWhatALimitedHopSettles_TwoExactLegs_SevenWeiUnder_ZeroForOne() public { _twoExact(true, 7); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_TwoExactLegs_IntoABridge_ZeroForOne() public { _twoExactInto(true, 1, true); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_TwoExactLegs_IntoABridge_OneForZero() public { _twoExactInto(false, 1, true); }
    function test_ExactDoorPromisesWhatALimitedHopSettles_TwoExactLegs_IntoABridgeSevenWeiUnder() public { _twoExactInto(true, 7, true); }
    // The encode door over a price-limited hop: what it calls executable settles at its floor,
    // and the floor it asks is the one the Router asks (a limited leg's frame at its floor).
    function _asks(bool wantZfo, int24 gap, uint256 num, uint256 den) internal {
        _cfg(18, wantZfo);
        _pairE(5, 300);
        _bookH(gap);
        uint256 x = mIn / 10 * num / den;
        (BlazePhoenixQuoter.Preview memory pv, bytes memory data) =
            quoter.previewAndEncode(tIn, tOut, x, user, block.timestamp + 1);
        emit log_named_uint("min_out", pv.effectiveMinOut);
        assertTrue(pv.canExecute, "the encode door refuses a limited hop the Router settles");
        uint256 b0 = PathologicalERC20(tOut).balanceOf(user);
        vm.prank(user);
        (bool ok, ) = address(router).call(data);
        assertTrue(ok, "the encode door's bytes do not settle");
        uint256 got = PathologicalERC20(tOut).balanceOf(user) - b0;
        emit log_named_uint("settled", got);
        assertGe(got, pv.effectiveMinOut, "the encode door's bytes settle under the floor they carry");
    }

    function test_EncodeDoorAsksALimitedHopAsTheRouterFundsIt_AtThePlan_ZeroForOne() public { _asks(true, 0, 1, 1); }
    function test_EncodeDoorAsksALimitedHopAsTheRouterFundsIt_AtThePlan_OneForZero() public { _asks(false, 0, 1, 1); }
    function test_EncodeDoorAsksALimitedHopAsTheRouterFundsIt_TwiceThePlan() public { _asks(false, 250, 2, 1); }

    // ── a lying pool is refused in any window, at any committed input ────────

    function _err8() internal pure returns (bytes memory) {
        return abi.encodeWithSelector(BlazePhoenixRouter.RouterE.selector, uint16(8));
    }

    /// The fat order with a floor of two windows, so the limited fill reaches window `k`
    /// (checked on an honest run first, then rolled back); window `k` then answers with a delta
    /// of the wrong sign. The Core (`BPC.v4Fill`) caps each window at what is left of the leg and returns the
    /// refusal sentinel; the Router refuses the whole leg with RouterE(8), whatever the earlier
    /// windows filled, never an arithmetic panic.
    function _lieInWindow(bool wantZfo, uint256 k) internal {
        (Route memory r, , uint256 t1) = _fat(wantZfo, 0);
        r.hops[0].legs[0].amountIn = t1 * 2;
        uint256 x = 100 * mIn;
        (Route memory w, ) = quoter.previewRouteExact(r, x);
        uint256 c0 = mgr.swapCount();
        uint256 snap = vm.snapshotState();
        vm.prank(user);
        router.swapExactIn(w, x, 1, user, block.timestamp + 1);
        assertGe(mgr.swapCount() - c0, k, "the honest fill never reaches the lying window");
        vm.revertToState(snap);
        mgr.setLie(c0 + k, false);
        vm.prank(user);
        vm.expectRevert(_err8());
        router.swapExactIn(w, x, 1, user, block.timestamp + 1);
    }

    function test_LyingPoolInTheFirstWindowRefusesTheLimitedLeg_ZeroForOne() public { _lieInWindow(true, 1); }
    function test_LyingPoolInTheSecondWindowRefusesTheLimitedLeg_ZeroForOne() public { _lieInWindow(true, 2); }
    function test_LyingPoolInTheSecondWindowRefusesTheLimitedLeg_OneForZero() public { _lieInWindow(false, 2); }

    /// A leg whose committed input reads 2^256-1 (the unlock payload rewritten in flight) and
    /// whose swap answers with a delta of the wrong sign: the sentinel of `BPC.v4Fill` equals `amt`, so
    /// the budget arm alone (`owe > amt`) cannot see it; the Router's sentinel arm refuses it
    /// with RouterE(8) before any settle. Unlimited leg (one swap) and limited leg (windows).
    function _lieAtMaxInput(bool wantZfo, bool limited) internal {
        Route memory r;
        uint256 x;
        if (limited) {
            uint256 t1;
            (r, , t1) = _fat(wantZfo, 0);
            r.hops[0].legs[0].amountIn = t1 * 2;
            x = 100 * mIn;
            (r, ) = quoter.previewRouteExact(r, x);
        } else {
            _cfg(18, wantZfo);
            _bookH(250);
            x = mIn / 10;
            r = solver.findBestRoutePlan(tIn, tOut, x).best;
            assertEq(r.hops[0].legs.length, 1, "one leg");
            assertFalse(_limited(r.hops[0].legs[0]), "the leg is limited");
        }
        mgr.setLie(mgr.swapCount() + 1, true);
        vm.prank(user);
        vm.expectRevert(_err8());
        router.swapExactIn(r, x, 1, user, block.timestamp + 1);
    }

    function test_LyingPoolAtTheMaxCommittedInputIsRefused_Unlimited_ZeroForOne() public { _lieAtMaxInput(true, false); }
    function test_LyingPoolAtTheMaxCommittedInputIsRefused_Unlimited_OneForZero() public { _lieAtMaxInput(false, false); }
    function test_LyingPoolAtTheMaxCommittedInputIsRefused_Limited_ZeroForOne() public { _lieAtMaxInput(true, true); }

    // The encode door asks an exact leg of a half-filled limited hop on the Router's referents:
    // its frame quote measured at its share of the hop's whole input, carried to what the limited
    // leg left. The exact leg sits on a venue that pays under that quote and is attested at 1 wei,
    // so its covered share is its bound; the plan's own floor is set to 1 so no other floor bites.
    function _hostile(RoutePlan memory plan, uint128 swapL) internal {
        Leg[] memory legs = plan.best.hops[0].legs;
        MockV3Pool v = new MockV3Pool(tIn, tOut, 100);
        v.setState(sp0, 1e30);
        v.setSwapLiquidity(swapL);
        PathologicalERC20(tOut).mint(address(v), 1e30);
        hub.seedPool(address(v), BPC.KIND_V3, 100, address(0), x0, x1);
        uint256 a = legs[1].amountIn;
        legs[0].amountIn = a / 2;
        legs[1] = Leg({pool: address(v), hooks: address(0), kind: BPC.KIND_V3, fee: 100, tickSpacing: 1,
            zeroForOne: zfo, stable: false, amountIn: a, expectedOut: 1, auxId: bytes32(0)});
        plan.best.singleOutFloor = 1;
    }

    /// The door promises iff the Router settles its bytes: `k`/40 of the exact leg's input as the
    /// venue's swap liquidity (k = 10 pays about a third of the quote, under the covered share's
    /// floor; k = 16 about 45 %, over it).
    function _halfFilledAsk(uint256 k, bool settles) internal {
        _cfg(18, true);
        _pairE(5, 300);
        _bookH(0);
        uint256 x = mIn / 10;
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, tOut, x);
        assertTrue(plan.best.hops[0].legs.length == 2 && _limited(plan.best.hops[0].legs[0]), "no price-limited hop");
        _hostile(plan, uint128(plan.best.hops[0].legs[1].amountIn * k / 40));
        vm.mockCall(address(solver), abi.encodeWithSelector(solver.findBestRoutePlan.selector), abi.encode(plan));
        (BlazePhoenixQuoter.Preview memory pv, bytes memory data) =
            quoter.previewAndEncodeWithMinOut(tIn, tOut, x, 1, user, block.timestamp + 1);
        vm.clearMockedCalls();
        if (data.length == 0) data = abi.encodeCall(router.swapExactIn, (plan.best, x, 1, user, block.timestamp + 1));
        uint256 b0 = PathologicalERC20(tOut).balanceOf(user);
        vm.prank(user);
        (bool ok, ) = address(router).call(data);
        emit log_named_uint("settled", PathologicalERC20(tOut).balanceOf(user) - b0);
        assertEq(ok, settles, "the vector moved: the Router's answer is not the one this test pins");
        assertEq(pv.canExecute, ok, "the encode door's promise is not the Router's answer");
    }

    function test_EncodeDoorRefusesAnExactLegUnderItsCoveredShare_HalfFilledLimitedHop() public {
        _halfFilledAsk(10, false);
    }

    function test_EncodeDoorPromisesAnExactLegOverItsCoveredShare_HalfFilledLimitedHop() public {
        _halfFilledAsk(16, true);
    }

    // ── a book emptied after the plan: a window that pays nothing ends the limited leg ──
    //
    // A2. Red at 768154b: `Core._v4Rounds` stopped at an empty window only once the leg had filled
    // its floor, so a book whose liquidity left between the plan and the swap was walked one
    // `swap` per window of 256 spacings, from wherever its price was, down to the leg's limit;
    // and a third party moves the price of an empty book for nothing. Measured there on this
    // mock: 784 windows and 30,278,067 gas at a push of 200,000 ticks, 3468 windows and
    // 135,229,009 gas at the last tick. The rule now: a window that pays out nothing ends the leg,
    // under its floor too, and the hop's input goes to its exact legs.

    /// The whole order must fit well inside one transaction: under half of the 2^24 gas a
    /// transaction may carry (EIP-7825).
    uint256 internal constant ORDER_GAS = 8_000_000;

    /// Every position of H taken out (the mock has no burn: its slots are cleared): no active
    /// liquidity, no tick, no bitmap bit.
    function _emptyH() internal {
        bytes32 base = keccak256(abi.encode(pidH, uint256(6)));
        mgr.setSlot(bytes32(uint256(base) + 3), bytes32(0));
        int24 a = p0 - 20000;
        int24 b = p0 + 20000;
        mgr.setSlot(keccak256(abi.encode(int256(a), bytes32(uint256(base) + 4))), bytes32(0));
        mgr.setSlot(keccak256(abi.encode(int256(b), bytes32(uint256(base) + 4))), bytes32(0));
        int24 f = zfo ? p0 - 300 : p0;
        for (int24 t = f; t <= f + 300; ++t) {
            mgr.setSlot(keccak256(abi.encode(int256(t), bytes32(uint256(base) + 4))), bytes32(0));
        }
        for (int256 w = (int256(a) >> 8) - 1; w <= (int256(b) >> 8) + 1; ++w) {
            mgr.setSlot(keccak256(abi.encode(w, bytes32(uint256(base) + 5))), bytes32(0));
        }
    }

    /// The plan over H and E; then H is emptied and its price pushed `push` ticks away from the
    /// leg's limit by a third party's swap through the empty book, which costs it nothing. The
    /// leg swaps once, fills nothing and stays one window from where it found the price.
    function _stopsAtAnEmptyWindow(bool z, int24 push) internal {
        _cfg(18, z);
        _pairE(5, 300);
        _bookH(0);
        uint256 x = mIn / 10;
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertTrue(r.hops[0].legs.length > 1 && _limited(r.hops[0].legs[0]), "no price-limited hop");
        (, int24 lim) = BPC.v4Limit(r.hops[0].legs[0].auxId);
        _emptyH();
        if (push != 0) {
            int256 d = mgr.swap(MockV4WindowManager.V4PoolKey(x0, x1, 100, 1, address(0)),
                MockV4WindowManager.SwapParams(!z, -1, BPC.sqrtPriceAtTick(z ? p0 + push : p0 - push)), "");
            assertEq(d, 0, "the push through the empty book cost the third party something");
        }
        (, int24 t0) = mgr.slot0(pidH);
        int256 away = z ? int256(t0) - int256(lim) : int256(lim) - int256(t0);
        assertGt(away, int256(push) + 256, "the price is not more than a window past the push from the limit");
        uint256 c0 = mgr.swapCount();
        uint256 h0 = mgr.spentIn(pidH);
        uint256 b0 = PathologicalERC20(tIn).balanceOf(user);
        vm.prank(user);
        uint256 g0 = gasleft();
        uint256 got = router.swapExactIn(r, x, 1, user, block.timestamp + 1);
        g0 -= gasleft();
        uint256 n = mgr.swapCount() - c0;
        assertLe(g0, ORDER_GAS, string.concat("the order's gas grew with the distance to the limit; leg swaps = ", vm.toString(n)));
        assertEq(n, 1, "the limited leg went on past a window that paid nothing");
        assertEq(mgr.spentIn(pidH), h0, "the empty book filled something");
        assertEq(b0 - PathologicalERC20(tIn).balanceOf(user), x, "the order spent other than its input");
        assertGt(got, 0, "the order settled nothing");
        // The stop is a price: the pool names the tick under it (one less on a word's edge, going down).
        (uint160 s1, ) = mgr.slot0(pidH);
        assertEq(s1, BPC.sqrtPriceAtTick(z ? t0 - 256 : t0 + 256), "the leg did not stay one window from where it found the price");
    }

    function test_PriceLimitedLegStopsAtAnEmptyWindow_NoPush_ZeroForOne() public { _stopsAtAnEmptyWindow(true, 0); }
    function test_PriceLimitedLegStopsAtAnEmptyWindow_NoPush_OneForZero() public { _stopsAtAnEmptyWindow(false, 0); }
    function test_PriceLimitedLegStopsAtAnEmptyWindow_Pushed200000Ticks_ZeroForOne() public { _stopsAtAnEmptyWindow(true, 200000); }
    function test_PriceLimitedLegStopsAtAnEmptyWindow_Pushed200000Ticks_OneForZero() public { _stopsAtAnEmptyWindow(false, 200000); }
    function test_PriceLimitedLegStopsAtAnEmptyWindow_PushedToTheLastTick_ZeroForOne() public { _stopsAtAnEmptyWindow(true, 887271); }
    function test_PriceLimitedLegStopsAtAnEmptyWindow_PushedToTheLastTick_OneForZero() public { _stopsAtAnEmptyWindow(false, 887271); }

    // I-V4-REACH (A6 and the dust of A2, 2026-12-09). No V4 leg moves a pool's price further
    // from where it finds it than the deepest walk can have read: V4_WALK_DEEP_STEPS bitmap
    // words of 256 spacings. Red at 57cd0d0 (the numbers are in the commit that added these
    // scenes): an exact leg swapped to the extreme price and a price-limited one under its
    // floor went window by window to its limit, so a third party who emptied the book after
    // the plan, or left it one dust position, and pushed its price away chose the order's gas.
    // The bound is relative: the same order over the plan's book, plus 256 words at what one
    // word costs, both measured in the scene.

    int24 internal constant REACH = 65536; // V4_WALK_DEEP_STEPS words of 256 spacings, spacing 1

    function _keyH() internal view returns (MockV4WindowManager.V4PoolKey memory) {
        return MockV4WindowManager.V4PoolKey(x0, x1, 100, 1, address(0));
    }

    /// H with every position taken out, its row of one-wei positions `gap` ticks from the price.
    function _emptyHAt(int24 gap) internal {
        bytes32 base = keccak256(abi.encode(pidH, uint256(6)));
        mgr.setSlot(bytes32(uint256(base) + 3), bytes32(0));
        int24 a = p0 - 20000;
        int24 b = p0 + 20000;
        mgr.setSlot(keccak256(abi.encode(int256(a), bytes32(uint256(base) + 4))), bytes32(0));
        mgr.setSlot(keccak256(abi.encode(int256(b), bytes32(uint256(base) + 4))), bytes32(0));
        int24 f = zfo ? p0 - gap - 300 : p0 + gap;
        for (int24 t = f; t <= f + 300; ++t) {
            mgr.setSlot(keccak256(abi.encode(int256(t), bytes32(uint256(base) + 4))), bytes32(0));
        }
        for (int256 w = (int256(a) >> 8) - 1; w <= (int256(b) >> 8) + 1; ++w) {
            mgr.setSlot(keccak256(abi.encode(w, bytes32(uint256(base) + 5))), bytes32(0));
        }
    }

    /// A third party's swap that moves H's price `ticks` away from the order's side of p0.
    function _pushH(bool z, int24 ticks) internal returns (uint256 g) {
        MockV4WindowManager.V4PoolKey memory k = _keyH();
        MockV4WindowManager.SwapParams memory p =
            MockV4WindowManager.SwapParams(!z, -1e27, BPC.sqrtPriceAtTick(z ? p0 + ticks : p0 - ticks));
        g = gasleft();
        mgr.swap(k, p, "");
        g -= gasleft();
    }

    /// The order's gas, whether it settles or is refused.
    function _orderGas(bytes memory cd) internal returns (uint256 g, bool ok) {
        vm.prank(user);
        g = gasleft();
        (ok, ) = address(router).call(cd);
        g -= gasleft();
    }

    function _reachMsg(uint256 gc, uint256 gw) internal pure returns (string memory) {
        return string.concat("the order's gas grew past 256 words over its gas on the plan's book; plan's book = ",
            vm.toString(gc), ", one word = ", vm.toString(gw));
    }

    /// ONE exact V4 leg. After the plan the book is emptied (or left one wide dust position)
    /// and its price pushed `push` ticks away by a third party.
    function _reachExact(bool z, int24 push, uint128 dust) internal {
        _cfg(18, z);
        _bookH(250);
        uint256 x = mIn / 10;
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertTrue(r.hops.length == 1 && r.hops[0].legs.length == 1 && !_limited(r.hops[0].legs[0]), "not one exact V4 leg");
        bytes memory cd = abi.encodeCall(router.swapExactIn, (r, x, 1, user, block.timestamp + 1));
        uint256 snap = vm.snapshotState();
        uint256 b0 = PathologicalERC20(tIn).balanceOf(user);
        (uint256 gc, bool ok) = _orderGas(cd);
        assertTrue(ok, "the order over the plan's book was refused");
        assertEq(b0 - PathologicalERC20(tIn).balanceOf(user), x, "the order over the plan's book did not spend its whole input");
        vm.revertToState(snap);
        _emptyHAt(250);
        if (dust != 0) {
            int24 far = push > 886000 ? int24(887272) : p0 + push + 1000;
            if (z) mgr.addPosition(pidH, -887272, far, 1, dust);
            else mgr.addPosition(pidH, -far, 887272, 1, dust);
        }
        snap = vm.snapshotState();
        uint256 ga = _pushH(z, 16 * 256);
        uint256 gw = (_pushH(z, 64 * 256) - ga) / 32;
        vm.revertToState(snap);
        if (push != 0) _pushH(z, push);
        (uint256 g, ) = _orderGas(cd);
        assertGt(gw, 0, "no word gas measured");
        assertLe(g, gc + 256 * gw, _reachMsg(gc, gw));
    }

    function test_ExactLegStaysInsideTheReach_EmptiedBook_NoPush_ZeroForOne() public { _reachExact(true, 0, 0); }
    function test_ExactLegStaysInsideTheReach_EmptiedBook_NoPush_OneForZero() public { _reachExact(false, 0, 0); }
    function test_ExactLegStaysInsideTheReach_EmptiedBook_Pushed200000Ticks_ZeroForOne() public { _reachExact(true, 200000, 0); }
    function test_ExactLegStaysInsideTheReach_EmptiedBook_Pushed200000Ticks_OneForZero() public { _reachExact(false, 200000, 0); }
    function test_ExactLegStaysInsideTheReach_EmptiedBook_PushedToTheLastTick_ZeroForOne() public { _reachExact(true, 887271, 0); }
    function test_ExactLegStaysInsideTheReach_EmptiedBook_PushedToTheLastTick_OneForZero() public { _reachExact(false, 887271, 0); }
    function test_ExactLegStaysInsideTheReach_DustBook_NoPush_ZeroForOne() public { _reachExact(true, 0, 1e3); }
    function test_ExactLegStaysInsideTheReach_DustBook_NoPush_OneForZero() public { _reachExact(false, 0, 1e3); }
    function test_ExactLegStaysInsideTheReach_DustBook_Pushed200000Ticks_ZeroForOne() public { _reachExact(true, 200000, 1e3); }
    function test_ExactLegStaysInsideTheReach_DustBook_Pushed200000Ticks_OneForZero() public { _reachExact(false, 200000, 1e3); }
    function test_ExactLegStaysInsideTheReach_DustBook_PushedToTheLastTick_ZeroForOne() public { _reachExact(true, 887271, 1e3); }
    function test_ExactLegStaysInsideTheReach_DustBook_PushedToTheLastTick_OneForZero() public { _reachExact(false, 887271, 1e3); }

    /// A price-limited leg under its floor, over one wide dust position that pays every window
    /// something, the price pushed 200,000 ticks from the limit. Its word is a window (one swap
    /// a word): what one costs is measured between a push of 16 windows and one of 48.
    function _reachLimited(uint128 dust) internal {
        _cfg(18, true);
        _pairE(5, 300);
        _bookH(0);
        uint256 x = mIn / 10;
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertTrue(r.hops[0].legs.length > 1 && _limited(r.hops[0].legs[0]), "no price-limited hop");
        (, int24 lim) = BPC.v4Limit(r.hops[0].legs[0].auxId);
        bytes memory cd = abi.encodeCall(router.swapExactIn, (r, x, 1, user, block.timestamp + 1));
        uint256 snap = vm.snapshotState();
        (uint256 gc, bool ok) = _orderGas(cd);
        assertTrue(ok, "the order over the plan's book was refused");
        vm.revertToState(snap);
        _emptyH();
        mgr.addPosition(pidH, lim - 1000, p0 + 200000 + 1000, 1, dust);
        snap = vm.snapshotState();
        _pushH(true, 16 * 256);
        (uint256 ga, ) = _orderGas(cd);
        vm.revertToState(snap);
        _pushH(true, 48 * 256);
        (uint256 gb, ) = _orderGas(cd);
        vm.revertToState(snap);
        uint256 gw = (gb - ga) / 32;
        _pushH(true, 200000);
        (uint256 g, ) = _orderGas(cd);
        assertGt(gw, 0, "no window gas measured");
        assertLe(g, gc + 256 * gw, _reachMsg(gc, gw));
    }

    function test_PriceLimitedLegStaysInsideTheReach_Dust1e9_Pushed200000Ticks() public { _reachLimited(1e9); }
    function test_PriceLimitedLegStaysInsideTheReach_Dust1e3_Pushed200000Ticks() public { _reachLimited(1e3); }

    /// The Quoter's mirror of the same leg: over the pushed dust book the dry run answers what
    /// the order settles (zero for both, if the order is refused).
    function test_PriceLimitedLegStaysInsideTheReach_DryRunAnswersWhatTheOrderSettles() public {
        _cfg(18, true);
        _pairE(5, 300);
        _bookH(0);
        uint256 x = mIn / 10;
        Route memory r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertTrue(r.hops[0].legs.length > 1 && _limited(r.hops[0].legs[0]), "no price-limited hop");
        (, int24 lim) = BPC.v4Limit(r.hops[0].legs[0].auxId);
        bytes memory cd = abi.encodeCall(router.swapExactIn, (r, x, 1, user, block.timestamp + 1));
        _emptyH();
        mgr.addPosition(pidH, lim - 1000, p0 + 200000 + 1000, 1, 1e9);
        _pushH(true, 200000);
        uint256 q;
        try quoter.previewRouteExact(r, x) returns (Route memory, uint256 a) { q = a; } catch {}
        vm.prank(user);
        (bool ok, bytes memory ret) = address(router).call(cd);
        assertEq(q, ok ? abi.decode(ret, (uint256)) : 0, "the dry run answered other than what the order settled");
    }

    /// The rule's limit, and the balances. An honest order over a book nobody touched: real
    /// liquidity for about half of it near the price, the rest 80,000 ticks away, further than
    /// any plan reads. The exact leg stops at the reach: the order settles what the near
    /// liquidity filled, the payer is debited what the pool charged and the door's fee on the
    /// order and keeps the rest, and neither the Router nor the Hub holds a unit of either token.
    function _nearAndFar(bool z) internal returns (Route memory r, uint256 x) {
        _cfg(18, z);
        pidH = BPC.computeV4PoolId(x0, x1, 100, 1, address(0));
        mgr.initialize(pidH, sp0, p0, 100);
        uint128 l = uint128(z ? BPC.mulDiv(2e18, Q96, sp0) : BPC.mulDiv(2e18, sp0, Q96));
        mgr.addPosition(pidH, p0 - 500, p0 + 500, 1, l);
        int24 a = z ? p0 - 80300 : p0 + 80000;
        mgr.addPosition(pidH, a, a + 300, 1, l);
        hub.addV4(x0, x1, 100, 1, address(0));
        x = mIn / 10;
        r = solver.findBestRoutePlan(tIn, tOut, x).best;
        assertTrue(r.hops.length == 1 && r.hops[0].legs.length == 1 && !_limited(r.hops[0].legs[0]), "not one exact V4 leg");
    }

    function _reachSettlesInPart(bool z, bool dry) internal {
        (Route memory r, uint256 x) = _nearAndFar(z);
        uint256 q;
        if (dry) (, q) = quoter.previewRouteExact(r, x);
        (, int24 t0) = mgr.slot0(pidH);
        uint160 want = BPC.sqrtPriceAtTick(z ? t0 - REACH : t0 + REACH);
        uint256 h0 = mgr.spentIn(pidH);
        uint256 bIn = PathologicalERC20(tIn).balanceOf(user);
        uint256 bOut = PathologicalERC20(tOut).balanceOf(user);
        vm.prank(user);
        uint256 got = router.swapExactIn(r, x, 1, user, block.timestamp + 1);
        uint256 paid = bIn - PathologicalERC20(tIn).balanceOf(user);
        if (dry) {
            assertEq(q, got, "the dry run answered other than what the order settled");
            return;
        }
        assertEq(got, r.hops[0].legs[0].expectedOut, "the order settled other than the leg's promise");
        (uint160 s1, ) = mgr.slot0(pidH);
        assertEq(s1, want, "the leg did not stop at the reach");
        // The payer's debit, derived from the Router's own steps (`_execute`, hop 0):
        //   1. the door pulls x and takes its fee on what the route commits, before any leg:
        //      fee = ceil(x * PROTOCOL_FEE_BPS / BPS) (`_chargeHopFee`: the base is the pull
        //      capped by the legs' sum, and both are x here);
        //   2. the leg is handed x - fee and the pool charges c <= x - fee of it (`spentIn`);
        //   3. the input sweep returns the Router's whole residual, x - fee - c, to the payer.
        // So paid = x - (x - fee - c) = c + fee, to the wei: what the pool charged and the
        // door's fee on the order as committed, and nothing else.
        assertEq(paid, mgr.spentIn(pidH) - h0 + (x - _realIn(x)), "the payer paid other than what the pool charged and the door's fee on the order");
        assertGt(paid, 0, "the order filled nothing");
        assertLt(paid, x, "the order filled its whole input: the far liquidity was reached");
        assertGt(got, 0, "the order settled nothing");
        assertEq(PathologicalERC20(tOut).balanceOf(user) - bOut, got, "the payer did not receive what the order answered");
        assertEq(PathologicalERC20(tIn).balanceOf(address(router)), 0, "the Router holds tokenIn");
        assertEq(PathologicalERC20(tOut).balanceOf(address(router)), 0, "the Router holds tokenOut");
        assertEq(PathologicalERC20(tIn).balanceOf(address(hub)), 0, "the Hub holds tokenIn");
        assertEq(PathologicalERC20(tOut).balanceOf(address(hub)), 0, "the Hub holds tokenOut");
    }

    function test_ExactLegPastTheReach_SettlesInPartAndLeavesNoBalance_ZeroForOne() public { _reachSettlesInPart(true, false); }
    function test_ExactLegPastTheReach_SettlesInPartAndLeavesNoBalance_OneForZero() public { _reachSettlesInPart(false, false); }
    function test_ExactLegPastTheReach_DryRunAnswersWhatTheOrderSettles_ZeroForOne() public { _reachSettlesInPart(true, true); }
    function test_ExactLegPastTheReach_DryRunAnswersWhatTheOrderSettles_OneForZero() public { _reachSettlesInPart(false, true); }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// 6137: the split gate must not keep a split on a ceiling its legs cannot deliver. A thin V4 book
// (narrow thick base, 300 one-tick positions of 1e15, a wide thin tail) beside a deep rival tier
// at the same price. The oracle is each row EXECUTED alone through the same Router door, never
// the gate's own figures.
//
// Red at 0d32d2f (main), measured 2026-12-01 with this file and its mock on that tree:
//   test_Sweep_Rival250_Base1e24_Depth0, _Depth1 and _Depth2, each with "a split paying under
//   the best settled row alone was kept: 3 != 0" (its three cells). The other 17 tests are green
//   there: the 14 remaining sweeps are the family's controls, and the headline and the witness
//   are the meta-tests of mutants cp1-m1 and cp1-m2 (.github/scripts/mutants.py), red on the
//   fixed tree with either mutant applied.
// Green with the cut in Solver._split: a leg whose walk stopped with input left carries only the
// input that walk spent (BPC.v4Stop), the freed input flows on to the last leg, and the gate
// reads `up`, what the legs' walks verified above their promises.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver, MIN_SPLIT_IMPROVEMENT_PPM} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Leg, RoutePlan} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";

contract SplitGateHollowCeilingTest is Test {
    MockV4WindowManager mgr;
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    BlazePhoenixRouter router;
    address t0;
    address t1;
    address user = address(0xBEEF);

    uint24  constant FEE = 100;
    int24   constant TS  = 1;
    uint256 constant M   = 1e22;
    uint256 constant PPM = MIN_SPLIT_IMPROVEMENT_PPM;
    int24   constant BASE_W = 5;      // the base covers [-5, 5)
    uint256 constant DUST_K = 300;    // one-tick positions under the base
    int24   constant TAIL_W = 3000;
    // The thin book's shape, a cell may reseat it: the base covers [-baseW, baseW), each dust tick holds dustL.
    int24   baseW = BASE_W;
    uint128 dustL = 1e15;

    struct Cell { uint128 lb; uint128 lt; uint24 rf; uint128 rl; uint256 amt; }
    struct Seen {
        uint256 got; uint256 x; uint256 r; uint256 legs; uint256 xIn;
        uint256 xRank; uint256 xHi; uint256 rRank; uint256 rHi;
        uint256 sLo; uint256 sRank; uint256 sHi;
        uint256 sIn;   // the input the plan's legs carry, summed
    }

    function setUp() public {
        mgr = new MockV4WindowManager();
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(mgr));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        router = new BlazePhoenixRouter(address(hub), address(solver), address(this), address(0xFEE1), address(0xFEE2));
        hub.setRoles(address(router), address(solver), address(0xC0FFEE));
        address a = address(new MockERC20("A", "A"));
        address b = address(new MockERC20("B", "B"));
        (t0, t1) = a < b ? (a, b) : (b, a);
        MockERC20(t0).mint(address(mgr), 1e30);
        MockERC20(t1).mint(address(mgr), 1e30);
        MockERC20(t0).mint(user, 100 * M);
        vm.prank(user);
        MockERC20(t0).approve(address(router), type(uint256).max);
    }

    function _pidOf(uint24 fee) internal view returns (bytes32) { return BPC.computeV4PoolId(t0, t1, fee, TS, address(0)); }

    function _thin(Cell memory c) internal {
        bytes32 pid = _pidOf(FEE);
        mgr.initialize(pid, BPC.sqrtPriceAtTick(0), 0, FEE);
        mgr.addPosition(pid, -baseW, baseW, TS, c.lb);
        for (uint256 j; j < DUST_K; ++j) {
            int24 t = -baseW - int24(int256(j)) - 1;
            mgr.addPosition(pid, t, t + 1, TS, dustL);
        }
        int24 top = -baseW - int24(int256(DUST_K));
        mgr.addPosition(pid, top - TAIL_W, top, TS, c.lt);
        hub.addV4(t0, t1, FEE, TS, address(0));
    }

    function _rival(Cell memory c) internal {
        mgr.initialize(_pidOf(c.rf), BPC.sqrtPriceAtTick(0), 0, c.rf);
        mgr.addPosition(_pidOf(c.rf), -20_000, 20_000, TS, c.rl);
        hub.addV4(t0, t1, c.rf, TS, address(0));
    }

    function _swap(uint256 amt) internal returns (uint256 got) {
        uint256 b1 = MockERC20(t1).balanceOf(user);
        vm.prank(user);
        router.swapBestExactIn(t0, t1, amt, 1, user, block.timestamp + 1);
        got = MockERC20(t1).balanceOf(user) - b1;
    }

    function _run(Cell memory c) internal returns (Seen memory s) {
        uint256 snap = vm.snapshotState();
        _thin(c);
        s.x = _swap(c.amt);
        vm.revertToState(snap);
        _rival(c);
        s.r = _swap(c.amt);
        vm.revertToState(snap);
        _thin(c);
        _rival(c);
        (, s.xRank, s.xHi) = BPC.v4WalkRank(address(mgr), _pidOf(FEE), c.amt, FEE, TS, true, 0);
        (, s.rRank, s.rHi) = BPC.v4WalkRank(address(mgr), _pidOf(c.rf), c.amt, c.rf, TS, true, 0);
        RoutePlan memory p = solver.findBestRoutePlan(t0, t1, c.amt);
        Leg[] memory legs = p.best.hops[0].legs;
        s.legs = legs.length;
        for (uint256 i; i < legs.length; ++i) {
            bool isX = legs[i].pool == address(uint160(uint256(_pidOf(FEE))));
            if (isX) s.xIn += legs[i].amountIn;
            (uint256 lo, uint256 rk, uint256 hi) = BPC.v4WalkRank(
                address(mgr), isX ? _pidOf(FEE) : _pidOf(c.rf), legs[i].amountIn, isX ? FEE : c.rf, TS, true, 0);
            s.sLo += lo; s.sRank += rk; s.sHi += hi;
            s.sIn += legs[i].amountIn;
        }
        s.got = _swap(c.amt);
        vm.revertToState(snap);
    }

    function _settledBest(Seen memory s) internal pure returns (uint256 best) {
        if (s.xHi == s.xRank || s.xHi <= s.rRank) best = s.x;
        if (s.rHi == s.rRank && s.r > best) best = s.r;
    }

    function _within(uint256 got, uint256 twin) internal pure returns (bool) {
        return got * (1e6 + PPM) >= twin * 1e6;
    }

    function _log(Cell memory c, Seen memory s) internal {
        emit log_named_uint("lb", c.lb); emit log_named_uint("lt", c.lt);
        emit log_named_uint("rf", c.rf); emit log_named_uint("rl", c.rl);
        emit log_named_uint("  got", s.got); emit log_named_uint("  x alone", s.x); emit log_named_uint("  r alone", s.r);
        emit log_named_uint("  legs", s.legs); emit log_named_uint("  xIn", s.xIn);
        emit log_named_uint("  x rank", s.xRank); emit log_named_uint("  x hi", s.xHi);
        emit log_named_uint("  r rank", s.rRank); emit log_named_uint("  r hi", s.rHi);
        emit log_named_uint("  split input", s.sIn);
        emit log_named_uint("  split promise", s.sLo); emit log_named_uint("  split rank", s.sRank); emit log_named_uint("  split hi", s.sHi);
        if (s.got < s.r) emit log_named_uint("  loss bps x100 vs r", (s.r - s.got) * 1e6 / s.r);
    }

    function test_Headline_SplitKeptOnAHollowCeiling() public {
        Cell memory c = Cell(1e24, 2e22, 20_000, 2e24, M);
        Seen memory s = _run(c);
        _log(c, s);
        assertEq(s.rHi, s.rRank, "precondition: the rival settles");
        assertLe(s.xHi, s.rRank, "precondition: the thin book's ceiling is under the rival's rank");
        assertTrue(_within(s.got, _settledBest(s)), "a split paying under the best settled row alone was kept");
        // THE CUT, SEEN FROM OUTSIDE (6137, reach probe of 2026-12-01: this test runs the cut,
        // and the statement above stayed green with the cut switched off, because a plan that
        // falls back on the rival alone satisfies it). The thin book's walk stops with input
        // left, and the stretch it verified pays above the rival's average over the same input
        // (the precondition below, both sides walked here). The rival is one concave book, so
        // scaled down it keeps at least its average: that stretch beside the rival pays more
        // than the rival alone. The plan must therefore keep the thin book, with the three
        // marks of the cut: every leg settled at the input it carries (walked here, leg by
        // leg), the whole order placed (the freed input in the last leg), and the delivery
        // above the rival's, measured alone on the same state. No constant in any of them.
        assertGt(s.xHi, s.xRank, "precondition: the thin book's walk stops with input left");
        assertEq(s.legs, 2, "the cut book left the plan");
        assertGt(s.xRank * c.amt, s.rRank * s.xIn, "precondition: the verified stretch pays above the rival's average");
        assertEq(s.sHi, s.sRank, "a leg of the kept split carries input its walk did not verify");
        assertEq(s.sIn, c.amt, "the input the cut freed did not flow on to the last leg");
        assertGt(s.got, s.r, "the plan with the verified stretch settled no better than the rival alone");
    }

    /// The re-quote's own witness (6137). The cut leaves the leg at the input its walk spent, and
    /// the figures the leg carries must be the ones of that input. Here the base is one tick wide
    /// and the dust under it is heavy: the verified stretches run down the dust and pay, on
    /// average, under what the rival pays for the same input at its margin. The cut split is
    /// worse than the rival alone, and only a gate still reading the ceiling of the uncut share
    /// (the freed input counted twice: at the stop price and again in the last leg) keeps it.
    /// The oracle is the file's own: the best settled row alone, no constant.
    function test_Witness_CutLegIsQuotedAtWhatItCarries() public {
        baseW = 1;
        dustL = 1e23;
        Cell memory c = Cell(1e24, 6e21, 500, 2e24, M);
        Seen memory s = _run(c);
        _log(c, s);
        assertEq(s.rHi, s.rRank, "precondition: the rival settles");
        assertGt(s.xHi, s.xRank, "precondition: the thin book's walk is cut with input left");
        assertTrue(_within(s.got, _settledBest(s)), "a split paying under the best settled row alone was kept");
    }

    /// Six rivals-by-tails cells per (rival fee, base): 54 cells in all, nine a test (a cell costs
    /// about 87M gas of test EVM, so one test cannot hold the whole grid).
    /// One rival depth a test (three cells): the window mock fills as v4-core does, a cell costs
    /// about 133M gas, and nine no longer fit one test's gas.
    function _sweep(uint24 rf, uint128 lb, uint256 b) internal returns (uint256 bad, uint256 kept) {
        uint128[3] memory rls = [uint128(2e24), 2.5e24, 3e24];
        uint128[3] memory lts = [uint128(6e21), 2e22, 3e22];
        for (uint256 e; e < 3; ++e) {
            Cell memory c = Cell(lb, lts[e], rf, rls[b], M);
            Seen memory s = _run(c);
            if (!_within(s.got, _settledBest(s))) { ++bad; emit log_string("VIOLATION"); _log(c, s); }
            else if (s.legs > 1) {
                // Every kept split of the grid, not one scene: each leg settled at the input it
                // carries (walked leg by leg in `_run`). The legs' inputs are not summed here: a
                // price-limited first leg carries its own input beside the hop's (`_limitedHop`).
                if (s.sHi != s.sRank) { ++bad; emit log_string("VIOLATION: a kept split carries input its walk did not verify"); }
                else { ++kept; emit log_string("kept split, ok"); }
                _log(c, s);
            }
        }
        emit log_named_uint("violations", bad);
        emit log_named_uint("kept ok", kept);
    }

    function _noneBad(uint24 rf, uint128 lb, uint256 b) internal {
        (uint256 bad, ) = _sweep(rf, lb, b);
        assertEq(bad, 0, "a split paying under the best settled row alone was kept");
    }

    function test_Sweep_Rival150_Base3e23_Depth0() public { _noneBad(15_000, 3e23, 0); }
    function test_Sweep_Rival150_Base3e23_Depth1() public { _noneBad(15_000, 3e23, 1); }
    function test_Sweep_Rival150_Base3e23_Depth2() public { _noneBad(15_000, 3e23, 2); }
    function test_Sweep_Rival150_Base1e24_Depth0() public { _noneBad(15_000, 1e24, 0); }
    function test_Sweep_Rival150_Base1e24_Depth1() public { _noneBad(15_000, 1e24, 1); }
    function test_Sweep_Rival150_Base1e24_Depth2() public { _noneBad(15_000, 1e24, 2); }
    function test_Sweep_Rival200_Base3e23_Depth0() public { _noneBad(20_000, 3e23, 0); }
    function test_Sweep_Rival200_Base3e23_Depth1() public { _noneBad(20_000, 3e23, 1); }
    function test_Sweep_Rival200_Base3e23_Depth2() public { _noneBad(20_000, 3e23, 2); }
    function test_Sweep_Rival200_Base1e24_Depth0() public { _noneBad(20_000, 1e24, 0); }
    function test_Sweep_Rival200_Base1e24_Depth1() public { _noneBad(20_000, 1e24, 1); }
    function test_Sweep_Rival200_Base1e24_Depth2() public { _noneBad(20_000, 1e24, 2); }
    function test_Sweep_Rival250_Base3e23_Depth0() public { _noneBad(25_000, 3e23, 0); }
    function test_Sweep_Rival250_Base3e23_Depth1() public { _noneBad(25_000, 3e23, 1); }
    function test_Sweep_Rival250_Base3e23_Depth2() public { _noneBad(25_000, 3e23, 2); }
    function test_Sweep_Rival250_Base1e24_Depth0() public { _noneBad(25_000, 1e24, 0); }
    function test_Sweep_Rival250_Base1e24_Depth1() public { _noneBad(25_000, 1e24, 1); }
    function test_Sweep_Rival250_Base1e24_Depth2() public { _noneBad(25_000, 1e24, 2); }
}

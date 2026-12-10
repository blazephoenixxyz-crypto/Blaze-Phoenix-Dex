// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// The split gate beside an EXACT rival (6223, 6309; the law of 6137 read from the other side).
// A V4 book whose deep walk stops with input left (a base, one-tick dust under it, a thin tail)
// stands beside constant-product pairs, which every quote settles. Three things must hold for
// every such book, either direction, any number of exact rows:
//   (1) the order never settles under the best exact row alone;
//   (2) no leg of a kept split carries input its own walk did not verify;
//   (3) the input a cut leg frees is carried by the rows that stand, not handed back.
// The oracle is the constant-product arithmetic written here (`_cp`), never a Solver figure, and
// what is compared is what the user's balance received through the Router.
//
// Red at 0d32d2f (main): see the header note of each test, filled from the measured runs.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Leg, RoutePlan} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV2Pair} from "./mocks/MockV2Pair.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";

contract SplitGateAnUnprovedCeilingNeverKeepsALosingSplitTest is Test {
    MockV4WindowManager mgr;
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    BlazePhoenixRouter router;
    address t0;
    address t1;
    address user = address(0xBEEF);
    address hookC;          // a contract standing as a hook address
    address hk;             // the book's hook for this scene (0: hookless)
    MockV2Pair[] ps;        // the exact rows of this scene

    uint24 constant FEE = 100;
    int24  constant TS  = 1;

    /// The book: `baseL` over [-baseW, baseW), `dustK` one-tick positions of `dustL` past the base
    /// on the order's side, then `tailL` over the next `tailW` ticks. `pairs` exact rows of
    /// `r`/`r` beside it. `zfo` picks the side the order walks; nothing else reads it.
    struct Scene {
        uint128 baseL; int24 baseW; uint256 dustK; uint128 dustL; uint128 tailL; int24 tailW;
        uint256 r; uint256 pairs; uint256 amt; bool zfo;
    }
    struct Seen {
        uint256 got; uint256 spent; uint256 legs; uint256 sumIn;
        uint256 fee; uint256 xIn; uint256 xAt; uint256 xRank; uint256 xHi; uint256 aloneRank; uint256 aloneHi;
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
        hookC = address(new MockERC20("H", "H"));
        MockERC20(t0).mint(user, 1e26);
        MockERC20(t1).mint(user, 1e26);
        vm.startPrank(user);
        MockERC20(t0).approve(address(router), type(uint256).max);
        MockERC20(t1).approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev The oracle's own constant-product arithmetic at 30 bps (not the Solver's, not Core's).
    function _cp(uint256 a, uint256 rIn, uint256 rOut) internal pure returns (uint256) {
        uint256 aFee = a * 997;
        return (aFee * rOut) / (rIn * 1000 + aFee);
    }

    function _pid() internal view returns (bytes32) { return BPC.computeV4PoolId(t0, t1, FEE, TS, hk); }

    /// @dev tokenIn held by the venues (the manager and every exact row): what the door let through.
    function _venuesIn(address tIn) internal view returns (uint256 v) {
        v = MockERC20(tIn).balanceOf(address(mgr));
        for (uint256 i; i < ps.length; ++i) v += MockERC20(tIn).balanceOf(address(ps[i]));
    }

    function _build(Scene memory k) internal {
        bytes32 pid = _pid();
        mgr.initialize(pid, BPC.sqrtPriceAtTick(0), 0, FEE);
        mgr.addPosition(pid, -k.baseW, k.baseW, TS, k.baseL);
        int24 n = int24(int256(k.dustK));
        for (int24 j; j < n; ++j) {
            // zeroForOne walks down from -baseW, oneForZero up from baseW: the same book, mirrored.
            int24 lo = k.zfo ? -k.baseW - j - 1 : k.baseW + j;
            mgr.addPosition(pid, lo, lo + 1, TS, k.dustL);
        }
        if (k.tailL != 0) {
            int24 edge = k.zfo ? -k.baseW - n : k.baseW + n;
            if (k.zfo) mgr.addPosition(pid, edge - k.tailW, edge, TS, k.tailL);
            else       mgr.addPosition(pid, edge, edge + k.tailW, TS, k.tailL);
        }
        hub.addV4(t0, t1, FEE, TS, hk);
        for (uint256 i; i < k.pairs; ++i) {
            MockV2Pair p = new MockV2Pair(t0, t1);
            MockERC20(t0).mint(address(p), k.r);
            MockERC20(t1).mint(address(p), k.r);
            p.setReserves(uint112(k.r), uint112(k.r));
            hub.seedPool(address(p), BPC.KIND_V2, 30, address(0), t0, t1);
            ps.push(p);
        }
    }

    function _run(Scene memory k) internal returns (Seen memory s) {
        _build(k);
        (address tIn, address tOut) = k.zfo ? (t0, t1) : (t1, t0);
        address x = address(uint160(uint256(_pid())));
        (, s.aloneRank, s.aloneHi) = BPC.v4WalkRank(address(mgr), _pid(), k.amt, FEE, TS, k.zfo, 0);
        RoutePlan memory p = solver.findBestRoutePlan(tIn, tOut, k.amt);
        Leg[] memory legs = p.best.hops[0].legs;
        s.legs = legs.length;
        s.xAt = type(uint256).max;
        for (uint256 i; i < legs.length; ++i) {
            s.sumIn += legs[i].amountIn;
            if (legs[i].pool == x) {
                s.xAt = i;
                s.xIn = legs[i].amountIn;
                (, s.xRank, s.xHi) = BPC.v4WalkRank(address(mgr), _pid(), s.xIn, FEE, TS, k.zfo, 0);
            }
        }
        uint256 bIn = MockERC20(tIn).balanceOf(user);
        uint256 bOut = MockERC20(tOut).balanceOf(user);
        s.fee = _venuesIn(tIn);
        vm.prank(user);
        router.swapBestExactIn(tIn, tOut, k.amt, 1, user, block.timestamp + 1);
        s.got = MockERC20(tOut).balanceOf(user) - bOut;
        s.spent = bIn - MockERC20(tIn).balanceOf(user);
        // The door's fee, MEASURED: what the user paid less what reached the venues.
        s.fee = s.spent - (_venuesIn(tIn) - s.fee);
        emit log_named_uint("door fee", s.fee);
        emit log_named_uint("got", s.got); emit log_named_uint("spent", s.spent);
        emit log_named_uint("legs", s.legs); emit log_named_uint("sum of leg inputs", s.sumIn);
        emit log_named_uint("x leg at", s.xAt); emit log_named_uint("x leg input", s.xIn);
        emit log_named_uint("x leg rank", s.xRank); emit log_named_uint("x leg hi", s.xHi);
        emit log_named_uint("x alone rank", s.aloneRank); emit log_named_uint("x alone hi", s.aloneHi);
        emit log_named_uint("best exact row alone", _cp(k.amt, k.r, k.r));
    }

    /// The three statements of the header, for one scene.
    function _holds(Scene memory k, Seen memory s) internal {
        // (1) against the best exact row alone on the input the door lets through (its fee measured).
        assertGe(s.got, _cp(k.amt - s.fee, k.r, k.r), "the order settled under the best exact row alone");
        if (s.legs > 1) assertEq(s.xHi, s.xRank, "a leg of a kept split carries input its walk did not verify");
        // (3) Only rounding comes back: each leg's share is one floor (mulDiv), each floor loses
        //     less than one wei, so what returns to the caller is less than the number of legs.
        assertLt(k.amt - s.spent, s.legs == 0 ? 1 : s.legs, "freed input was handed back while an exact row stood");
    }

    // ── 6223: one exact pair beside a hollow book whose base pays above the pair's margin ──
    function _hollow(bool zfo) internal pure returns (Scene memory) {
        return Scene(1e24, 60, 300, 1e15, 2e22, 3000, 9e22, 1, 1e22, zfo);
    }

    function test_ARivalSinglesCeilingDoesNotKeepASplitThatLosesToTheBestSingle_ZeroForOne() public {
        Scene memory k = _hollow(true);
        Seen memory s = _run(k);
        assertGt(s.aloneHi, s.aloneRank, "precondition: the book's walk stops with input left");
        _holds(k, s);
    }

    function test_ARivalSinglesCeilingDoesNotKeepASplitThatLosesToTheBestSingle_OneForZero() public {
        Scene memory k = _hollow(false);
        Seen memory s = _run(k);
        assertGt(s.aloneHi, s.aloneRank, "precondition: the book's walk stops with input left");
        _holds(k, s);
    }

    // ── 6309: a heavy base at the price, dust the walk runs down at a worse average than the
    //    deep pair's margin. The cut split pays under the pair alone; only a ceiling keeps it. ──
    function _heavy(bool zfo) internal pure returns (Scene memory) {
        return Scene(1e25, 1, 300, 1e23, 6e21, 3000, 1e25, 1, 1e22, zfo);
    }

    function test_AnUnsettledHeavyBookDoesNotVetoTheCollapse_ZeroForOne() public {
        Scene memory k = _heavy(true);
        Seen memory s = _run(k);
        assertGt(s.aloneHi, s.aloneRank, "precondition: the book's walk stops with input left");
        _holds(k, s);
    }

    function test_AnUnsettledHeavyBookDoesNotVetoTheCollapse_OneForZero() public {
        Scene memory k = _heavy(false);
        Seen memory s = _run(k);
        assertGt(s.aloneHi, s.aloneRank, "precondition: the book's walk stops with input left");
        _holds(k, s);
    }

    // ── The cut itself: two equal exact pairs and the hollow book. The pairs split in halves is
    //    the most any plan without the book can pay (equal concave rows), in closed form. The
    //    book's verified stretch pays above their margin, so a plan that carries it and passes
    //    the freed input on pays more; a plan that leaves the unverified share in the book, or
    //    hands the freed input back, pays less. ──
    function _kept(bool zfo) internal pure returns (Scene memory) {
        return Scene(1e24, 60, 300, 1e15, 2e22, 3000, 9e22, 2, 1e22, zfo);
    }

    function _keptHolds(bool zfo) internal {
        Scene memory k = _kept(zfo);
        Seen memory s = _run(k);
        assertGt(s.aloneHi, s.aloneRank, "precondition: the book's walk stops with input left");
        _holds(k, s);
        assertGt(s.legs, 1, "the split was not kept");
    }

    function test_TheFreedInputFlowsOnToTheRowsThatStand_ZeroForOne() public { _keptHolds(true); }
    function test_TheFreedInputFlowsOnToTheRowsThatStand_OneForZero() public { _keptHolds(false); }

    // ── A HOOKED book answers no stop (`BPC.v4Stop`), so no price limit rides for it: its leg is
    //    the split's own to cut. The book of `_kept`, hooked: its base pays the probe (the band
    //    keeps it) and its share runs past the base into the dust (the walk stops with input
    //    left). The two exact rows keep their split, the book's share flows on (3), no leg
    //    carries what its walk did not verify (2), and the order settles strictly above one row
    //    alone: two equal rows, each with input, pay more than one with all of it (concavity). ──
    function _hookCut(bool zfo) internal pure returns (Scene memory) {
        return Scene(1e24, 60, 300, 1e15, 2e22, 3000, 9e22, 2, 1e22, zfo);
    }

    function _hookCutHolds(bool zfo) internal {
        hk = hookC;
        Scene memory k = _hookCut(zfo);
        Seen memory s = _run(k);
        assertGt(s.aloneHi, s.aloneRank, "precondition: the book's walk stops with input left");
        _holds(k, s);
        assertGt(s.got, _cp(k.amt - s.fee, k.r, k.r), "a cut book took the exact rows' split down with it");
        assertGt(s.legs, 1, "the split was not kept");
    }

    function test_AHookedBooksUnverifiedShareFlowsOnToTheExactRows_ZeroForOne() public { _hookCutHolds(true); }
    function test_AHookedBooksUnverifiedShareFlowsOnToTheExactRows_OneForZero() public { _hookCutHolds(false); }

    // ── The book of `_hollow`, hooked, beside one exact row. Its ceiling for the whole order
    //    stands above the row alone; its walk verifies under a third of it. Whatever seat the
    //    book takes, the order must settle on the row, all of it. ──
    function _hookVeto(bool zfo) internal pure returns (Scene memory) {
        return Scene(1e24, 60, 300, 1e15, 2e22, 3000, 9e22, 1, 1e22, zfo);
    }

    function _hookVetoHolds(bool zfo) internal {
        hk = hookC;
        Scene memory k = _hookVeto(zfo);
        Seen memory s = _run(k);
        assertGt(s.aloneHi, _cp(k.amt, k.r, k.r), "precondition: the book's ceiling for the whole order is above the exact row alone");
        _holds(k, s);
    }

    function test_AHookedBooksCeilingDoesNotHoldTheOrderBack_ZeroForOne() public { _hookVetoHolds(true); }
    function test_AHookedBooksCeilingDoesNotHoldTheOrderBack_OneForZero() public { _hookVetoHolds(false); }

    // ── The family, blind. Pre-registered failure: any of the three statements of `_holds`
    //    false for a drawn scene. Seed passed by the runner, not chosen. ──
    /// forge-config: default.fuzz.runs = 24
    /// forge-config: release.fuzz.runs = 24
    function testFuzz_SplitNeverSettlesBelowTheBestExactRow(
        uint256 baseL, uint256 baseW, uint256 dustK, uint256 dustExp, uint256 tailL, uint256 rMul, uint256 amt, uint256 bits
    ) public {
        Scene memory k;
        k.baseL = uint128(bound(baseL, 1e21, 1e26));
        k.baseW = int24(int256(bound(baseW, 1, 80)));
        k.dustK = bound(dustK, 0, 400);
        k.dustL = uint128(10 ** bound(dustExp, 0, 23));
        k.tailL = uint128(bound(tailL, 0, 1e23));
        k.tailW = 3000;
        k.amt   = bound(amt, 1e15, 1e22);
        k.r     = k.amt * bound(rMul, 2, 2000);
        k.pairs = 1 + (bits & 1);
        k.zfo   = (bits >> 1) & 1 == 0;
        if ((bits >> 2) & 1 == 1) hk = hookC;
        Seen memory s = _run(k);
        _holds(k, s);
    }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

/// @title EQ-W review (c10): a book added to a hop never makes the plan pay less than its twin without it
/// @notice Review harness for c7a7898 (EQ-W: a singleton book weighs max(declared, held over
///         FUNNEL_STRETCHES)). A bigger weight sends more of the order to a book, including a book
///         priced off the pair; this pins that the plan with the book (and the fix) still pays at
///         least the plan of its twin without the book, across the family: book price tick -300..300,
///         current-tick liquidity 1..2^80, neighbour range 0 or 1..2^86 on the side the order walks,
///         one or two books, both directions, order size 2^20..2^80. Blind: the loop's seed and the
///         fuzz seed were drawn from /dev/urandom and recorded before the first run.
/// @dev    The loop logs one TSV line per case (params, twin out, out, legs on the books, gas of the
///         planned preview), so the same seed can be replayed on the tree without the fix and diffed.
///         Mutant that turns it red: [rev-gate] (the Solver's min-split gate never collapses to the
///         single): "at least the twin" is a property of the whole planner, kept by that gate, not by
///         EQ-W alone. Green on c7a7898 and after; it is the oracle for "the fix moves no valid plan
///         below its twin", and the bench every later form of the weight is measured on (gas column).

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixQuoter} from "../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Route, RoutePlan} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV2Pair} from "./mocks/MockV2Pair.sol";
import {MockV4TickManager} from "./mocks/MockV4TickManager.sol";

contract EqwPlanMonotoneTest is Test {
    int24 internal constant TS = 60;
    uint256 internal constant PAIR = 100_000e18;
    bytes32 internal constant SEED = 0x1ab96f47b6dc6527716552f8ea2190daaa255cbe5ab0d85ff7106a0c55aa3756;
    uint256 internal constant N = 256;
    bytes32 internal constant SEED2 = 0x6cd1136c0e3b530a3feaccd22fabdcd95db2d3b6931cf06f971b75ef1e88d1eb;
    uint256 internal constant N2 = 96;

    BlazePhoenixHub internal hub;
    BlazePhoenixSolver internal solver;
    BlazePhoenixQuoter internal quoter;
    BlazePhoenixRouter internal router;
    MockV4TickManager internal mgr;
    MockV2Pair internal pair;
    MockERC20 internal t0;
    MockERC20 internal t1;

    function setUp() public {
        mgr = new MockV4TickManager();
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(mgr));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        quoter = new BlazePhoenixQuoter(address(hub), address(solver));
        router = new BlazePhoenixRouter(address(hub), address(solver), address(this), address(0x7451), address(0x7452));
        hub.setRoles(address(router), address(solver), address(quoter));
        MockERC20 a = new MockERC20("A", "A");
        MockERC20 b = new MockERC20("B", "B");
        (t0, t1) = address(a) < address(b) ? (a, b) : (b, a);
        pair = new MockV2Pair(address(t0), address(t1));
        t0.mint(address(pair), PAIR);
        t1.mint(address(pair), PAIR);
        pair.setReserves(uint112(PAIR), uint112(PAIR));
        hub.seedPool(address(pair), BPC.KIND_V2, 30, address(0), address(t0), address(t1));
        t0.mint(address(mgr), 1e30);
        t1.mint(address(mgr), 1e30);
    }

    function _book(uint24 fee, int24 t, uint128 liqNow, uint128 liqDeep, int24 w, bool zfo) internal returns (bytes32 pid) {
        pid = BPC.computeV4PoolId(address(t0), address(t1), fee, TS, address(0));
        mgr.initialize(pid, mgr.sqrtAt(t), t, fee);
        int24 lo = t >= 0 ? (t / TS) * TS : -(((-t) + TS - 1) / TS) * TS;   // floor to the spacing
        mgr.addPosition(pid, lo, lo + TS, TS, liqNow);
        if (liqDeep != 0) {
            if (zfo) mgr.addPosition(pid, lo - w, lo, TS, liqDeep);
            else mgr.addPosition(pid, lo + TS, lo + TS + w, TS, liqDeep);
        }
        hub.addV4(address(t0), address(t1), fee, TS, address(0));
    }

    /// Logging only (not part of the generator): v, held over the funnel's two stretches, and
    /// whether EQ-W raises this book (held > v > 0).
    function _seen(bytes32 pid, bool zfo) internal view returns (string memory) {
        (uint160 sp, uint128 liq, , , ) = BPC.v4SqrtAndLiq(address(mgr), pid);
        uint256 v = BPC.mulDiv(liq, zfo ? sp : 1 << 96, zfo ? 1 << 96 : sp);
        uint256 h = BPC.v4Held(address(mgr), pid, TS, zfo, 2);
        return string.concat(vm.toString(v), "/", vm.toString(h), "/", h > v && v > 0 ? "A" : "-");
    }

    function _legsAt(Route memory r, address p) internal pure returns (uint256 k) {
        for (uint256 x; x < r.hops.length; ++x)
            for (uint256 y; y < r.hops[x].legs.length; ++y)
                if (r.hops[x].legs[y].pool == p) ++k;
    }

    /// One case: the twin (pair alone), then the same hop with the books. `many`: 3 to 7 books
    /// (the pair makes 4 to 8 rows, over the leg budget, so the funnel cut and the seat read the
    /// weights) and a neighbour range 60 to 60,000 ticks wide; else 1 or 2 books, 6,000 wide.
    /// ok = false when the plan with the books reverts or pays less than the twin (a twin that
    /// reverts, SolverE(5) at dust sizes, counts as paying nothing).
    function _case(uint256 r, bool many) internal returns (bool ok, string memory line) {
        bool zfo = r & 1 == 0;
        uint256 nb = many ? 3 + (r >> 1) % 5 : 1 + ((r >> 1) & 1);
        uint256 amt = (uint256(1) << (20 + (r >> 4) % 61)) + ((r >> 12) % 1e9);
        (uint256 twin, bool twinRev) = _quote(zfo, amt);
        (bytes32[] memory bk, string memory books) = _books(r, nb, many, zfo);
        line = string.concat(vm.toString(zfo ? 1 : 0), "\t", vm.toString(nb), "\t", vm.toString(amt), "\t",
            twinRev ? "TWINREV" : vm.toString(twin));
        (bool rev, string memory tail, uint256 out) = _planned(zfo, amt, bk);
        ok = rev ? twinRev : out >= twin;   // a hop the twin cannot route either is no regression
        line = string.concat(line, tail, books);
    }

    function _quote(bool zfo, uint256 amt) internal returns (uint256 out, bool rev) {
        (address tIn, address tOut) = zfo ? (address(t0), address(t1)) : (address(t1), address(t0));
        try quoter.previewPlanExact(tIn, tOut, amt) returns (Route memory, uint256 o) { out = o; } catch { rev = true; }
    }

    function _books(uint256 r, uint256 nb, bool many, bool zfo) internal returns (bytes32[] memory bk, string memory books) {
        bk = new bytes32[](nb);
        uint24[8] memory fees = [uint24(100), 500, 3000, 10000, 200, 1000, 2500, 6000];
        for (uint256 k; k < nb; ++k) {
            uint256 q = uint256(keccak256(abi.encode(r, k)));
            int24 t = int24(int256(q % 601)) - 300;
            uint128 liqNow = (uint128(1) << uint8((q >> 16) % 81)) + uint128((q >> 32) % 1000);
            uint128 liqDeep = (q >> 64) % 8 == 0 ? 0 : (uint128(1) << uint8((q >> 72) % 87)) + uint128((q >> 96) % 1000);
            int24 w = many ? int24(int256(1 + (q >> 140) % 1000)) * TS : int24(6000);
            uint24 fee = fees[((r >> 200) % 8 + k) % 8];
            bk[k] = _book(fee, t, liqNow, liqDeep, w, zfo);
            books = string.concat(books, "\t[", vm.toString(int256(t)), " ", vm.toString(uint256(liqNow)), " ",
                vm.toString(uint256(liqDeep)), " w", vm.toString(int256(w)), " f", vm.toString(uint256(fee)), " ", _seen(bk[k], zfo), "]");
        }
    }

    function _planned(bool zfo, uint256 amt, bytes32[] memory bk) internal returns (bool rev, string memory tail, uint256 out) {
        (address tIn, address tOut) = zfo ? (address(t0), address(t1)) : (address(t1), address(t0));
        uint256 g = gasleft();
        try quoter.previewPlanExact(tIn, tOut, amt) returns (Route memory plan, uint256 o) {
            g -= gasleft();
            out = o;
            uint256 legs;
            for (uint256 k; k < bk.length; ++k) legs += _legsAt(plan, address(uint160(uint256(bk[k]))));
            tail = string.concat("\t", vm.toString(out), "\t", vm.toString(legs), "\t", vm.toString(g));
        } catch {
            rev = true;
            tail = "\tREVERT\t-\t-";
        }
    }

    /// The seeded loops: every case logged (grep CASE), the violations counted, asserted at the end.
    function _loop(bytes32 seed, bool many, uint256 cases, string memory tag) internal {
        uint256 bad;
        for (uint256 i; i < cases; ++i) {
            uint256 snap = vm.snapshotState();
            (bool ok, string memory line) = _case(uint256(keccak256(abi.encode(seed, i))), many);
            emit log(string.concat(tag, "\t", vm.toString(i), "\t", ok ? "ok" : "BAD", "\t", line));
            if (!ok) ++bad;
            vm.revertToState(snap);
        }
        assertEq(bad, 0, "a plan with the books paid less than its twin, or reverted");
    }

    function test_EQW_Review_FewBooks_PlanPaysAtLeastItsTwin_SeededLoop() public {
        _loop(SEED, false, N, "CASE");
    }

    function test_EQW_Review_ManyBooksWideRanges_PlanPaysAtLeastItsTwin_SeededLoop() public {
        _loop(SEED2, true, N2, "MANY");
    }

    /// The same property under forge's fuzzer (seed passed with --fuzz-seed, recorded beforehand).
    function testFuzz_EQW_Review_PlanWithTheBooksPaysAtLeastItsTwin(uint256 r, bool many) public {
        (bool ok, string memory line) = _case(r, many);
        assertTrue(ok, line);
    }

    /// Gas attribution for the outliers of the differential (solve alone, then the exact preview),
    /// replayed with the same generator and the same warm-up (the twin first).
    function _replay(bytes32 seed, uint256 i, bool many, string memory tag) internal {
        uint256 snap = vm.snapshotState();
        uint256 r = uint256(keccak256(abi.encode(seed, i)));
        bool zfo = r & 1 == 0;
        uint256 nb = many ? 3 + (r >> 1) % 5 : 1 + ((r >> 1) & 1);
        uint256 amt = (uint256(1) << (20 + (r >> 4) % 61)) + ((r >> 12) % 1e9);
        _quote(zfo, amt);
        _books(r, nb, many, zfo);
        (address tIn, address tOut) = zfo ? (address(t0), address(t1)) : (address(t1), address(t0));
        uint256 g = gasleft();
        RoutePlan memory p = solver.findBestRoutePlan(tIn, tOut, amt);
        g -= gasleft();
        emit log(string.concat("REPLAY\t", tag, "\tsolve_gas\t", vm.toString(g), "\ttotalOut\t", vm.toString(p.best.totalOut)));
        g = gasleft();
        quoter.previewPlanExact(tIn, tOut, amt);
        g -= gasleft();
        emit log(string.concat("REPLAY\t", tag, "\tpreview_gas\t", vm.toString(g)));
        vm.revertToState(snap);
    }

    function test_EQW_Review_ReplayOutliers() public {
        _replay(SEED2, 77, true, "MANY77");
        _replay(SEED2, 72, true, "MANY72");
        _replay(SEED, 57, false, "CASE57");
        _replay(SEED, 28, false, "CASE28");
        _replay(SEED, 59, false, "CASE59");
        _replay(SEED, 80, false, "CASE80");
    }
}

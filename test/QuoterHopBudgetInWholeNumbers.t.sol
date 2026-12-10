// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// The exact door asks the hop budget in whole numbers.
//
// `Router._execute` refuses a hop that bled more than one average leg's slack:
//     hopGot + slack < hopBound,   slack = mulDiv(hopBound / n, BPS - LEG_FLOOR_BPS, BPS).
// `Quoter._walk` asks the same question of the figures it priced. Since e300282 (R1) the exact
// door's funded walk is an ASKED walk, on the caller's own route, and a concentrated leg whose
// dry-run the pool refuses is priced on the route's own claim: there `hopOut == hopBound`, both
// the caller's number. Written as the checked sum `hopOut + slack`, the question had no answer
// once the sum left uint256: the door reverted with Panic(0x11) on a route it answers a wei
// below. The inequality is one over the integers, and slack <= hopBound always (n >= 1,
// BPS - LEG_FLOOR_BPS <= BPS), so
//     hopOut + slack < hopBound   <=>   hopOut < hopBound - slack
// with the right side total over uint256: same answer wherever the sum fits, an answer where it
// does not.
//
// Red at 25d169f: the two `AtTheFirstSumPastUint256` tests and the fuzz revert with Panic(0x11);
// the two controls, one wei under, are green before and after. Origin e300282, measured by
// bisection over 0d32d2f..25d169f on 2026-12-09 (last green 916bef6).
//
// Matrix: range {the first claim whose sum leaves uint256 (edge), edge - 1 (control),
//               1 .. uint256.max (fuzz)}
//       x calendar {fee on the input, fee on the output (a direct route into a bridge)}
//       x legs {1, 2, 3 (fuzz)} x order {1 .. twice the commitment (fuzz)}
//       x door {previewRouteExact}. Mutants: [hb-1] (the checked sum), [hb-2] (whole numbers for
//       a single leg only), [rf-1] (a refusal read off the bound alone), [rf-2] (the calendar read
//       off the funded figure), [rf-4] (the leg floor not asked of an exact leg; killed by
//       test_OneLegUnderItsOwnFloor_IsRefusedAtTheDoor_AsTheRouterRefusesIt).
//
// The oracle is not the door: the edge is found on the Router's two producers (`BPC.mulDivUp`
// for the fee, `BPC.mulDiv` for the pro-rata claim) by bisection on a monotone predicate, and the
// expected scalar is the route funded as `Router._execute` funds it.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixQuoter} from "../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Route, Hop, Leg} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// A concentrated pool that refuses every dry-run: its leg is priced on the route's own claim.
contract RefusingPool {
    address public immutable token0;
    address public immutable token1;

    constructor(address a, address b) {
        (token0, token1) = a < b ? (a, b) : (b, a);
    }

    function swap(address, bool, int256, uint160, bytes calldata) external pure returns (int256, int256) {
        revert("no dry-run");
    }
}

contract QuoterHopBudgetInWholeNumbersTest is Test {
    BlazePhoenixHub hub;
    BlazePhoenixQuoter quoter;
    MockERC20 tA;
    MockERC20 tB;
    MockERC20 tBridge;
    // [0]: tA -> tB, no bridge on either side (fee on the input).
    // [1]: tA -> tBridge, a direct route into a bridge (fee on the output).
    RefusingPool[3][2] pools;

    uint256 constant AMOUNT_IN = 1e18;
    uint256 constant MAX_LEGS = 3;

    function setUp() public {
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(0xBEEF));
        BlazePhoenixSolver solver = new BlazePhoenixSolver(address(hub), address(0));
        quoter = new BlazePhoenixQuoter(address(hub), address(solver));
        BlazePhoenixRouter router = new BlazePhoenixRouter(
            address(hub), address(solver), address(this), address(0xFEE1), address(0xFEE2));
        hub.setRoles(address(router), address(solver), address(quoter));
        assertTrue(hub.routerLive(), "fixture: the Router is seated and live");
        tA = new MockERC20("A", "A");
        tB = new MockERC20("B", "B");
        tBridge = new MockERC20("C", "C");
        hub.addBridge(address(tBridge));
        assertTrue(hub.isBridgeToken(address(tBridge)), "fixture: the bridge is registered");
        for (uint256 i; i < MAX_LEGS; i++) {
            pools[0][i] = new RefusingPool(address(tA), address(tB));
            pools[1][i] = new RefusingPool(address(tA), address(tBridge));
        }
    }

    // ---- the route: n legs, each a refused concentrated pool, each with its own claim ----

    function _route(bool intoBridge, uint256 n, uint256 legAmt, uint256 legClaim)
        internal view returns (Route memory r)
    {
        address tOut = intoBridge ? address(tBridge) : address(tB);
        Leg[] memory legs = new Leg[](n);
        for (uint256 i; i < n; i++) {
            RefusingPool p = pools[intoBridge ? 1 : 0][i];
            legs[i] = Leg({pool: address(p), hooks: address(0), kind: BPC.KIND_V3, fee: 3000,
                tickSpacing: 0, zeroForOne: address(tA) == p.token0(), stable: false,
                amountIn: legAmt, expectedOut: legClaim, auxId: bytes32(0)});
        }
        Hop[] memory hops = new Hop[](1);
        hops[0] = Hop({tokenIn: address(tA), tokenOut: tOut, amountIn: legAmt * n,
            expectedOut: legClaim * n, legs: legs});
        r = Route({hops: hops, totalOut: legClaim * n, singleOut: legClaim * n, singleOutFloor: 0,
            expectedImpactBps: 0, confidenceWad: 0, estGas: 0, hasSurplus: false, isV4Bundle: false});
    }

    // ---- the oracle: the route funded as the Router funds it, on the Router's producers ----

    /// What the hop is funded with out of an order that covers the commitment `legSum`: the
    /// fee, where the calendar takes it on the input, comes off the order on min(order, legSum),
    /// rounded up, and the hop is then capped at its commitment (`Router._chargeHopFee`, the
    /// hop-0 cap). An order a fee above the commitment funds every leg in full.
    function _carry(bool intoBridge, uint256 legSum, uint256 order) internal pure returns (uint256 c) {
        c = intoBridge ? order : order - BPC.mulDivUp(legSum, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
        if (c > legSum) c = legSum;
    }

    /// The hop's gross output: every leg at its share of `carry`, priced on its own claim.
    function _hopOut(bool intoBridge, uint256 n, uint256 legAmt, uint256 legClaim, uint256 order)
        internal pure returns (uint256 out)
    {
        uint256 legIn = BPC.mulDiv(legAmt, _carry(intoBridge, legAmt * n, order), legAmt * n);
        for (uint256 i; i < n; i++) out += BPC.mulDiv(legClaim, legIn, legAmt);
    }

    /// The scalar: the gross output, less the fee where the calendar takes it on the output.
    function _expected(bool intoBridge, uint256 n, uint256 legAmt, uint256 legClaim, uint256 order)
        internal pure returns (uint256 out)
    {
        out = _hopOut(intoBridge, n, legAmt, legClaim, order);
        if (intoBridge) out -= BPC.mulDivUp(out, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
    }

    /// Whether `hopOut + slack` leaves uint256 for a single leg claiming `c` (monotone in `c`).
    function _sumLeavesUint256(bool intoBridge, uint256 c) internal pure returns (bool) {
        uint256 h = _hopOut(intoBridge, 1, AMOUNT_IN, c, AMOUNT_IN);
        return BPC.mulDiv(h, BPC.BPS - BPC.LEG_FLOOR_BPS, BPC.BPS) > type(uint256).max - h;
    }

    /// The first claim whose sum leaves uint256, by bisection on the monotone predicate.
    function _edge(bool intoBridge) internal pure returns (uint256 hi) {
        uint256 lo = 1;
        hi = type(uint256).max;
        require(!_sumLeavesUint256(intoBridge, lo) && _sumLeavesUint256(intoBridge, hi), "no edge");
        while (hi - lo > 1) {
            uint256 mid = lo + (hi - lo) / 2;
            if (_sumLeavesUint256(intoBridge, mid)) hi = mid; else lo = mid;
        }
    }

    function _exactOut(bool intoBridge, uint256 claim) internal returns (uint256 out) {
        Route memory r = _route(intoBridge, 1, AMOUNT_IN, claim);
        (, out) = quoter.previewRouteExact(r, AMOUNT_IN);
    }

    // ---- the edge, on both calendars ----

    function test_HopBudget_AtTheFirstSumPastUint256_IsAnswered_FeeOnInput() public {
        uint256 c = _edge(false);
        assertEq(_exactOut(false, c), _expected(false, 1, AMOUNT_IN, c, AMOUNT_IN),
            "the hop budget was asked as a sum that leaves uint256");
    }

    function test_HopBudget_AtTheFirstSumPastUint256_IsAnswered_FeeOnOutput() public {
        uint256 c = _edge(true);
        assertEq(_exactOut(true, c), _expected(true, 1, AMOUNT_IN, c, AMOUNT_IN),
            "the hop budget was asked as a sum that leaves uint256");
    }

    /// Control: one wei under the edge the sum fits, and the answer is the same producer's.
    function test_Control_HopBudget_OneWeiUnderTheEdge_IsAnswered_FeeOnInput() public {
        uint256 c = _edge(false) - 1;
        assertEq(_exactOut(false, c), _expected(false, 1, AMOUNT_IN, c, AMOUNT_IN), "control: the funded figure");
    }

    function test_Control_HopBudget_OneWeiUnderTheEdge_IsAnswered_FeeOnOutput() public {
        uint256 c = _edge(true) - 1;
        assertEq(_exactOut(true, c), _expected(true, 1, AMOUNT_IN, c, AMOUNT_IN), "control: the funded figure");
    }

    // ---- a refusal is not a figure: the largest claim, funded in full ----
    //
    // A leg funded with its whole amount is held to its whole claim: bound = claim. Since e300282
    // the walk told a refused leg by `bound == type(uint256).max`, which is also the bound of a
    // leg that claims that much: the door answered 0 for a route it prices a wei below. A refusal
    // is the pair (pays nothing, largest bound), which no answered leg is: an answered leg pays
    // at least ceil(bound * LEG_FLOOR_BPS / BPS), above 0 at that bound (`Quoter._underFloor` is
    // the floor, `Quoter._refused` reads the pair).
    // Red at c7a7898 and with the Quoter of e300282 (both `AClaimOfUint256Max` tests, 0 != the
    // figure). With the Quoter of 916bef6, the commit before e300282, only the fee-on-output test
    // is green: the fee-on-input one is red there too (1154678...943 != 1157920...935), on the
    // second collision of the same value, `_fundedOut` answering uint256.max for "the fee is on
    // the output", so a funded figure of that size was charged the output deduction ([rf-2]).
    // The two fuzz tests below are red with that Quoter as well. Measured 2026-12-10 with the
    // Quoter of each commit over this tree; the two controls, one wei under, are green at
    // c7a7898 and here. Mutants [rf-1], [rf-2].

    /// An order that covers the commitment and the fee on it: every leg is funded in full.
    uint256 constant FULL_ORDER = 2 * AMOUNT_IN;

    function _exactOutFull(bool intoBridge, uint256 claim) internal returns (uint256 out) {
        Route memory r = _route(intoBridge, 1, AMOUNT_IN, claim);
        (, out) = quoter.previewRouteExact(r, FULL_ORDER);
    }

    function test_AClaimOfUint256Max_FundedInFull_IsAFigure_FeeOnInput() public {
        uint256 c = type(uint256).max;
        assertEq(_carry(false, AMOUNT_IN, FULL_ORDER), AMOUNT_IN, "fixture: the leg is funded in full");
        assertEq(_exactOutFull(false, c), _expected(false, 1, AMOUNT_IN, c, FULL_ORDER),
            "a bound of uint256.max was read as the refusal");
    }

    function test_AClaimOfUint256Max_FundedInFull_IsAFigure_FeeOnOutput() public {
        uint256 c = type(uint256).max;
        assertEq(_carry(true, AMOUNT_IN, FULL_ORDER), AMOUNT_IN, "fixture: the leg is funded in full");
        assertEq(_exactOutFull(true, c), _expected(true, 1, AMOUNT_IN, c, FULL_ORDER),
            "a bound of uint256.max was read as the refusal");
    }

    function test_Control_AClaimOneWeiUnderUint256Max_IsAFigure_FeeOnInput() public {
        uint256 c = type(uint256).max - 1;
        assertEq(_exactOutFull(false, c), _expected(false, 1, AMOUNT_IN, c, FULL_ORDER), "control: the funded figure");
    }

    function test_Control_AClaimOneWeiUnderUint256Max_IsAFigure_FeeOnOutput() public {
        uint256 c = type(uint256).max - 1;
        assertEq(_exactOutFull(true, c), _expected(true, 1, AMOUNT_IN, c, FULL_ORDER), "control: the funded figure");
    }

    /// The family at the top of the range, where a refusal's number and a claim meet: one leg
    /// claiming uint256.max less 0..3 wei, whatever the seed (a blind draw of a uint256 reaches
    /// the top only by the fuzzer's edge bias). Same pre-registered failures F1..F3 as below.
    function testFuzz_TheLargestClaims_AreFigures(uint256 down, uint256 amountIn, bool intoBridge) public {
        uint256 claim = type(uint256).max - bound(down, 0, 3);
        amountIn = bound(amountIn, 1, 2 * AMOUNT_IN);
        Route memory r = _route(intoBridge, 1, AMOUNT_IN, claim);
        try quoter.previewRouteExact(r, amountIn) returns (Route memory, uint256 out) {
            assertLe(out, claim, "F2: the scalar exceeds the route's own claim");
            if (amountIn >= AMOUNT_IN)
                assertEq(out, _expected(intoBridge, 1, AMOUNT_IN, claim, amountIn), "F3: not the funded figure");
        } catch {
            fail("F1: the door reverted on its own arithmetic");
        }
    }

    // ---- the family, blind ----
    //
    // Pre-registered failures (written before the first run):
    //   F1 the door reverts, whatever the reason;
    //   F2 the scalar exceeds the sum of the legs' claims;
    //   F3 the order covers the commitment and the scalar is not the route funded as the Router
    //      funds it (`_expected`), to the wei.
    // The legs' claims are kept summable (n * claim <= uint256.max): past that the hop's own
    // output is not a uint256 and no scalar exists (the rule's limit, stated in the fix).
    function testFuzz_HopBudget_IsAskedInWholeNumbers(
        uint256 total, uint256 nSeed, uint256 amountIn, bool intoBridge
    ) public {
        uint256 n = bound(nSeed, 1, MAX_LEGS);
        uint256 legAmt = AMOUNT_IN / n;
        uint256 legClaim = bound(total, n, type(uint256).max) / n;
        amountIn = bound(amountIn, 1, 2 * AMOUNT_IN);
        Route memory r = _route(intoBridge, n, legAmt, legClaim);
        try quoter.previewRouteExact(r, amountIn) returns (Route memory, uint256 out) {
            assertLe(out, legClaim * n, "F2: the scalar exceeds the route's own claim");
            if (amountIn >= legAmt * n)
                assertEq(out, _expected(intoBridge, n, legAmt, legClaim, amountIn), "F3: not the funded figure");
        } catch {
            fail("F1: the door reverted on its own arithmetic");
        }
    }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// Red at 0d32d2f (caca-1130, root D-PO-4b; bounty uid 6175). A reserve pair that holds dust of
// the token being SOLD and real capital of the token being bought is not dust to the funnel
// (`Solver._dropDust` weighs a row by what it holds of tokenOut), so it takes a share of the
// order, that share is nearly all impact against its sell-side reserve, and the route's ceiling
// on one leg's measured impact (MAX_ROUTE_IMPACT_BPS) refused the whole route: SolverE(5) at
// the three doors for a pair whose honest pool was untouched. The same root as uid 3989
// (test/DestroyerLegAtBirth.t.sol), reached through the reserve instead of the fee.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../../src/BlazePhoenixSolver.sol";
import {BlazePhoenixQuoter} from "../../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixRouter} from "../../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Route, Leg, RoutePlan} from "../../src/BlazePhoenixCore.sol";
import {MockV2Pair} from "../mocks/MockV2Pair.sol";
import {MockV2Factory} from "../mocks/MockV2Factory.sol";

/// A plain token whose decimals are the test's to choose (MockERC20 pins 18).
contract DecToken {
    uint8 public immutable decimals;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(uint8 d) { decimals = d; }

    function mint(address to, uint256 a) external { balanceOf[to] += a; }
    function approve(address s, uint256 a) external returns (bool) { allowance[msg.sender][s] = a; return true; }
    function transfer(address to, uint256 a) external returns (bool) {
        balanceOf[msg.sender] -= a;
        balanceOf[to] += a;
        return true;
    }
    function transferFrom(address f, address to, uint256 a) external returns (bool) {
        if (allowance[f][msg.sender] != type(uint256).max) allowance[f][msg.sender] -= a;
        balanceOf[f] -= a;
        balanceOf[to] += a;
        return true;
    }
}

contract ASellSideDustPoolDoesNotSilenceItsPairTest is Test {
    uint16 internal constant MAX_ROUTE_IMPACT_BPS = 9_000; // Solver's, restated: the test reads the number it guards

    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    BlazePhoenixQuoter quoter;
    BlazePhoenixRouter router;
    DecToken A;   // sold
    DecToken B;   // bought, 18 decimals
    MockV2Pair live;
    address user = address(0xBEEF);
    uint256 unitA;      // one whole A
    uint256 amountIn;   // 100 A
    uint256 constant RB = 100_000e18;

    /// outV2(100e18, 100_000e18, 100_000e18, 30 bps): the live pool's own curve at 18 decimals.
    uint256 constant LIVE_18 = 99_600_698_103_990_321_649;

    function _world(uint8 decA) internal {
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(0));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        quoter = new BlazePhoenixQuoter(address(hub), address(solver));
        router = new BlazePhoenixRouter(address(hub), address(solver), address(this), address(0xFEE1), address(0xFEE2));
        hub.setRoles(address(router), address(solver), address(quoter));
        A = new DecToken(decA);
        B = new DecToken(18);
        unitA = 10 ** uint256(decA);
        amountIn = 100 * unitA;
        A.mint(user, 1_000_000 * unitA);
        live = _pair(100_000 * unitA, RB);
        hub.seedPool(address(live), BPC.KIND_V2, 30, address(0), address(A), address(B));
        vm.prank(user);
        A.approve(address(router), type(uint256).max);
    }

    /// A pair holding `rA` of A and `rB` of B, reserves declared as held.
    function _pair(uint256 rA, uint256 rB) internal returns (MockV2Pair p) {
        p = new MockV2Pair(address(A), address(B));
        A.mint(address(p), rA);
        B.mint(address(p), rB);
        if (address(A) < address(B)) p.setReserves(uint112(rA), uint112(rB));
        else p.setReserves(uint112(rB), uint112(rA));
    }

    /// The pair listed the permissionless way: a V2 factory the Hub scans answers with it.
    function _listByFactory(MockV2Pair p) internal {
        MockV2Factory f = new MockV2Factory();
        hub.addFactory(address(f), BPC.KIND_V2, 0, bytes32(0), new uint24[](0), new int24[](0));
        f.setPair(address(A), address(B), address(p));
    }

    function _listBySeed(MockV2Pair p) internal {
        hub.seedPool(address(p), BPC.KIND_V2, 30, address(0), address(A), address(B));
    }

    function _liveAlone() internal view returns (uint256) {
        // x*y=k with 30 bps on the input, floor: the pair's own arithmetic
        uint256 aFee = amountIn * 9_970;
        return aFee * RB / (100_000 * unitA * 10_000 + aFee);
    }

    function _reserveIn(address pool) internal view returns (uint256) {
        (uint112 r0, uint112 r1,) = MockV2Pair(pool).getReserves();
        return address(A) < address(B) ? r0 : r1;
    }

    /// The pair still has a route, it pays at least what the honest pool alone pays, and no leg
    /// of it is a destroyer (the ceiling the Solver refuses on, asked of every leg).
    function _assertStillRoutes(string memory what) internal view {
        (bool ok, bytes memory ret) = address(solver).staticcall(
            abi.encodeCall(BlazePhoenixSolver.findBestRoutePlan, (address(A), address(B), amountIn)));
        assertTrue(ok, string.concat(what, ": the pair lost its route (SolverE)"));
        Route memory r = abi.decode(ret, (RoutePlan)).best;
        assertGe(r.totalOut, _liveAlone(), string.concat(what, ": pays less than the honest pool alone"));
        Leg[] memory legs = r.hops[0].legs;
        for (uint256 i; i < legs.length; ++i) {
            assertLt(BPC.impactV2Bps(legs[i].amountIn, _reserveIn(legs[i].pool)), MAX_ROUTE_IMPACT_BPS,
                string.concat(what, ": a destroyer leg was routed"));
        }
    }

    // ------------------------------------------------------------------ controls

    function test_Control_TheHonestPoolAloneQuotesItsOwnCurve() public {
        _world(18);
        assertEq(_liveAlone(), LIVE_18, "the oracle is the pair's curve");
        assertEq(solver.findBestRoutePlan(address(A), address(B), amountIn).best.totalOut, LIVE_18);
    }

    /// Dust on the BUY side is dust to the funnel and always was: dropped, the pair quotes.
    function test_Control_ABuySideDustPoolIsDroppedAndThePairQuotes() public {
        _world(18);
        _listByFactory(_pair(100_000 * unitA, 1));
        assertEq(solver.findBestRoutePlan(address(A), address(B), amountIn).best.totalOut, LIVE_18);
    }

    // ------------------------------------------------------------------ the root

    /// One wei of the sold token against real capital of the bought one, listed by a factory.
    function test_AFactoryPoolOfOneWeiOnTheSellSide_ThePairStillQuotes() public {
        _world(18);
        _listByFactory(_pair(1, RB));
        _assertStillRoutes("factory, 1 wei");
    }

    /// Two honest pools keep a split of two once the dust leg has left it, so the split's door
    /// runs and quotes the dust pool alone at full size (it pays the most by far): it must not
    /// be the single the hop collapses to. Both listing doors.
    function test_TwoHonestPoolsAndASellSideDustPool_TheDoorDoesNotChooseTheDestroyer() public {
        for (uint256 door; door < 2; ++door) {
            _world(18);
            _listBySeed(_pair(100_000 * unitA, RB));
            MockV2Pair dust = _pair(1, RB);
            if (door == 0) _listByFactory(dust); else _listBySeed(dust);
            _assertStillRoutes(door == 0 ? "two honest, factory, 1 wei" : "two honest, seeded, 1 wei");
        }
    }

    /// The destroyer's weight leaves with it: two equal honest pools then share the order in
    /// halves, to the wei (a weight left in the sum would hand the first less than the second).
    function test_TwoEqualHonestPoolsAndASellSideDustPool_TheOrderIsSharedInHalves() public {
        _world(18);
        _listBySeed(_pair(100_000 * unitA, RB));
        _listByFactory(_pair(1, RB));
        Leg[] memory legs = solver.findBestRoutePlan(address(A), address(B), amountIn).best.hops[0].legs;
        assertEq(legs.length, 2, "the two honest pools, and only them");
        assertEq(legs[0].amountIn, amountIn / 2, "half");
        assertEq(legs[1].amountIn, amountIn / 2, "half");
    }

    /// The same pool at the canonical on-chain door and at the Quoter's: both still answer, and
    /// the fill delivers at least what it delivers with the dust pool absent.
    function test_AFactoryPoolOfOneWeiOnTheSellSide_TheDoorsStillFill() public {
        _world(18);
        uint256 snap = vm.snapshotState();
        vm.prank(user);
        uint256 without = router.swapBestExactIn(address(A), address(B), amountIn, 1, user, block.timestamp + 120);
        vm.revertToState(snap);

        MockV2Pair dust = _pair(1, RB);
        _listByFactory(dust);
        (, uint256 previewed) = quoter.previewPlanExact(address(A), address(B), amountIn);
        assertGt(previewed, 0, "the Quoter door answers");
        vm.prank(user);
        uint256 got = router.swapBestExactIn(address(A), address(B), amountIn, 1, user, block.timestamp + 120);
        assertGe(got, without, "the fill is no worse than without the dust pool");
    }

    /// Ranges x vectors x decimals: sell-side reserves from one wei to past the reported cliff
    /// (one whole token, +1000 wei), listed by a factory and by the registry, at 6, 8 and 18
    /// decimals of the sold token. Every point keeps the pair's route.
    function test_SellSideDustAtEveryRangeDoorAndDecimals_ThePairStillQuotes() public {
        uint8[3] memory decs = [uint8(6), 8, 18];
        uint256 points;
        for (uint256 d; d < 3; ++d) {
            _world(decs[d]);
            uint256[7] memory rs = [uint256(1), 2, 1_000, unitA / 10, unitA, unitA + 1_000, 11 * unitA / 10];
            for (uint256 i; i < 7; ++i) {
                for (uint256 door; door < 2; ++door) {
                    uint256 snap = vm.snapshotState();
                    MockV2Pair dust = _pair(rs[i], RB);
                    if (door == 0) _listByFactory(dust); else _listBySeed(dust);
                    _assertStillRoutes(string.concat(
                        "dec ", vm.toString(decs[d]), " rIn ", vm.toString(rs[i]), door == 0 ? " factory" : " seeded"));
                    vm.revertToState(snap);
                    ++points;
                }
            }
        }
        assertEq(points, 42, "every point ran");
    }
}

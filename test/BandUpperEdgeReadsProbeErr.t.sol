// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

// THE BAND'S UPPER EDGE READS THE PROBE'S BOUND e*, NEVER THE ORDER'S e*_o (uid 6295, residual).
//
// Two questions, two numbers (SHARED_QUANTITIES.md, `err` and `errOrder`):
//   below:  "is this row worth keeping beside the base's fill of the WHOLE order?"  -> e*_o
//   above:  "can an honest market at rest put this row's CLAIM beside the base's?"   -> e*
// e*_o says how far the base's own fill falls under its price. It witnesses nothing about a
// claim somebody else makes above the base. Widening the upper edge by it (the proposal
// "EQ-B2", DESENHO-MEDIUM-1201) lets a row nobody measures, priced anywhere inside the thin
// base's order impact, into the plan: the gate then seats the highest promise, and a row that
// promises and does not pay reverts the order. Capital at risk for the liar: none.
//
// State of these tests at 0bdaabd (mythos/v4walk-1130): green. They pin the reader of the edge;
// the mutant "the upper edge reads e*_o" (mutants.py) must turn the first three red.
// `test_cost_*` pins the price of that choice: an honest row no factory vouches for, above a
// thin base, is dropped (the declared limit of bounty #85, Bounty1013BandVoteIsVouched.t.sol).

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixQuoter} from "../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixCore as BPC, Route, Hop, Leg, RoutePlan} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV2Pair} from "./mocks/MockV2Pair.sol";
import {MockOriginFactory, Origin} from "./mocks/MockOriginFactory.sol";

/// @notice A reserves-shaped row that holds what it states and can stop paying: while open it
///         pays what the Router computes and re-syncs; once closed its figure stays and `swap`
///         reverts. The owner takes everything back: nothing it holds is ever at risk.
contract ClosablePair {
    address public token0;
    address public token1;
    address public owner;
    uint112 public reserve0;
    uint112 public reserve1;
    bool public closed;

    constructor(address a, address b) {
        (token0, token1) = a < b ? (a, b) : (b, a);
        owner = msg.sender;
    }

    function sync() public {
        reserve0 = uint112(MockERC20(token0).balanceOf(address(this)));
        reserve1 = uint112(MockERC20(token1).balanceOf(address(this)));
    }

    function close() external {
        require(msg.sender == owner, "only owner");
        closed = true;
    }

    function getReserves() external view returns (uint112, uint112, uint32) {
        return (reserve0, reserve1, uint32(block.timestamp));
    }

    function swap(uint256 a0, uint256 a1, address to, bytes calldata) external {
        require(!closed, "closed");
        if (a0 > 0) MockERC20(token0).transfer(to, a0);
        if (a1 > 0) MockERC20(token1).transfer(to, a1);
        sync();
    }
}

contract BandUpperEdgeReadsProbeErrTest is Test {
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    BlazePhoenixRouter router;
    BlazePhoenixQuoter quoter;
    MockERC20 tA;
    MockERC20 tB;

    address constant SWAPPER = address(0xA77AC);
    address constant USER = address(0xBEEF);
    uint256 constant ORDER = 100e18;
    uint256 constant DEEP = 4_500e18;

    function setUp() public {
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(0));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        router = new BlazePhoenixRouter(address(hub), address(solver), address(this), address(0xFEE1), address(0xFEE2));
        quoter = new BlazePhoenixQuoter(address(hub), address(solver));
        hub.setRoles(address(router), address(solver), address(quoter));
        tA = new MockERC20("A", "A");
        tB = new MockERC20("B", "B");
    }

    function _other(address t) internal view returns (address) {
        return t == address(tA) ? address(tB) : address(tA);
    }

    /// @dev x*y=k at 30 bps: the oracle's figure, computed here and not by the code under test.
    function _cp(uint256 x, uint256 rIn, uint256 rOut) internal pure returns (uint256) {
        uint256 xf = x * 9_970;
        return xf * rOut / (rIn * 10_000 + xf);
    }

    function _route1(address pool, address tIn, uint256 amt, uint256 exp) internal view returns (Route memory r) {
        Leg[] memory legs = new Leg[](1);
        legs[0] = Leg({
            pool: pool, hooks: address(0), kind: BPC.KIND_V2, fee: 30, tickSpacing: 0,
            zeroForOne: MockV2Pair(pool).token0() == tIn, stable: false, amountIn: amt, expectedOut: exp,
            auxId: bytes32(0)
        });
        Hop[] memory hops = new Hop[](1);
        hops[0] = Hop({tokenIn: tIn, tokenOut: _other(tIn), amountIn: amt, expectedOut: exp, legs: legs});
        r = Route({hops: hops, totalOut: exp, singleOut: exp, singleOutFloor: 1, expectedImpactBps: 0,
            confidenceWad: 0, estGas: 0, hasSurplus: true, isV4Bundle: false});
    }

    /// @dev The curated thin base: the one row that votes.
    function _base(address tIn, uint256 side) internal returns (MockV2Pair p) {
        p = new MockV2Pair(address(tA), address(tB));
        MockERC20(tIn).mint(address(p), side);
        MockERC20(_other(tIn)).mint(address(p), side);
        p.setReserves(uint112(side), uint112(side));
        hub.seedPool(address(p), BPC.KIND_V2, 30, address(0), address(tA), address(tB));
    }

    /// @dev A deep row `premiumBps` above the base that no factory vouches for: seated by a swap
    ///      (tier 2), then forgotten by its origin. The route is built before the prank.
    function _unvouchedAbove(address tIn, uint256 premiumBps) internal returns (ClosablePair p) {
        p = new ClosablePair(address(tA), address(tB));
        MockERC20(tIn).mint(address(p), DEEP);
        MockERC20(_other(tIn)).mint(address(p), DEEP * premiumBps / 10_000);
        p.sync();
        MockOriginFactory f = Origin.wire(hub, address(p), address(tA), address(tB), BPC.KIND_V2, 30);
        uint256 dust = DEEP / 1_000_000;
        Route memory r = _route1(address(p), tIn, dust, 1);
        MockERC20(tIn).mint(SWAPPER, dust);
        vm.startPrank(SWAPPER);
        MockERC20(tIn).approve(address(router), dust);
        router.swapExactIn(r, dust, 1, SWAPPER, block.timestamp + 1);
        vm.stopPrank();
        f.forget();
    }

    function _uses(RoutePlan memory plan, address pool) internal pure returns (bool) {
        for (uint256 l; l < plan.best.hops[0].legs.length; ++l) {
            if (plan.best.hops[0].legs[l].pool == pool) return true;
        }
        return false;
    }

    function _exec(Route memory r, address tIn) internal returns (uint256 got) {
        MockERC20(tIn).mint(USER, ORDER);
        uint256 b0 = MockERC20(_other(tIn)).balanceOf(USER);
        vm.startPrank(USER);
        MockERC20(tIn).approve(address(router), ORDER);
        router.swapExactIn(r, ORDER, 1, USER, block.timestamp + 1);
        vm.stopPrank();
        got = MockERC20(_other(tIn)).balanceOf(USER) - b0;
    }

    /// @dev The scene: a thin honest base, and above it a deep row that states a price inside
    ///      the base's ORDER impact (e*_o = ORDER / (side + ORDER), 14% to 25% here) and outside
    ///      its probe edge, then stops paying.
    function _closedRowAbove(bool flip, uint256 premiumBps, uint256 side) internal {
        address tIn = flip ? address(tB) : address(tA);
        MockV2Pair base = _base(tIn, side);
        ClosablePair liar = _unvouchedAbove(tIn, premiumBps);
        liar.close();
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, _other(tIn), ORDER);
        assertFalse(_uses(plan, address(liar)), "a closed row nobody measures is in the plan");
        // The oracle goes through the same door as the plan (the Router's own deductions apply
        // to both): the honest base alone, executed, then rolled back.
        Route memory one = _route1(address(base), tIn, ORDER, _cp(ORDER, side, side));
        uint256 snap = vm.snapshotState();
        uint256 alone = _exec(one, tIn);
        vm.revertToState(snap);
        uint256 got = _exec(plan.best, tIn);
        assertGe(got, alone, "the order fills at least as the honest base alone");
    }

    function test_AClosedRowInsideTheBasesOrderImpactStaysOutOfThePlan() public {
        _closedRowAbove(false, 11_000, 500e18);
    }

    function test_AClosedRowInsideTheBasesOrderImpactStaysOutOfThePlan_OtherTokenOrder() public {
        _closedRowAbove(true, 11_000, 500e18);
    }

    /// forge-config: default.fuzz.runs = 32
    function testFuzz_NoUnmeasuredClaimAboveTheProbeEdgeEntersThePlan(uint256 premiumBps, uint256 side, bool flip)
        public
    {
        // 1 / (1 - e*_o) >= 1.166 on this range: every premium drawn is inside the order's width.
        _closedRowAbove(flip, bound(premiumBps, 10_150, 11_500), bound(side, 300e18, 600e18));
    }

    /// @notice THE PRICE OF THE CHOICE, measured: the same row, honest and open, is dropped too.
    ///         The order fills on the thin base and leaves this much on the table.
    function test_cost_AnHonestUnvouchedRowAboveAThinBaseIsDropped() public {
        address tIn = address(tA);
        _base(tIn, 500e18);
        ClosablePair honest = _unvouchedAbove(tIn, 10_300);
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, address(tB), ORDER);
        assertFalse(_uses(plan, address(honest)), "cost pin: the unvouched row above the base is dropped");
        uint256 dust = DEEP / 1_000_000;
        uint256 alone = _cp(ORDER, DEEP + dust, MockERC20(address(tB)).balanceOf(address(honest)));
        uint256 got = _exec(plan.best, tIn);
        emit log_named_uint("plan delivers", got);
        emit log_named_uint("dropped row alone would deliver", alone);
        emit log_named_uint("left on the table (bps)", (alone - got) * 10_000 / alone);
        assertLt(got, alone, "cost pin: the order fills under the dropped row");
    }
}

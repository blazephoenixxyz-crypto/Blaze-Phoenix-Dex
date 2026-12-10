// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {Test, console2} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC, RoutePlan, Leg} from "src/BlazePhoenixCore.sol";
import {BlazePhoenixHub} from "src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "src/BlazePhoenixSolver.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV4TickManager} from "./mocks/MockV4TickManager.sol";

/// @title S2 on the weight: one-wei positions under the price move no wei of the split
/// @notice Green at 010d2e9; red with the mutant [eqw-3] (the weight of a singleton book taken as
///         d*h/v with no floor at the declared side d: two one-wei positions under the price cut
///         the funnel's two stretches short and took up to 2.72 % of the order from the honest
///         book in the band and 4.60 % above it, measured at c39).
///         A wide book (L 1e24) and an honest one (L 5e23, full range). The oracle is what the
///         plan SENDS the honest book, read off the plan's legs, never the Solver's promise.
///         The invariant carries no threshold: the share is equal to the wei, at 1u..6u.
/// @dev    u = the input that walks the honest book from tick 584 down to tick 0.
contract OneWeiPositionsDoNotMoveTheSplitTest is Test {
    MockV4TickManager mgr;
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    address t0;
    address t1;

    uint24 constant FEE_W = 3000;
    int24 constant TS_W = 60;
    uint24 constant FEE_B = 500;
    int24 constant TS_B = 10;
    uint128 constant L_W = 1e24;
    uint128 constant L_H = 5e23;

    function setUp() public {
        mgr = new MockV4TickManager();
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(mgr));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        MockERC20 a = new MockERC20("A", "A");
        MockERC20 b = new MockERC20("B", "B");
        (t0, t1) = address(a) < address(b) ? (address(a), address(b)) : (address(b), address(a));
        MockERC20(t0).mint(address(mgr), 1e30);
        MockERC20(t1).mint(address(mgr), 1e30);
    }

    function _pidW() internal view returns (bytes32) { return BPC.computeV4PoolId(t0, t1, FEE_W, TS_W, address(0)); }
    function _pidB() internal view returns (bytes32) { return BPC.computeV4PoolId(t0, t1, FEE_B, TS_B, address(0)); }

    function _books(int24 tick) internal {
        mgr.initialize(_pidW(), mgr.sqrtAt(0), 0, FEE_W);
        mgr.addPosition(_pidW(), -887220, 887220, TS_W, L_W);
        hub.seedPool(address(uint160(uint256(_pidW()))), BPC.KIND_V4, FEE_W, address(0), t0, t1);
        mgr.initialize(_pidB(), mgr.sqrtAt(tick), tick, FEE_B);
        mgr.addPosition(_pidB(), -887270, 887270, TS_B, L_H);
        hub.seedPool(address(uint160(uint256(_pidB()))), BPC.KIND_V4, FEE_B, address(0), t0, t1);
    }

    function _unit() internal view returns (uint256) {
        return BPC.mulDiv(L_H, 1 << 96, mgr.sqrtAt(0)) - BPC.mulDiv(L_H, 1 << 96, mgr.sqrtAt(584));
    }

    /// What the plan sends each book, and what the two books pay for it by `specSwap`.
    function _fill(uint256 amt) internal view returns (uint256 wIn, uint256 bIn, uint256 got) {
        RoutePlan memory plan = solver.findBestRoutePlan(t0, t1, amt);
        assertGt(plan.best.hops.length, 0, "a route must exist");
        address wide = address(uint160(uint256(_pidW())));
        address book = address(uint160(uint256(_pidB())));
        for (uint256 h; h < plan.best.hops.length; h++) {
            for (uint256 l; l < plan.best.hops[h].legs.length; l++) {
                Leg memory lg = plan.best.hops[h].legs[l];
                if (lg.pool == wide) wIn += lg.amountIn;
                if (lg.pool == book) bIn += lg.amountIn;
            }
        }
        uint256 o;
        if (wIn != 0) (, got, , , ) = mgr.specSwap(_pidW(), wIn, FEE_W, TS_W, true);
        if (bIn != 0) (, o, , , ) = mgr.specSwap(_pidB(), bIn, FEE_B, TS_B, true);
        got += o;
    }

    function _sweep(string memory tag) internal view returns (uint256[6] memory got, uint256[6] memory bIn) {
        uint256 u = _unit();
        for (uint256 k; k < 6; k++) {
            uint256 w;
            (w, bIn[k], got[k]) = _fill((k + 1) * u);
            console2.log(string.concat("s2\t", tag, "\t", vm.toString(k + 1), "\t", vm.toString(w), "\t", vm.toString(bIn[k])), got[k]);
        }
    }

    /// S2 on the weight: two one-wei positions under the price cut the funnel's two stretches
    /// short. They add no liquidity at the price and must move no wei of the split.
    function _dustMovesNoWei(int24 tick, int24 under, string memory tag) internal {
        _books(tick);
        (, uint256[6] memory clean) = _sweep(string.concat(tag, "\tclean"));
        mgr.addPosition(_pidB(), under - TS_B, under, TS_B, 1);
        mgr.addPosition(_pidB(), under - 2 * TS_B, under - TS_B, TS_B, 1);
        (, uint256[6] memory cut) = _sweep(string.concat(tag, "\tcut"));
        for (uint256 k; k < 6; k++) assertEq(cut[k], clean[k], "one-wei positions under the price moved the book's share");
    }

    function test_S2_InBand_OneWeiPositionsUnderThePriceMoveNoWeiOfTheSplit() public {
        _dustMovesNoWei(4, 0, "s2in");
    }

    function test_S2_AboveBand_OneWeiPositionsUnderThePriceMoveNoWeiOfTheSplit() public {
        _dustMovesNoWei(584, 580, "s2out");
    }
}

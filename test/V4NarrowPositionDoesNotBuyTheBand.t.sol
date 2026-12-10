// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {Test, console2} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC, RoutePlan, Leg} from "src/BlazePhoenixCore.sol";
import {BlazePhoenixHub} from "src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "src/BlazePhoenixSolver.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV4TickManager} from "./mocks/MockV4TickManager.sol";

/// @notice A one-spacing position stacked on an honest singleton book does not buy that book
///         the band: the book votes with the share of its virtual output side it holds
///         (`v4HeldShare`), so a position with 100x the honest liquidity and almost nothing
///         held moves the vote by what it holds, not by what it declares. Measurement, not a
///         fix: green at 66b499b; the held-share guard's mutant (`Core:2607`) turns the
///         band test red.
///         RESEATED 2026-12-10 (red from 09ef02e to 1a60a0a, "control: ... 0 != 1e21"): a
///         hook-free book above the base is a row the contract measures and it stays whatever
///         the base is (`BlazePhoenixMath._measuredAbove`), so the plan's legs stopped showing
///         where the base sits. The band test keeps its four assertions on the same two books
///         with the honest one behind a listed hook, a row the upper edge still judges; the
///         measured twins state what holds for the hook-free book: it stays with and without
///         the position, the order is paid no less, and the wide book is not taken out of an
///         order that needs it.
/// @dev    The book shape this file adds to V4MedianMassIsHeld (a separate narrow pool) is the
///         SAME pool: honest full-range liquidity plus the attacker's range around the price.
///         Oracles, independent of the Solver: the band is read from the plan's own legs; what
///         a leg pays is the mock's `specSwap`, the walk its `swap` settles.
///         Ledger lines (`ledger\t...`) feed docs/assurance/v4-narrow.tsv: the narrow book's
///         allocation share and held share, in ppm, with and without the position. The owner
///         decides any number on allocation scaling from those two figures.
contract V4NarrowPositionDoesNotBuyTheBandTest is Test {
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
    uint128 constant L_H = 5e23; // the honest book: half the wide one
    uint256 constant AMT = 1e21;
    /// A listed hook whose address bits enter no swap callback and alter no delta (bit 12,
    /// after-initialize). Codeless: its live codehash is zero and the pin records zero.
    address constant HOOK = address(uint160(0x1000));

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

    function _wide() internal returns (address) {
        bytes32 pid = BPC.computeV4PoolId(t0, t1, FEE_W, TS_W, address(0));
        mgr.initialize(pid, mgr.sqrtAt(0), 0, FEE_W);
        mgr.addPosition(pid, -887220, 887220, TS_W, L_W);
        hub.seedPool(address(uint160(uint256(pid))), BPC.KIND_V4, FEE_W, address(0), t0, t1);
        return address(uint160(uint256(pid)));
    }

    /// The honest book at `tick`, full range, L_H. With no hook it is a row the contract
    /// measures; behind the listed HOOK it is a row the contract models.
    function _honest(int24 tick, address hook) internal returns (address) {
        bytes32 pid = _pid(hook);
        mgr.initialize(pid, mgr.sqrtAt(tick), tick, FEE_B);
        mgr.addPosition(pid, -887270, 887270, TS_B, L_H);
        if (hook == address(0)) {
            hub.seedPool(address(uint160(uint256(pid))), BPC.KIND_V4, FEE_B, address(0), t0, t1);
        } else {
            hub.allowHook(hook, true);
            hub.addV4(t0, t1, FEE_B, TS_B, hook);
        }
        return address(uint160(uint256(pid)));
    }

    /// The attacker: one spacing around the price, 100x the honest liquidity.
    function _stack(int24 lower, address hook) internal {
        mgr.addPosition(_pid(hook), lower, lower + TS_B, TS_B, 100 * L_H);
    }

    function _pid(address hook) internal view returns (bytes32) {
        return BPC.computeV4PoolId(t0, t1, FEE_B, TS_B, hook);
    }

    function _plan() internal view returns (RoutePlan memory) {
        return _planOf(AMT);
    }

    function _planOf(uint256 amt) internal view returns (RoutePlan memory plan) {
        plan = solver.findBestRoutePlan(t0, t1, amt);
        assertGt(plan.best.hops.length, 0, "a route must exist");
    }

    /// What the two books pay for what the plan sends each, by the mock's `specSwap`: the
    /// order's fill, independent of the Solver's promise.
    function _paid(uint256 wIn, uint256 bIn, address hook) internal view returns (uint256 got) {
        if (wIn != 0) {
            (, got, , , ) =
                mgr.specSwap(BPC.computeV4PoolId(t0, t1, FEE_W, TS_W, address(0)), wIn, FEE_W, TS_W, true);
        }
        if (bIn != 0) {
            (, uint256 o, , , ) = mgr.specSwap(_pid(hook), bIn, FEE_B, TS_B, true);
            got += o;
        }
    }

    function _split(RoutePlan memory plan, address wide, address book)
        internal view returns (uint256 wIn, uint256 bIn)
    {
        for (uint256 h; h < plan.best.hops.length; h++) {
            for (uint256 l; l < plan.best.hops[h].legs.length; l++) {
                Leg memory lg = plan.best.hops[h].legs[l];
                if (lg.pool == wide) wIn += lg.amountIn;
                if (lg.pool == book) bIn += lg.amountIn;
            }
        }
    }

    /// (iii) every leg on the stacked book pays at least what it promised, by the mock's swap.
    function _legsPay(RoutePlan memory plan, address book, address hook) internal view {
        for (uint256 h; h < plan.best.hops.length; h++) {
            for (uint256 l; l < plan.best.hops[h].legs.length; l++) {
                Leg memory lg = plan.best.hops[h].legs[l];
                if (lg.pool != book || lg.amountIn == 0) continue;
                (, uint256 paid, , , ) = mgr.specSwap(_pid(hook), lg.amountIn, FEE_B, TS_B, lg.zeroForOne);
                assertLe(lg.expectedOut, paid, "the leg promises no more than the book pays");
            }
        }
    }

    function _ledger(string memory cell, RoutePlan memory plan, address wide, address book) internal view {
        _ledgerOf(cell, plan, wide, book, address(0));
    }

    function _ledgerOf(string memory cell, RoutePlan memory plan, address wide, address book, address hook)
        internal view
    {
        (uint256 wIn, uint256 bIn) = _split(plan, wide, book);
        (uint160 sp, ) = mgr.slot0(_pid(hook));
        uint128 liq = mgr.liquidity(_pid(hook));
        uint256 d = BPC.depthFromL18(liq, sp, 18, 18);
        uint256 held = BPC.v4HeldShare(address(mgr), _pid(hook), TS_B, true, d, type(uint256).max);
        console2.log(string.concat(
            "ledger\t", cell, "\t", vm.toString(uint256(liq)), "\t", vm.toString(d), "\t", vm.toString(held), "\t",
            vm.toString(BPC.mulDiv(held, 1e6, d)), "\t", vm.toString(BPC.mulDiv(bIn, 1e6, AMT)), "\t",
            vm.toString(wIn), "\t", vm.toString(bIn), "\t", vm.toString(plan.best.totalOut)
        ));
    }

    /// (i) Out of band: the honest book sits ~6% above the wide one and holds less of its
    /// mass. Stacking the narrow position on it declares 50x the wide book's depth; the set
    /// the band keeps is unchanged. The book is behind a listed hook: a row the contract only
    /// models, so the band's upper edge judges it and the legs show where the base sits (a
    /// hook-free book stays above any base, see the twins below).
    function test_aStackedNarrowPositionDoesNotBuyTheBand() public {
        address wide = _wide();
        address book = _honest(584, HOOK);
        console2.log("ledger\tcell\tliq\tdepth\theld_share\theld_share_narrow_ppm\tpsi_share_narrow_ppm\twide_in\tbook_in\ttotal_out");
        RoutePlan memory p0 = _plan();
        (uint256 w0, uint256 b0) = _split(p0, wide, book);
        _ledgerOf("out_without", p0, wide, book, HOOK);
        assertEq(w0, AMT, "control: the wide book sets the base and takes the whole order");
        assertEq(b0, 0, "control: the honest book is outside the band");

        _stack(580, HOOK);
        (uint160 sp, ) = mgr.slot0(_pid(HOOK));
        assertGt(
            BPC.depthFromL18(mgr.liquidity(_pid(HOOK)), sp, 18, 18),
            10 * BPC.depthFromL18(L_W, mgr.sqrtAt(0), 18, 18),
            "fixture: the stacked book declares > 10x the wide depth"
        );
        RoutePlan memory p1 = _plan();
        (uint256 w1, uint256 b1) = _split(p1, wide, book);
        _ledgerOf("out_with", p1, wide, book, HOOK);
        assertEq(w1, AMT, "the stacked position does not move the base");
        assertEq(b1, 0, "the stacked book stays outside the band");
    }

    /// (i), measured twin. The same two books with no hook: the honest book's figure is walked
    /// in the PoolManager, so it stays above the base (`_measuredAbove`) and the order reaches
    /// it, with the position and without. The oracle is the mock's swap: the order is paid
    /// more than the wide book alone pays, the position never pays it less, and every leg on
    /// the book pays what it promised. Red when the measured row is judged by the upper edge
    /// again (`kept |= _measuredAbove` deleted): the order fills on the wide book alone.
    function test_aStackedNarrowPositionOnAMeasuredBookPaysTheOrderNoLess() public {
        address wide = _wide();
        address book = _honest(584, address(0));
        (, uint256 wideAlone, , , ) =
            mgr.specSwap(BPC.computeV4PoolId(t0, t1, FEE_W, TS_W, address(0)), AMT, FEE_W, TS_W, true);
        RoutePlan memory p0 = _plan();
        (uint256 w0, uint256 b0) = _split(p0, wide, book);
        uint256 g0 = _paid(w0, b0, address(0));
        _ledger("measured_without", p0, wide, book);

        _stack(580, address(0));
        RoutePlan memory p1 = _plan();
        (uint256 w1, uint256 b1) = _split(p1, wide, book);
        uint256 g1 = _paid(w1, b1, address(0));
        _ledger("measured_with", p1, wide, book);
        console2.log("paid\twide_alone\twithout\twith", wideAlone, g0, g1);

        assertGt(g0, wideAlone, "the measured book above the base was dropped: the order filled on the wide book alone");
        assertEq(w0 + b0, AMT, "the two books take the whole order");
        _legsPay(p0, book, address(0));
        assertGe(g1, g0, "the stacked position on a measured book never pays the order less");
        assertEq(w1 + b1, AMT, "the two books take the whole order, stacked");
        _legsPay(p1, book, address(0));
    }

    /// (i), measured twin at an order the book cannot fill alone: BIG is three times the input
    /// that walks the honest book from its price down to the wide book's,
    /// L_H * (1/sqrtP_wide - 1/sqrtP_book), the first multiple at which the honest plan feeds
    /// the wide book (at twice it the plan is the book alone; the fixture line asserts it). What a
    /// moved base still decides is the LOWER edge: a base on the stacked book leaves the wide
    /// book, ~6% under it, out of the band. The position does not take the wide book out of
    /// the order, and the order is paid no less. Red under the held-share guard's mutant.
    function test_aStackedNarrowPositionDoesNotTakeTheWideBookOutOfTheOrder() public {
        address wide = _wide();
        address book = _honest(584, address(0));
        uint256 big = 3 * (BPC.mulDiv(L_H, 1 << 96, mgr.sqrtAt(0)) - BPC.mulDiv(L_H, 1 << 96, mgr.sqrtAt(584)));
        RoutePlan memory p0 = _planOf(big);
        (uint256 w0, uint256 b0) = _split(p0, wide, book);
        uint256 g0 = _paid(w0, b0, address(0));

        _stack(580, address(0));
        RoutePlan memory p1 = _planOf(big);
        (uint256 w1, uint256 b1) = _split(p1, wide, book);
        uint256 g1 = _paid(w1, b1, address(0));
        console2.log("big\twithout\twide_in\tbook_in\tpaid", w0, b0, g0);
        console2.log("big\twith\twide_in\tbook_in\tpaid", w1, b1, g1);

        assertGt(w0, 0, "fixture: the honest plan feeds the wide book");
        assertGt(w1, 0, "the stacked position took the wide book out of the order");
        assertGe(g1, g0, "the stacked position paid the large order less");
    }

    /// (iii)+(iv) In band: the honest book at the wide book's price. The stacked position is
    /// real liquidity at the price, so the user is paid at least as much as without it, and
    /// every leg on the book pays what it promised.
    function test_aStackedNarrowPositionInBandPaysWhatItPromises() public {
        address wide = _wide();
        address book = _honest(4, address(0));
        console2.log("ledger\tcell\tliq\tdepth\theld_share\theld_share_narrow_ppm\tpsi_share_narrow_ppm\twide_in\tbook_in\ttotal_out");
        RoutePlan memory p0 = _plan();
        _legsPay(p0, book, address(0));
        _ledger("in_without", p0, wide, book);

        _stack(0, address(0));
        RoutePlan memory p1 = _plan();
        _legsPay(p1, book, address(0));
        assertGe(p1.best.totalOut, p0.best.totalOut, "real liquidity at the price never pays the user less");
        _ledger("in_with", p1, wide, book);
    }
}

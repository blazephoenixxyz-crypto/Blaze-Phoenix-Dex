// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// A venue whose state the dry run READ and that pays 0 has answered 0. The exact door's fallback
// to the plan's own point (`leg.expectedOut`, rescaled) is for a venue the dry run could not ask,
// and for no other: one producer (`Quoter._ownDeltas`: is the revert payload the quote callback's
// own?) tells the two apart, for the singleton and for the concentrated pools alike.
//
// RED on c68f2dc (and on 57cd0d0, measured in the c73 probe): the book of an order's only V4 leg
// is emptied after the plan; the dry run runs the swap, the pool answers (0, 0), and
// `previewRouteExact` answers 94962383630398235 = mulDiv(leg.expectedOut, net input, leg.amountIn),
// the caller's own number, for an order the Router refuses. With half the claim in the route it
// answers half: the scalar followed the bytes, not the book. The V3 scene is the same family (a
// pool whose price left its only range): the same shape, the same producer.
//
// CONTROLS (green before and after): the same emptied states with the venue made unaskable (the
// manager refuses the unlock, the pool refuses the swap, both with a revert that is not the quote
// callback's). There the dry run keeps the plan's point to the wei.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixQuoter} from "../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Route, Leg} from "../src/BlazePhoenixCore.sol";
import {PathologicalERC20} from "./mocks/PathologicalERC20.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";
import {MockV3TickPool} from "./mocks/MockV3TickPool.sol";

/// One hookless V4 book at fee 100, the only venue of its pair, and one order of `X` over it.
abstract contract V4BookBench is Test {
    int24 constant MIN_TICK = -887_272;
    uint256 constant X = 1e17;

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
    bytes32 pid;
    int24 s;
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
        i.mint(address(mgr), 1e30);
        o.mint(address(mgr), 1e30);
        i.mint(user, 1e30);
        vm.prank(user);
        i.approve(address(router), type(uint256).max);
    }

    /// The order's input once the door's fee is taken: what the legs are funded with.
    function _net() internal pure returns (uint256) {
        return X - BPC.mulDivUp(X, BPC.PROTOCOL_FEE_BPS, BPC.BPS);
    }

    /// The plan of `X` over a book of spacing `sp` at tick `t0`, 2e18 deep 19,800 ticks each way:
    /// one hop, one exact V4 leg.
    function _planV4(bool wantZfo, int24 sp, int24 t0) internal returns (Route memory r) {
        _cfg(wantZfo);
        s = sp;
        pid = BPC.computeV4PoolId(x0, x1, 100, s, address(0));
        mgr.initialize(pid, mgr.sqrtAt(t0), t0, 100);
        mgr.addPosition(pid, t0 - 19800, t0 + 19800, s, 2e18);
        ticks.push(t0 - 19800);
        ticks.push(t0 + 19800);
        hub.addV4(x0, x1, 100, s, address(0));
        r = solver.findBestRoutePlan(tIn, tOut, X).best;
        assertEq(r.hops.length, 1, "bench: one hop");
        assertEq(r.hops[0].legs.length, 1, "bench: one leg");
        Leg memory l = r.hops[0].legs[0];
        assertTrue(BPC.kindHas(l.kind, BPC.A_CONC_SING), "bench: a V4 leg");
        (bool limited, ) = BPC.v4Limit(l.auxId);
        assertFalse(limited, "bench: an exact leg");
        assertEq(l.amountIn, X, "bench: the leg carries the order");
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
        assertEq(mgr.liquidity(pid), 0, "bench: the book is empty");
    }

    function _dry(Route memory r) internal returns (bool ok, Route memory w, uint256 q) {
        try quoter.previewRouteExact(r, X) returns (Route memory w_, uint256 q_) { (ok, w, q) = (true, w_, q_); } catch {}
    }

    function _order(Route memory r) internal returns (bool ok, bytes memory ret) {
        vm.prank(user);
        (ok, ret) = address(router).call(abi.encodeCall(router.swapExactIn, (r, X, 1, user, block.timestamp + 1)));
    }
}

contract QuoterDryRunZeroIsAnAnswerTest is V4BookBench {
    MockV3TickPool p3;

    /// The Router refuses the order: by its own error, and it moves nothing.
    function _refused(Route memory r, string memory what) internal {
        uint256 before = PathologicalERC20(tIn).balanceOf(user);
        (bool ok, bytes memory err) = _order(r);
        assertFalse(ok, what);
        assertEq(bytes4(err), BlazePhoenixRouter.RouterE.selector, what);
        assertEq(PathologicalERC20(tIn).balanceOf(user), before, what);
    }

    /// On the book as planned the dry run is what the order settles (the scene is live).
    function _intact(Route memory r) internal {
        uint256 snap = vm.snapshotState();
        (, , uint256 q) = _dry(r);
        (bool ok, bytes memory ret) = _order(r);
        assertTrue(ok, "intact book: the order settles");
        assertGt(q, 0, "intact book: the dry run promises");
        assertEq(abi.decode(ret, (uint256)), q, "intact book: dry run == settled");
        vm.revertToState(snap);
    }

    function _zeroIsTheAnswer(Route memory r, uint256 claimDiv) internal {
        r.hops[0].legs[0].expectedOut /= claimDiv;
        (bool ok, Route memory w, uint256 q) = _dry(r);
        assertEq(q, 0, "the venue was read and pays 0: the dry run answers 0");
        _refused(r, "the Router refuses the plan's route");
        if (ok) _refused(w, "the Router refuses the returned route");
    }

    // ---- V4: the book emptied after the plan ----

    function _emptiedV4(bool wantZfo, uint256 claimDiv) internal {
        Route memory r = _planV4(wantZfo, 1, 0);
        _intact(r);
        _wipe();
        (uint256 used, uint256 paid, , , ) = mgr.specSwap(pid, _net(), 100, s, zfo,
            zfo ? BPC.MIN_SQRT_PRICE_PLUS_ONE : BPC.MAX_SQRT_PRICE_MINUS_ONE);
        assertEq(used + paid, 0, "bench: the emptied book takes nothing and pays nothing");
        _zeroIsTheAnswer(r, claimDiv);
    }

    function test_V4EmptiedBook_ExactLegAlone_DryRunAnswersZero_ZeroForOne() public { _emptiedV4(true, 1); }
    function test_V4EmptiedBook_ExactLegAlone_DryRunAnswersZero_OneForZero() public { _emptiedV4(false, 1); }
    /// The scalar reads the book, not the route's bytes: half the claim is still 0.
    function test_V4EmptiedBook_HalfTheClaim_DryRunAnswersZero_ZeroForOne() public { _emptiedV4(true, 2); }
    function test_V4EmptiedBook_HalfTheClaim_DryRunAnswersZero_OneForZero() public { _emptiedV4(false, 2); }

    // ---- V3: the price pushed out of the pool's only range ----

    function uniswapV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        PathologicalERC20(tIn).mint(msg.sender, uint256(a0 > 0 ? a0 : a1));
    }

    function _planV3(bool wantZfo) internal returns (Route memory r) {
        _cfg(wantZfo);
        p3 = new MockV3TickPool(x0, x1, 500, 10);
        p3.initialize(0);
        p3.addPosition(-600, 600, 2e21);
        PathologicalERC20(x0).mint(address(p3), 1e30);
        PathologicalERC20(x1).mint(address(p3), 1e30);
        hub.seedPool(address(p3), BPC.KIND_V3, 500, address(0), x0, x1);
        r = solver.findBestRoutePlan(tIn, tOut, X).best;
        assertEq(r.hops.length, 1, "bench: one hop");
        assertEq(r.hops[0].legs.length, 1, "bench: one leg");
        assertTrue(BPC.kindHas(r.hops[0].legs[0].kind, BPC.A_CONC_POOL), "bench: a V3 leg");
        assertEq(r.hops[0].legs[0].amountIn, X, "bench: the leg carries the order");
    }

    /// A third party sells through the range: the price rests past it, where no liquidity is.
    function _pushOut() internal {
        p3.swap(address(this), zfo, 1e27, p3.sqrtAt(zfo ? int24(-700) : int24(700)), "");
        assertEq(p3.liquidity(), 0, "bench: no liquidity at the price");
        (uint256 used, uint256 paid, , , ) = p3.specSwap(_net(), zfo,
            zfo ? BPC.MIN_SQRT_PRICE_PLUS_ONE : BPC.MAX_SQRT_PRICE_MINUS_ONE);
        assertEq(used + paid, 0, "bench: the pool takes nothing and pays nothing");
    }

    function _emptiedV3(bool wantZfo, uint256 claimDiv) internal {
        Route memory r = _planV3(wantZfo);
        _intact(r);
        _pushOut();
        _zeroIsTheAnswer(r, claimDiv);
    }

    function test_V3PriceOutOfTheOnlyRange_ExactLegAlone_DryRunAnswersZero_ZeroForOne() public { _emptiedV3(true, 1); }
    function test_V3PriceOutOfTheOnlyRange_ExactLegAlone_DryRunAnswersZero_OneForZero() public { _emptiedV3(false, 1); }
    function test_V3PriceOutOfTheOnlyRange_HalfTheClaim_DryRunAnswersZero() public { _emptiedV3(true, 2); }

    // ---- controls: a venue the dry run cannot ask keeps the plan's point ----

    function _plansPoint(Route memory r) internal {
        Leg memory l = r.hops[0].legs[0];
        (bool ok, , uint256 q) = _dry(r);
        assertTrue(ok, "control: the door answers");
        assertGt(q, 0, "control: the plan's point is not 0");
        assertEq(q, BPC.mulDiv(l.expectedOut, _net(), l.amountIn), "control: a venue that cannot be asked keeps the plan's point");
    }

    function _controlV4(bool wantZfo) internal {
        Route memory r = _planV4(wantZfo, 1, 0);
        _wipe();
        vm.mockCallRevert(address(mgr), abi.encodeWithSelector(MockV4WindowManager.unlock.selector), "no");
        _plansPoint(r);
    }

    function test_Control_V4ManagerRefusesTheUnlock_DryRunKeepsThePlansPoint_ZeroForOne() public { _controlV4(true); }
    function test_Control_V4ManagerRefusesTheUnlock_DryRunKeepsThePlansPoint_OneForZero() public { _controlV4(false); }

    function _controlV3(bool wantZfo) internal {
        Route memory r = _planV3(wantZfo);
        _pushOut();
        vm.mockCallRevert(address(p3), abi.encodeWithSelector(MockV3TickPool.swap.selector), "no");
        _plansPoint(r);
    }

    function test_Control_V3PoolRefusesTheSwap_DryRunKeepsThePlansPoint_ZeroForOne() public { _controlV3(true); }
    function test_Control_V3PoolRefusesTheSwap_DryRunKeepsThePlansPoint_OneForZero() public { _controlV3(false); }
}

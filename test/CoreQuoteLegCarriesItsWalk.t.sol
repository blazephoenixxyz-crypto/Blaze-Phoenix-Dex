// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

// A SPLIT LEG'S QUOTE CARRIES WHAT ITS OWN WALK SPENT (v4walk T1, I-CARRY).
//
// `BPC.universalQuoteLeg(c, amountIn)` answers two questions with one walk: the quote at bar 0
// (`universalQuoteRank`) and the input that walk spent (`v4Stop`). The Solver's split asked them
// one after the other, two deep walks of the same book in the same frame.
//
// THE IDENTITY, for every kind, every context c and every amountIn:
//   (out, rank, hi) of universalQuoteLeg(c, amountIn) == those of universalQuoteRank(c, amountIn, 0, false)
//   used <= amountIn
//   used != 0  or  hi > rank   implies   used == v4Stop(c, amountIn).used
// so a leg the split cuts (`hi > rank`) is cut to the figure `v4Stop` gave, to the wei, and a
// hooked key carries nothing (a hook is not modelled, `v4Stop` answers zero for it).
//
// The contexts are not built here: they are the ones a `findBestRoutePlan` handed the Core, off
// the recorded state diff, so every kind the Solver asks about is asked about, as it asks.
//
// The file does not compile before `universalQuoteLeg` exists (3de4c7b): the red of this fix is
// test/SplitCutLegWalksItsBookOnce.t.sol.

import {Test, Vm} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixCore as BPC, QuoteCtx} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";
import {SplitCutLegWalksItsBookOnceTest} from "./SplitCutLegWalksItsBookOnce.t.sol";

struct Ask { QuoteCtx ctx; uint256 amt; }

/// Every call into the Core (`core`, the linked library) that carries a context and an amount:
/// `f(QuoteCtx, uint256)` and `f(QuoteCtx, uint256, uint256, bool)`.
function coreAsks(Vm.AccountAccess[] memory a, address core) pure returns (Ask[] memory asks, uint256 n) {
    QuoteCtx memory q;
    uint256 len = abi.encode(q).length;
    asks = new Ask[](a.length);
    for (uint256 i; i < a.length; ++i) {
        if (a[i].kind != VmSafe.AccountAccessKind.DelegateCall || a[i].account != core) continue;
        bytes memory d = a[i].data;
        if (d.length != 4 + len + 32 && d.length != 4 + len + 96) continue;
        bytes memory c = new bytes(len);
        uint256 amt;
        assembly ("memory-safe") {
            mcopy(add(c, 32), add(d, 36), len)
            amt := mload(add(add(d, 36), len))
        }
        asks[n++] = Ask(abi.decode(c, (QuoteCtx)), amt);
    }
}

abstract contract LegCarries is Test {
    /// I-CARRY at one (context, amount): what the leg carries, and whether its walk was cut.
    function _carries(QuoteCtx memory c, uint256 amt) internal returns (uint256 used, bool cut) {
        (uint256 o, , uint256 r, uint256 h) = BPC.universalQuoteRank(c, amt, 0, false);
        uint256 o2;
        uint256 r2;
        uint256 h2;
        (o2, r2, h2, used) = BPC.universalQuoteLeg(c, amt);
        assertEq(o2, o, "the leg's quote promises another output than the quote at bar 0");
        assertEq(r2, r, "the leg's quote ranks another output than the quote at bar 0");
        assertEq(h2, h, "the leg's quote has another ceiling than the quote at bar 0");
        assertLe(used, amt, "the leg carries more input than it was asked for");
        cut = h > r;
        if (cut || used != 0) {
            (, uint256 spent, , ) = BPC.v4Stop(c, amt);
            assertEq(used, spent, "the leg carries an input its walk did not spend (v4Stop)");
        }
    }
}

/// One thin hookless book the deep limit cuts, and its hooked twin (the same book under a key
/// with a hook).
contract CoreQuoteLegCarriesItsWalkTest is LegCarries {
    MockV4WindowManager mgr;
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    address t0;
    address t1;

    uint24  constant FEE = 100;
    int24   constant TS  = 1;
    uint256 constant AMT = 1e23;
    uint256 constant DUST_K = 300;
    int24   constant TAIL_W = 3000;
    // No permission bit set: the key is a plain hooked key.
    address constant HOOK = address(uint160(1) << 100);

    function setUp() public {
        mgr = new MockV4WindowManager();
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(mgr));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        hub.setRoles(address(0xA11CE), address(solver), address(0xC0FFEE));
        address a = address(new MockERC20("A", "A"));
        address b = address(new MockERC20("B", "B"));
        (t0, t1) = a < b ? (a, b) : (b, a);
        MockERC20(t0).mint(address(mgr), 1e30);
        MockERC20(t1).mint(address(mgr), 1e30);
        _seed(BPC.computeV4PoolId(t0, t1, FEE, TS, address(0)));
        _seed(BPC.computeV4PoolId(t0, t1, FEE, TS, HOOK));
        hub.addV4(t0, t1, FEE, TS, address(0));
    }

    /// A range at the price, `DUST_K` one-tick ranges under it, a thin tail under those.
    function _seed(bytes32 pid) internal {
        mgr.initialize(pid, BPC.sqrtPriceAtTick(0), 0, FEE);
        mgr.addPosition(pid, -1, 1, TS, 1e24);
        for (uint256 j; j < DUST_K; ++j) {
            int24 t = -2 - int24(int256(j));
            mgr.addPosition(pid, t, t + 1, TS, 1e23);
        }
        int24 top = -1 - int24(int256(DUST_K));
        mgr.addPosition(pid, top - TAIL_W, top, TS, 6e21);
    }

    /// The context the Solver hands the Core for the hookless book.
    function _ctxOfTheBook() internal returns (QuoteCtx memory c) {
        vm.startStateDiffRecording();
        solver.findBestRoutePlan(t0, t1, AMT);
        (Ask[] memory asks, uint256 n) = coreAsks(vm.stopAndReturnStateDiff(), address(BPC));
        for (uint256 i; i < n; ++i) {
            if (asks[i].ctx.fee == FEE && asks[i].ctx.v4Manager == address(mgr)) return asks[i].ctx;
        }
        revert("precondition: the Solver never asked the Core about the book");
    }

    function test_Leg_CutWalk_CarriesWhatV4StopAnswers() public {
        QuoteCtx memory c = _ctxOfTheBook();
        (uint256 used, bool cut) = _carries(c, AMT);
        assertTrue(cut, "precondition: the deep limit does not cut this walk");
        assertGt(used, 0, "a cut hookless walk carries nothing");
        assertLt(used, AMT, "a cut walk spent the whole input");
    }

    function test_Leg_HookedTwin_CarriesNothing() public {
        QuoteCtx memory c = _ctxOfTheBook();
        c.hooks = HOOK;
        (uint256 used, bool cut) = _carries(c, AMT);
        assertTrue(cut, "precondition: the deep limit does not cut the hooked twin's walk");
        assertEq(used, 0, "a hooked key carries input: no walk of it verified any");
    }

    /// The extremes of the amount on both keys: nothing, one wei, the cut walk's own stop on
    /// either side, and the most a walk takes.
    function test_Leg_Extremes() public {
        QuoteCtx memory c = _ctxOfTheBook();
        (uint256 stop, ) = _carries(c, AMT);
        uint256[6] memory amts = [uint256(0), 1, stop - 1, stop, stop + 1, type(uint128).max];
        for (uint256 k; k < 2; ++k) {
            for (uint256 i; i < amts.length; ++i) _carries(c, amts[i]);
            c.hooks = HOOK;
        }
    }

    function testFuzz_Leg_AnyAmountOnBothKeys(uint256 amt, bool hooked) public {
        QuoteCtx memory c = _ctxOfTheBook();
        if (hooked) c.hooks = HOOK;
        _carries(c, bound(amt, 0, type(uint128).max));
    }
}

/// The family: every context and amount any plan of the Sq worlds asks the Core about, every
/// kind, both ways.
contract CoreQuoteLegFamilyTest is SplitCutLegWalksItsBookOnceTest, LegCarries {
    function _plan(address a, address b, uint256 order) internal returns (uint256 cuts) {
        _cool();
        vm.startStateDiffRecording();
        try solver.findBestRoutePlan(a, b, order) {} catch {}
        (Ask[] memory asks, uint256 n) = coreAsks(vm.stopAndReturnStateDiff(), address(BPC));
        for (uint256 i; i < n; ++i) {
            (, bool cut) = _carries(asks[i].ctx, asks[i].amt);
            if (cut) ++cuts;
        }
    }

    function test_Leg_Row1708e27_EveryAskCarriesItsWalk() public {
        uint256 order = _world(1708453748881706520456276112);
        uint256 cuts = _plan(tB, tA, order);
        assertGt(cuts, 0, "precondition: no ask of this row was cut");
        _plan(tA, tB, order);
    }

    function testFuzz_Leg_EveryAskOfAPlanCarriesItsWalk(uint256 seed) public {
        uint256 order = _world(seed);
        _plan(tA, tB, order);
        _plan(tB, tA, order);
    }
}

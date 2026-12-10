// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// I-V4-REACH is a bound on the PRICE. An exact V4 leg never moves the pool's sqrt price past the
// price of the tick 65,536 spacings from the tick the swap entered at (`BPC.v4Window`'s far
// limit): `V4_WALK_DEEP_STEPS` (256) bitmap words of 256 spacings each, as far as a plan's
// deepest walk can have read. The pool's tick INDEX is not that bound: a v4 swap that ends on a step's boundary going
// down writes `tick = tickNext - 1`, so where the reach is a bitmap word's edge the index reads
// one tick past it while the price rests exactly on it. Going up the index reads the edge itself.
//
// The scene: a book emptied after the plan with a dust position over the whole range, too thin
// to take the order inside the reach; the order runs to its reach and settles what the dust paid. Entry ticks 0 and 768 put the reach on a word
// edge (65,536 = 256 words of spacing 1); entry tick 100 puts it inside a word.

import {V4BookBench} from "./QuoterDryRunZeroIsAnAnswer.t.sol";
import {Route} from "../src/BlazePhoenixCore.sol";

contract V4ReachIsAPriceBoundTest is V4BookBench {
    function _atTheReach(bool wantZfo, int24 sp, int24 t0, uint128 dust) internal {
        Route memory r = _planV4(wantZfo, sp, t0);
        _wipe();
        mgr.addPosition(pid, (MIN_TICK / s) * s, -(MIN_TICK / s) * s, s, dust);
        (bool ok, Route memory w, uint256 q) = _dry(r);
        assertTrue(ok, "bench: the door answers");
        assertGt(q, 0, "bench: the dust pays");
        (bool settled, bytes memory ret) = _order(w);
        assertTrue(settled, "bench: the order settles");
        assertEq(abi.decode(ret, (uint256)), q, "dry run == settled");

        (uint160 spEnd, int24 tickEnd) = mgr.slot0(pid);
        int24 edge = wantZfo ? t0 - 65536 * s : t0 + 65536 * s;
        uint160 bound = mgr.sqrtAt(edge);
        // THE BOUND: the price, never past the reach.
        if (wantZfo) assertGe(spEnd, bound, "the price is past the reach");
        else assertLe(spEnd, bound, "the price is past the reach");
        // The dust cannot take the order: it rests exactly on the reach.
        assertEq(spEnd, bound, "the order ran to its reach");
        // THE INDEX: one under the edge going down onto a word's edge, the edge itself otherwise.
        bool wordEdge = (edge / s) % 256 == 0;
        assertEq(tickEnd, wantZfo && wordEdge ? edge - 1 : edge, "the tick index at the reach");
    }

    function test_ReachBoundsThePrice_EntryTick0_ZeroForOne() public { _atTheReach(true, 1, 0, 1e9); }
    function test_ReachBoundsThePrice_EntryTick0_OneForZero() public { _atTheReach(false, 1, 0, 1e9); }
    function test_ReachBoundsThePrice_EntryOnAWordEdge_ZeroForOne() public { _atTheReach(true, 1, 768, 1e9); }
    function test_ReachBoundsThePrice_EntryOnAWordEdge_OneForZero() public { _atTheReach(false, 1, 768, 1e9); }
    function test_ReachBoundsThePrice_EntryInsideAWord_ZeroForOne() public { _atTheReach(true, 1, 100, 1e9); }
    function test_ReachBoundsThePrice_EntryInsideAWord_OneForZero() public { _atTheReach(false, 1, 100, 1e9); }
    function test_ReachBoundsThePrice_Spacing10_EntryTick0_ZeroForOne() public { _atTheReach(true, 10, 0, 100); }
    function test_ReachBoundsThePrice_Spacing10_EntryTick0_OneForZero() public { _atTheReach(false, 10, 0, 100); }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

// THE BOOK AND THE WALK PRICE A TICK ALIKE (v4walk, F-c49-1).
//
// THE IDENTITY: for every tick t, MockV4WindowManager.sqrtAt(t) == BPC.sqrtPriceAtTick(t).
// The seam it guards: a walk reports its stop as a tick's price out of the Core's table, and a
// test hands that price to the book's own swap as its limit. If the book prices the same tick
// one Q96 unit lower, the limit lies one unit past the book's tick: going up, the swap reaches
// its tick, crosses it and takes one more stretch, one unit long, that costs a wei of input
// (rounded up) and a wei of fee (rounded up). Going down the limit comes one unit before the
// book's tick and the swap stops there without crossing, at the same spend: the fault shows in
// one direction only.
//
// The two pinned prices are the definition's, not either code's: floor(sqrt(1.0001^t) * 2^96)
// by exact integer arithmetic (python: isqrt((10001^t << 192) // 10000^t)), plus the one unit
// the pool's table rounds up by. They are the ticks where the first cut row of
// test/CoreWalkQuoteAtAnyBar.t.sol stops, oneForZero (256) and zeroForOne (-255).
//
// RED at 500e8e6: the book computed its own fixed-point power and truncated it, one unit under
// the Core's table at every tick of [-400, 400] but 0 (800 of 801, never above), and the
// oneForZero stop spent `13332944490462850 != 13332944490462852`.
// Mutant: [seam-1] in .github/scripts/mutants.py (the book's tick one unit lower again).

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC} from "../src/BlazePhoenixCore.sol";
import {MockV4WindowManager} from "./mocks/MockV4WindowManager.sol";

contract CoreWalkStopSeamTest is Test {
    MockV4WindowManager mgr;

    function setUp() public {
        mgr = new MockV4WindowManager();
    }

    function test_TheBooksTickIsThePoolsRoundedUp_AtTheTwoStops() public view {
        assertEq(mgr.sqrtAt(256), 80248749790819932309965073892 + 1, "the book's tick 256 is not the definition rounded up");
        assertEq(mgr.sqrtAt(-255), 78224465789067920332153814870 + 1, "the book's tick -255 is not the definition rounded up");
        assertEq(mgr.sqrtAt(0), 1 << 96, "the book's tick 0 is not 2^96");
    }

    function testFuzz_TheBookAndTheWalkPriceEveryTickAlike(int24 t) public view {
        t = int24(bound(int256(t), -887272, 887272));
        assertEq(mgr.sqrtAt(t), BPC.sqrtPriceAtTick(t), "the book prices a tick another way than the walk");
    }

    function test_TheBookAndTheWalkPriceTheEndsAlike() public view {
        assertEq(mgr.sqrtAt(-887272), BPC.sqrtPriceAtTick(-887272), "MIN_TICK");
        assertEq(mgr.sqrtAt(887272), BPC.sqrtPriceAtTick(887272), "MAX_TICK");
        assertEq(mgr.sqrtAt(-887271), BPC.sqrtPriceAtTick(-887271), "MIN_TICK + 1");
        assertEq(mgr.sqrtAt(887271), BPC.sqrtPriceAtTick(887271), "MAX_TICK - 1");
        assertEq(mgr.sqrtAt(1), BPC.sqrtPriceAtTick(1), "tick 1");
        assertEq(mgr.sqrtAt(-1), BPC.sqrtPriceAtTick(-1), "tick -1");
    }
}

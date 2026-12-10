// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// =============================================================================
//  WHETHER A BOOK ANSWERS IS NEVER READ OFF A GETTER ITS FRAME STARVED (X1c L1-o, R1).
//
//  For every V3-shaped pool p and every gas G its frame is handed:
//
//      answers(p) at G   is   answers(p) at any gas that completes,   or an empty revert.
//
//  `Core.v3BookAnswers` asks `tickBitmap(int16)` and `ticks(int24)` of the pool, and holds
//  ASK_GAS_FLOOR before each (`_fedRead(pool, 6, 0)` in `_answers`), so each ask is handed its
//  whole GAS_CAP. Without that hold an ask handed less is made anyway, a pool that refuses it
//  (its code reads gasleft(), as the 2026 Aerodrome pairs do before their fee module) is read
//  as a pool with no such getter, and the gate (`BlazePhoenixMath._walkedAbove`) drops an
//  honest book on the gas its caller attached: the band would be the caller's, not the state's.
//
//  The book is HungryBook: each getter a test makes hungry refuses when handed less than a
//  GAS_CAP ask leaves it after dispatch, and an answered ask burns `burns`. The truth is
//  written from the book's construction (it has both getters, or it has no `ticks`), never
//  asked of the library.
//
//  MEASURED (default profile, 2026-12-10), 802 frames a row, gas 0 to 4 * GAS_CAP in steps of 499:
//    bitmap hungry, both hungry (burn 60,000):   337 refusals, 465 answers, the first at 168,163
//    ticks hungry, both checking and no burn:    217 refusals, 585 answers, the first at 108,283
//  With the hold removed a frame handed 3,493 gas answers "not a book".
//
//  The hold came with the probe (6e05208), so there is no base to be red at: the red is mutant
//  [L1-r] of .github/scripts/mutants.py, the hold removed (it survived every test of 6e05208).
//
//  forge test --match-path test/V3BookAnswersNeverOffAStarvedRead.t.sol -vv
// =============================================================================

import {Test, console2} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC} from "../src/BlazePhoenixCore.sol";

/// A book with both tick getters. `hungry` bit 0 makes tickBitmap read gasleft(), bit 1 ticks.
contract HungryBook {
    uint256 internal immutable hungry;
    uint256 internal immutable needs;
    uint256 internal immutable burns;

    constructor(uint256 h, uint256 n, uint256 b) { (hungry, needs, burns) = (h, n, b); }

    function tickBitmap(int16) external view returns (uint256) { _eat(1); return 0; }
    function ticks(int24) external view returns (uint128, int128) { _eat(2); return (0, 0); }

    function _eat(uint256 bit) private view {
        uint256 g = gasleft();
        if (hungry & bit == 0) return;
        if (g < needs) revert();
        uint256 stop = g - burns;
        while (gasleft() > stop) {}
    }
}

/// A pool with a bitmap and no `ticks`: not a book, at any gas.
contract BitmapAlone {
    function tickBitmap(int16) external pure returns (uint256) { return 0; }
}

contract V3BookAnswersNeverOffAStarvedRead is Test {
    // What a GAS_CAP ask leaves a getter after its dispatch (MockV3TickPool's figure, from the
    // constant): a pool that checks for it answers every fed ask and refuses a starved one.
    uint256 constant NEEDS = BPC.GAS_CAP - 2_000;
    uint256 constant BURN  = 60_000;
    uint256 constant TOP   = 4 * BPC.GAS_CAP;   // past two fed asks, each burning under the cap

    function asks(address book) external view returns (bool) {
        return BPC.v3BookAnswers(book);
    }

    /// One frame at gas `g`, from a cold book: the truth, or the out-of-gas signature.
    function _judge(address book, bool truth, uint256 g) private returns (bool answered) {
        vm.cool(book);
        try this.asks{gas: g}(book) returns (bool q) {
            assertEq(q, truth, string.concat("answered off a starved read, at gas ", vm.toString(g)));
            return true;
        } catch (bytes memory err) {
            assertEq(err.length, 0, "a refusal is the out-of-gas signature");
        }
    }

    function _sweep(string memory row, uint256 hungry, uint256 burn) private {
        address book = address(new HungryBook(hungry, NEEDS, burn));
        assertTrue(this.asks(book), "premise: handed plenty, a book with both getters answers");
        uint256 oks;
        uint256 refusals;
        uint256 first;
        for (uint256 g = 0; g <= TOP; g += 499) {
            if (_judge(book, true, g)) { if (oks++ == 0) first = g; } else ++refusals;
        }
        console2.log(row, refusals, oks, first);
        assertGt(oks, 0, "the sweep reaches the gas that asks both getters");
        assertGt(refusals, 0, "the sweep starts below the gas an ask needs");
        // The floor is one ask's: nothing answers under it, whatever the book costs.
        assertGe(first, BPC.ASK_GAS_FLOOR, "an answer came from a frame under the floor of one ask");
    }

    /// Each getter hungry alone, both, and both at no burn (the early gasleft() check alone).
    function test_ABookUnderEveryGas_AnswersOrRefuses_BitmapHungry() public { _sweep("bitmap hungry: refusals, answers, first", 1, BURN); }
    function test_ABookUnderEveryGas_AnswersOrRefuses_TicksHungry() public { _sweep("ticks hungry: refusals, answers, first", 2, BURN); }
    function test_ABookUnderEveryGas_AnswersOrRefuses_BothHungry() public { _sweep("both hungry: refusals, answers, first", 3, BURN); }
    function test_ABookUnderEveryGas_AnswersOrRefuses_BothCheckAndBurnNothing() public { _sweep("both check, no burn: refusals, answers, first", 3, 0); }

    /// The other direction: what is not a book is never read as one, at any gas.
    function test_NotABookUnderEveryGas_IsNeverABook() public {
        address pool = address(new BitmapAlone());
        assertFalse(this.asks(pool), "premise: a pool with no ticks getter is not a book");
        uint256 oks;
        for (uint256 g = 0; g <= TOP; g += 499) if (_judge(pool, false, g)) ++oks;
        assertGt(oks, 0, "the sweep reaches the gas that asks");
    }

    /// The family, blind: any gas, any getter hungry, any burn under the cap, book or not.
    /// forge-config: default.fuzz.runs = 600
    /// forge-config: release.fuzz.runs = 600
    function testFuzz_AnswersIsTheBooksOrNothing_AtAnyGas(uint256 g, uint8 hungry, uint256 burn, bool isBook) public {
        g = bound(g, 0, TOP);
        burn = bound(burn, 0, NEEDS - 1_000);
        address book = isBook
            ? address(new HungryBook(hungry & 3, NEEDS, burn))
            : address(new BitmapAlone());
        _judge(book, isBook, g);
    }
}

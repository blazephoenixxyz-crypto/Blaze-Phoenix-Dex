// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// A ROW WHERE A FROZEN REFERENCE OF cb1d7d9 HAD NOT BEEN HANDED A LATER RULE (2026-12-08)
//
// RED at c5ca85a:
//
//   test_C35_Doors_Row19      `V4 book probe: the error bounds differ: 996839173089194539 !=
//                             632102165622876924`. The live probe measures a walked book's bound
//                             (b496d8c); test/morf/CoreRefCb1d7d9.sol modelled it. Green once the
//                             reference carries the rule (`CARRY b496d8c`).
//
// The row is the fuzz row the suite stopped on at 5441491 with an empty fuzz cache (the repo's
// seed; 16 runs), replayed with fixed arguments so that it cannot move with the seed. With the
// live rule switched off the row parts again (the walked bound's `if (spot > err)` line of the
// Core).
//
// Run with `--match-test test_C35_`: the contract inherits its suite for the fixture, so an
// unfiltered run would run the inherited tests twice.

import {CoreQuoteDoorsSameAnswerTest} from "./CoreQuoteDoorsSameAnswer.t.sol";

contract C35DoorsRowTest is CoreQuoteDoorsSameAnswerTest {
    function test_C35_Doors_Row19() public {
        testFuzz_V4Book_ThreeDoorsSameAnswer(
            19, 58945650097809629041353616325211089550601725154640732345018807063273219365298, 65535
        );
    }
}

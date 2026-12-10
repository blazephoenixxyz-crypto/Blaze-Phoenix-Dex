// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

// A SHARE THE DEEP LIMIT CUT IS WALKED BY ONE PRODUCER PER PLAN (v4walk T1, I-ONCE).
//
// `_split` quotes a leg, and when the leg's deep walk stopped with input left (`hi > rank`) it
// cuts the leg to the input that walk spent. The cut asked the Core a second time (`BPC.v4Stop`),
// which walked the same book for the same amount, in the same frame, for the figure the first
// walk had already produced and dropped. The figure now leaves with the leg's own quote
// (`BPC.universalQuoteLeg`).
//
// THE IDENTITY: for every plan, for every book b and every share s of the order that some door
// of the Core walked at bar 0 and the deep limit cut, producers(b, s) == 1.
//
// What is counted: the doors of the Core one `findBestRoutePlan` enters (the delegatecalls into
// the linked library, off the recorded state diff), grouped by the context and the amount their
// calldata carries. A door is a producer of the walk of (book, amount) when it read the manager
// and asked at bar 0. No door is named: the count is the same whatever the second door is called.
// A share is cut when the Core's quote of it says so (`hi > rank`, the predicate `_split` reads).
//
// The row: the world of `testFuzz_Sq_SameAnswer(1708453748881706520456276112)`
// (test/SqSameAnswer.t.sol, `_w` and `_book` line for line), asked B to A. Its plan cuts two
// shares of one hookless V4 book (measured 2026-12-08, 3de4c7b: two producers each).
//
// RED at 3de4c7b: `the cut share's walk has more than one producer: 2 != 1`.
//
// THE WHOLE ORDER (v4walk T2, I-BAR). The hop's scan walks every hookless V4 book for the hop's
// whole input (`_v4Stops`), and the gate's single then asked the Core for the quote of that
// same input at its bar: the same book walked again, once or twice, slot for slot (the walk
// reads `bar` at one point, `BPC.atBar`). The scan's walk now answers both (`BPC.v4StopQuote`)
// and the single reads its record (`_quoteOnce`).
//
// THE IDENTITY: for every plan and every book b, doors(b, order) <= 1, where a door is any
// entry into the Core that carries b's context and the order as its amount and read the
// manager, at WHATEVER bar. A probe is not one: its amount is the probe's.
//
// RED at 70bc96c: `the whole order was walked by more than one door: 3 != 1` (the row's three
// books: 3, 2, 2).
//
// WHERE THE CLAIM STOPS: `_hop` builds twice when a stopped book does not ride, and each build
// probes its candidates: the probe of one book at one probe size can have two doors. Not
// counted here (its amount is not the order).

import {Vm} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {BlazePhoenixCore as BPC, QuoteCtx} from "../src/BlazePhoenixCore.sol";
import {SqFixture} from "./SqSameAnswer.t.sol";

contract SplitCutLegWalksItsBookOnceTest is SqFixture {
    struct Door { QuoteCtx ctx; uint256 amt; }

    mapping(bytes32 => bool) internal _v4Seeded;

    function setUp() public { _deploy(); }

    function _w(uint256 seed, uint256 i) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(seed, i)));
    }

    function _book(address a, address b, uint256 w) internal {
        uint16[4] memory pct = [uint16(100), 100, 120, 80];
        uint24[4] memory fees = [uint24(30), 5, 100, 1];
        uint256 d = 1e21 * (1 + w % 1000);
        uint256 rb = d * pct[(w >> 16) % 4] / 100;
        uint256 kind = (w >> 24) % 6;
        if (kind == 0) _v2Held(a, b, d, rb, d, rb, fees[(w >> 32) % 4]);
        else if (kind == 1) _v2Held(a, b, d, rb, d / (1 + (w >> 40) % 2000), rb / (1 + (w >> 56) % 2000), 30);
        else if (kind == 2) _solidly(a, b, d, rb);
        else if (kind == 3) _heavy(a, b, [uint24(3000), 500, 10_000, 100][(w >> 32) % 4], uint128(d), 1e18 * (1 + (w >> 40) % 1e6));
        else if (kind == 4) _algebra(a, b, uint128(d), 1e18 * (1 + (w >> 40) % 1e6));
        else {
            uint256 t = (w >> 32) % 3;
            uint24 fee = [uint24(3000), 500, 100][t];
            int24 ts = [int24(60), 10, 1][t];
            (address c0, address c1) = a < b ? (a, b) : (b, a);
            bytes32 pid = BPC.computeV4PoolId(c0, c1, fee, ts, address(0));
            if (!_v4Seeded[pid]) {
                _v4Seeded[pid] = true;
                _v4On(a, b, fee, ts, 0, -887220, 887220, uint128(d));
            }
        }
    }

    /// The world of `testFuzz_Sq_SameAnswer(seed)` and its order.
    function _world(uint256 seed) internal returns (uint256 amt) {
        uint256 nDirect = seed % 7;
        for (uint256 i; i < nDirect; ++i) _book(tA, tB, _w(seed, i));
        uint256 nb = (seed >> 8) % 3;
        for (uint256 i; i < nb; ++i) _bridge();
        for (uint256 i; i < nb; ++i) {
            uint256 nx = 1 + (_w(seed, 50 + i) % 3);
            for (uint256 k; k < nx; ++k) {
                _book(tA, bridges[i], _w(seed, 100 + 10 * i + k));
                _book(bridges[i], tB, _w(seed, 200 + 10 * i + k));
            }
            for (uint256 j; j < i; ++j) if (_w(seed, 300 + 10 * i + j) % 2 == 0) _book(bridges[j], bridges[i], _w(seed, 400 + 10 * i + j));
        }
        amt = (1 + (seed >> 16) % 9) * 10 ** ((seed >> 24) % 28);
    }

    /// The doors of the Core among the recorded calls that carry a context and an amount, asked
    /// at bar 0 (or have no bar), or at any bar when `anyBar`, and read the manager.
    function _producers(Vm.AccountAccess[] memory a) internal view returns (Door[] memory ds, uint256 n) {
        return _doors(a, false);
    }

    function _doors(Vm.AccountAccess[] memory a, bool anyBar) internal view returns (Door[] memory ds, uint256 n) {
        QuoteCtx memory q;
        uint256 len = abi.encode(q).length;
        ds = new Door[](a.length);
        for (uint256 i; i < a.length; ++i) {
            if (a[i].kind != VmSafe.AccountAccessKind.DelegateCall || a[i].account != address(BPC)) continue;
            bytes memory d = a[i].data;
            if (d.length < 4 + len + 32) continue;
            bytes memory c = new bytes(len);
            uint256 amt;
            uint256 bar;
            assembly ("memory-safe") {
                mcopy(add(c, 32), add(d, 36), len)
                amt := mload(add(add(d, 36), len))
                if gt(mload(d), add(len, 36)) { bar := mload(add(add(d, 68), len)) }
            }
            if (bar != 0 && !anyBar) continue;
            uint256 reads;
            for (uint256 j = i + 1; j < a.length && a[j].depth > a[i].depth; ++j) {
                if (a[j].account == address(mgr)) ++reads;
            }
            if (reads == 0) continue;
            ds[n++] = Door(abi.decode(c, (QuoteCtx)), amt);
        }
    }

    /// I-ONCE on the row: the plan cuts at least one share, and every cut share was walked by
    /// one producer.
    function test_Row1708e27BA_EveryCutShareIsWalkedByOneProducer() public {
        uint256 order = _world(1708453748881706520456276112);
        _cool();
        vm.startStateDiffRecording();
        solver.findBestRoutePlan(tB, tA, order);
        (Door[] memory ds, uint256 n) = _producers(vm.stopAndReturnStateDiff());

        bytes32[] memory keys = new bytes32[](n);
        uint256[] memory count = new uint256[](n);
        uint256 groups;
        for (uint256 i; i < n; ++i) {
            if (ds[i].amt == order) continue;
            (, , uint256 rank, uint256 hi) = BPC.universalQuoteRank(ds[i].ctx, ds[i].amt, 0, false);
            if (hi <= rank) continue;
            bytes32 k = keccak256(abi.encode(ds[i].ctx, ds[i].amt));
            uint256 g;
            while (g < groups && keys[g] != k) ++g;
            if (g == groups) keys[groups++] = k;
            ++count[g];
        }
        emit log_named_uint("cut shares", groups);
        assertGt(groups, 0, "no share of this plan was cut: the row does not reach the cut");
        for (uint256 g; g < groups; ++g) {
            assertEq(count[g], 1, "the cut share's walk has more than one producer");
        }
    }

    /// I-BAR on the row: every book walked for the whole order was walked for it through one
    /// door, at whatever bar.
    function test_Row1708e27BA_TheWholeOrderIsWalkedThroughOneDoorPerBook() public {
        uint256 order = _world(1708453748881706520456276112);
        _cool();
        vm.startStateDiffRecording();
        solver.findBestRoutePlan(tB, tA, order);
        (Door[] memory ds, uint256 n) = _doors(vm.stopAndReturnStateDiff(), true);

        bytes32[] memory keys = new bytes32[](n);
        uint256[] memory count = new uint256[](n);
        uint256 groups;
        for (uint256 i; i < n; ++i) {
            if (ds[i].amt != order) continue;
            // The book and the direction: the decimals a context carries are not the book.
            ds[i].ctx.decIn1 = 0;
            ds[i].ctx.decOther1 = 0;
            bytes32 k = keccak256(abi.encode(ds[i].ctx));
            uint256 g;
            while (g < groups && keys[g] != k) ++g;
            if (g == groups) keys[groups++] = k;
            ++count[g];
        }
        emit log_named_uint("books walked for the whole order", groups);
        for (uint256 g; g < groups; ++g) emit log_named_uint("doors", count[g]);
        assertEq(groups, 3, "the row no longer walks three books for the whole order");
        for (uint256 g; g < groups; ++g) {
            assertEq(count[g], 1, "the whole order was walked by more than one door");
        }
    }
}

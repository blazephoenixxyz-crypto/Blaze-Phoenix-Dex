// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// TWO ROWS WHERE THE SOLVER AND ITS FROZEN REFERENCE PART (diagnostic, 2026-12-01)
//
// `testFuzz_D10_SameAnswer` and `testFuzz_G52_SameAnswer` are red with an empty fuzz cache: the
// Solver and the frozen reference Solver give different plans on drawn rows. This file pins two
// of those rows with fixed arguments and prints, for each of the four calls of the fuzz body
// (both directions, all the gas and the door's budget), the books of the row and the plan each
// Solver returns, so the two answers can be checked by hand against the books.
//
//   D10 row: seed 6771
//   G52 row: seed 95028705811248794933102244471833195300120404
//
// The generators below are copies of the two fuzz bodies as they stand at f8a0bff, so the row is
// the same books on every commit the file is carried to. Red at f8a0bff and at its parent 0bdaabd
// (measured with the fuzz tests themselves, 2026-12-01).
//
// The two contracts inherit the suites for their fixtures only; run them with
// `--match-test test_C29_`. Local diagnostic: not for CI as it stands (it would run the
// inherited tests twice).

import {console2} from "forge-std/console2.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixCore as BPC, RoutePlan, Route, Hop, Leg} from "../src/BlazePhoenixCore.sol";
import {Frame4007} from "./ref/Frame4007.sol";
import {MathBoundarySameAnswerTest} from "./MathBoundarySameAnswer.t.sol";
import {G52SameAnswerTest} from "./G52SameAnswer.t.sol";

library RowC29 {
    function show(string memory who, bool ok, bytes memory r) internal pure {
        if (!ok) { console2.log(who, "REFUSED, bytes", r.length); return; }
        RoutePlan memory p = abi.decode(r, (RoutePlan));
        route(who, "best", p.best);
        if (p.hasFallback) route(who, "fallback", p.fallbackRoute);
    }

    function route(string memory who, string memory which, Route memory rt) internal pure {
        console2.log(who, which);
        console2.log("    totalOut / singleOut", rt.totalOut, rt.singleOut);
        console2.log("    floor / impactBps / estGas", rt.singleOutFloor, rt.expectedImpactBps, rt.estGas);
        for (uint256 h; h < rt.hops.length; ++h) {
            Hop memory hp = rt.hops[h];
            console2.log("    hop", h, hp.tokenIn, hp.tokenOut);
            console2.log("      hop in / out", hp.amountIn, hp.expectedOut);
            for (uint256 l; l < hp.legs.length; ++l) {
                Leg memory lg = hp.legs[l];
                console2.log("      leg", lg.pool, uint256(lg.kind), uint256(lg.fee));
                console2.log("        leg in / out", lg.amountIn, lg.expectedOut);
            }
        }
    }

    function v2(address p, bool found, address a, address b, uint256 ra, uint256 rb) internal pure {
        console2.log(found ? "book V2 found  " : "book V2 curated", p);
        console2.log("    pair", a, b);
        console2.log("    reserves (first, second)", ra, rb);
    }

    function v4(address row, uint24 fee, int24 ts, int24 tick, int24 lo, int24 hi, uint128 liq) internal pure {
        console2.log("book V4 curated", row);
        console2.log("    fee / spacing", uint256(fee), uint256(uint24(ts)));
        console2.log("    tick", int256(tick));
        console2.log("    range lower", int256(lo));
        console2.log("    range upper", int256(hi));
        console2.log("    liquidity", uint256(liq));
    }
}

contract C29D10Row6771Test is MathBoundarySameAnswerTest {
    uint256 constant SEED = 6771;

    function _book(address a, address b, uint256 w) internal {
        uint16[4] memory pct = [uint16(100), 100, 120, 80];
        uint256 d = 1e22 + (w % 1000) * 9e19;
        uint256 rb = d * pct[(w >> 16) % 4] / 100;
        bool found = (w >> 32) % 4 == 0;
        address p = found ? _v2Found(a, b, d, rb) : _v2(a, b, d, rb);
        RowC29.v2(p, found, a, b, d, rb);
    }

    /// The two answers on one call; true when the bytes agree in the 4007 frame.
    function _both(string memory name, address a, address b, uint256 amt, uint256 g) internal returns (bool) {
        bytes memory q = abi.encodeCall(BlazePhoenixSolver.findBestRoutePlan, (a, b, amt));
        _cool();
        (bool okN, bytes memory rN) = address(solver).staticcall{gas: g}(q);
        _cool();
        (bool okR, bytes memory rR) = address(ref).staticcall{gas: g}(q);
        if (okN && okR) rR = Frame4007.carry(hub, rN, rR);
        bool same = okN == okR && keccak256(rN) == keccak256(rR);
        console2.log("== call", name, same ? "SAME" : "PART");
        console2.log("   tokenIn / amountIn", a, amt);
        RowC29.show("   solver   ", okN, rN);
        RowC29.show("   reference", okR, rR);
        return same;
    }

    function test_C29_D10_Row6771() public {
        uint256 seed = SEED;
        assertEq((seed >> 13) & 1, 0, "row: not the narrow shape");
        uint256 nDirect = 1 + seed % 9;
        assertEq(nDirect, 4, "row: four direct V2 books");
        assertEq((seed >> 8) & 1, 0, "row: no bridge");
        assertEq((seed >> 12) & 1, 1, "row: one full-range V4 book");
        console2.log("tA / tB", tA, tB);
        for (uint256 i; i < nDirect; ++i) _book(tA, tB, _w(seed, i));
        uint128 liq = uint128(1e22 + (_w(seed, 300) % 1000) * 9e19);
        _v4(3000, 60, 0, -887220, 887220, liq);
        RowC29.v4(address(uint160(uint256(BPC.computeV4PoolId(tA, tB, 3000, 60, address(0))))), 3000, 60, 0, -887220, 887220, liq);
        uint256 amt = (1 + (seed >> 16) % 9) * 10 ** (15 + (seed >> 24) % 5);
        assertEq(amt, 1e15, "row: the order");
        uint256 parted;
        if (!_both("tA->tB all gas", tA, tB, amt, gasleft())) ++parted;
        if (!_both("tA->tB SOLVE_GAS", tA, tB, amt, SOLVE_GAS)) ++parted;
        if (!_both("tB->tA all gas", tB, tA, amt, gasleft())) ++parted;
        if (!_both("tB->tA SOLVE_GAS", tB, tA, amt, SOLVE_GAS)) ++parted;
        assertEq(parted, 0, "D10 row 6771: the Solver and the reference part on this many of the four calls");
    }
}

contract C29G52Row9502Test is G52SameAnswerTest {
    uint256 constant SEED = 95028705811248794933102244471833195300120404;

    function _book(address a, address b, uint256 w) internal {
        uint16[4] memory pct = [uint16(100), 100, 120, 80];
        uint256 d = 1e21 * (1 + w % 1000);
        uint256 rb = d * pct[(w >> 16) % 4] / 100;
        bool found = (w >> 32) % 4 == 0;
        address p = found ? _v2Found(a, b, d, rb) : _v2(a, b, d, rb);
        RowC29.v2(p, found, a, b, d, rb);
    }

    function _both(string memory name, address a, address b, uint256 amt, uint256 g) internal returns (bool) {
        bytes memory q = abi.encodeCall(BlazePhoenixSolver.findBestRoutePlan, (a, b, amt));
        _cool();
        (bool okN, bytes memory rN) = address(solver).staticcall{gas: g}(q);
        _cool();
        (bool okR, bytes memory rR) = address(ref).staticcall{gas: g}(q);
        if (okN && okR) rR = Frame4007.carry(hub, rN, rR);
        bool same = okN == okR && keccak256(rN) == keccak256(rR);
        console2.log("== call", name, same ? "SAME" : "PART");
        console2.log("   tokenIn / amountIn", a, amt);
        RowC29.show("   solver   ", okN, rN);
        RowC29.show("   reference", okR, rR);
        return same;
    }

    function test_C29_G52_Row9502() public {
        uint256 seed = SEED;
        uint256 nDirect = seed % 5;
        assertEq(nDirect, 4, "row: four direct V2 books");
        uint256 nb = (seed >> 8) % 4;
        assertEq(nb, 3, "row: three bridges");
        assertEq((seed >> 12) & 1, 0, "row: no full-range V4 book");
        assertEq((seed >> 13) & 1, 1, "row: one narrow V4 book");
        console2.log("tA / tB", tA, tB);
        for (uint256 i; i < nDirect; ++i) _book(tA, tB, _w(seed, i));
        for (uint256 i; i < nb; ++i) { bridges.push(_token()); hub.addBridge(bridges[i]); console2.log("bridge", i, bridges[i]); }
        for (uint256 i; i < nb; ++i) {
            uint256 nx = 1 + (_w(seed, 50 + i) % 3);
            for (uint256 k; k < nx; ++k) {
                _book(tA, bridges[i], _w(seed, 100 + 10 * i + k));
                _book(bridges[i], tB, _w(seed, 200 + 10 * i + k));
            }
            for (uint256 j; j < i; ++j) if (_w(seed, 300 + 10 * i + j) % 2 == 0) _book(bridges[j], bridges[i], _w(seed, 400 + 10 * i + j));
        }
        int24 t = int24(int256(_w(seed, 501) % 41)) - 20;
        uint128 liq = uint128(1e22 * (1 + _w(seed, 502) % 10_000));
        _v4(100, 1, t, t - 4, t + 4, liq);
        RowC29.v4(address(uint160(uint256(BPC.computeV4PoolId(tA, tB, 100, 1, address(0))))), 100, 1, t, t - 4, t + 4, liq);
        uint256 amt = (1 + (seed >> 16) % 9) * 10 ** (15 + (seed >> 24) % 5);
        assertEq(amt, 5e18, "row: the order");
        uint256 parted;
        if (!_both("tA->tB all gas", tA, tB, amt, gasleft())) ++parted;
        if (!_both("tA->tB SOLVE_GAS", tA, tB, amt, SOLVE_GAS)) ++parted;
        if (!_both("tB->tA all gas", tB, tA, amt, gasleft())) ++parted;
        if (!_both("tB->tA SOLVE_GAS", tB, tA, amt, SOLVE_GAS)) ++parted;
        assertEq(parted, 0, "G52 row 9.502e43: the Solver and the reference part on this many of the four calls");
    }
}

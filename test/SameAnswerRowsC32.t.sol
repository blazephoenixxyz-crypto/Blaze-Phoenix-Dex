// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// THREE MORE ROWS WHERE THE SOLVER AND ITS FROZEN REFERENCE PART (diagnostic, 2026-12-08)
//
// With the two rows of test/SameAnswerRowsC29.t.sol closed (5441491), `testFuzz_G52_SameAnswer`
// is still red with an empty fuzz cache on three seeds of the fuzzer; each stops on a new row:
//
//   314489826864555                        (the repo's seed, 4 runs)
//   41141242679016527236888784983895       (seed 0xd305f5f685617745, 2 runs)
//   3561064541817202662281035381672388     (seed 0x8d071e3de76afd76, 8 runs)
//
// One generator, three seeds: `_row` is the body of `testFuzz_G52_SameAnswer` as it stands from
// 0d32d2f to 5441491 (the body and its helpers do not change in that range), with the books and
// the two plans printed. For each of the four calls it also prints one line
//
//   SIG <call> <solver digest> <reference digest> <class>
//
// where a digest covers the plan's amounts and leg kinds and fees but neither the pool addresses
// nor the gas estimate (so it can be compared across commits), and the class is SAME, REFUSAL,
// BOOKS (the best routes do not ride the same pools in the same order), PARTS (the same pools,
// other amounts) or OTHER (the best legs agree; a floor, an impact figure, the gas estimate or the
// fallback differs).
//
// The file is self-contained so that it compiles on every commit of that range. Run it with
// `--match-test test_C32_`. Local diagnostic: not for CI as it stands (the contract inherits the
// suite for its fixture, so an unfiltered run would run the inherited tests twice).

import {console2} from "forge-std/console2.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixCore as BPC, RoutePlan, Route, Hop, Leg} from "../src/BlazePhoenixCore.sol";
import {Frame4007} from "./ref/Frame4007.sol";
import {G52SameAnswerTest} from "./G52SameAnswer.t.sol";

library RowC32 {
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

    /// The pools of a route, hop by hop, in the plan's order.
    function books(Route memory rt) internal pure returns (bytes32 d) {
        d = keccak256(abi.encode(rt.hops.length));
        for (uint256 h; h < rt.hops.length; ++h) {
            d = keccak256(abi.encode(d, rt.hops[h].legs.length));
            for (uint256 l; l < rt.hops[h].legs.length; ++l) d = keccak256(abi.encode(d, rt.hops[h].legs[l].pool));
        }
    }

    /// The amounts of a route: no address, no gas estimate.
    function amounts(Route memory rt) internal pure returns (bytes32 d) {
        d = keccak256(abi.encode(rt.hops.length, rt.totalOut));
        for (uint256 h; h < rt.hops.length; ++h) {
            Hop memory hp = rt.hops[h];
            d = keccak256(abi.encode(d, hp.amountIn, hp.expectedOut, hp.legs.length));
            for (uint256 l; l < hp.legs.length; ++l) {
                Leg memory lg = hp.legs[l];
                d = keccak256(abi.encode(d, lg.kind, lg.fee, lg.amountIn, lg.expectedOut));
            }
        }
    }

    /// What can be compared across commits: the amounts of the best route and of the fallback.
    function digest(bool ok, bytes memory r) internal pure returns (bytes32) {
        if (!ok) return bytes32(0);
        RoutePlan memory p = abi.decode(r, (RoutePlan));
        return keccak256(abi.encode(amounts(p.best), p.hasFallback, p.hasFallback ? amounts(p.fallbackRoute) : bytes32(0)));
    }

    function classOf(bool okN, bytes memory rN, bool okR, bytes memory rR, bool same) internal pure returns (string memory) {
        if (same) return "SAME";
        if (okN != okR) return "REFUSAL";
        if (!okN) return "OTHER";
        RoutePlan memory n = abi.decode(rN, (RoutePlan));
        RoutePlan memory f = abi.decode(rR, (RoutePlan));
        if (books(n.best) != books(f.best)) return "BOOKS";
        if (amounts(n.best) != amounts(f.best)) return "PARTS";
        return "OTHER";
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

contract C32G52RowsTest is G52SameAnswerTest {
    /// `_v2Rand` of the suite, with the book printed.
    function _book(address a, address b, uint256 w) internal {
        uint16[4] memory pct = [uint16(100), 100, 120, 80];
        uint256 d = 1e21 * (1 + w % 1000);
        uint256 rb = d * pct[(w >> 16) % 4] / 100;
        bool found = (w >> 32) % 4 == 0;
        address p = found ? _v2Found(a, b, d, rb) : _v2(a, b, d, rb);
        RowC32.v2(p, found, a, b, d, rb);
    }

    /// The two answers on one call; true when the bytes agree in the 4007 frame.
    function _both(string memory name, address a, address b, uint256 amt, uint256 g) internal returns (bool) {
        bytes memory q = abi.encodeCall(BlazePhoenixSolver.findBestRoutePlan, (a, b, amt));
        _cool();
        (bool okN, bytes memory rN) = address(solver).staticcall{gas: g}(q);
        _cool();
        (bool okR, bytes memory rR) = address(ref).staticcall{gas: g}(q);
        bytes32 dR = RowC32.digest(okR, rR);
        if (okN && okR) rR = Frame4007.carry(hub, rN, rR);
        bool same = okN == okR && keccak256(rN) == keccak256(rR);
        console2.log("== call", name, same ? "SAME" : "PART");
        console2.log("   tokenIn / amountIn", a, amt);
        RowC32.show("   solver   ", okN, rN);
        RowC32.show("   reference", okR, rR);
        console2.log(string.concat("SIG ", name, " ", vm.toString(RowC32.digest(okN, rN)), " ", vm.toString(dR), " ", RowC32.classOf(okN, rN, okR, rR, same)));
        return same;
    }

    /// The body of `testFuzz_G52_SameAnswer` for one seed; the number of the four calls that part.
    function _row(uint256 seed) internal returns (uint256 parted) {
        console2.log("seed", seed);
        console2.log("tA / tB", tA, tB);
        uint256 nDirect = seed % 5;
        for (uint256 i; i < nDirect; ++i) _book(tA, tB, _w(seed, i));
        uint256 nb = (seed >> 8) % 4;
        for (uint256 i; i < nb; ++i) { bridges.push(_token()); hub.addBridge(bridges[i]); console2.log("bridge", i, bridges[i]); }
        for (uint256 i; i < nb; ++i) {
            uint256 nx = 1 + (_w(seed, 50 + i) % 3);
            for (uint256 k; k < nx; ++k) {
                _book(tA, bridges[i], _w(seed, 100 + 10 * i + k));
                _book(bridges[i], tB, _w(seed, 200 + 10 * i + k));
            }
            for (uint256 j; j < i; ++j) if (_w(seed, 300 + 10 * i + j) % 2 == 0) _book(bridges[j], bridges[i], _w(seed, 400 + 10 * i + j));
        }
        if ((seed >> 12) & 1 == 1) {
            uint128 liq0 = uint128(1e22 * (1 + _w(seed, 500) % 1000));
            _v4(3000, 60, 0, -887220, 887220, liq0);
            RowC32.v4(address(uint160(uint256(BPC.computeV4PoolId(tA, tB, 3000, 60, address(0))))), 3000, 60, 0, -887220, 887220, liq0);
        }
        if ((seed >> 13) & 1 == 1) {
            int24 t = int24(int256(_w(seed, 501) % 41)) - 20;
            uint128 liq1 = uint128(1e22 * (1 + _w(seed, 502) % 10_000));
            _v4(100, 1, t, t - 4, t + 4, liq1);
            RowC32.v4(address(uint160(uint256(BPC.computeV4PoolId(tA, tB, 100, 1, address(0))))), 100, 1, t, t - 4, t + 4, liq1);
        }
        uint256 amt = (1 + (seed >> 16) % 9) * 10 ** (15 + (seed >> 24) % 5);
        if (!_both("AB-all", tA, tB, amt, gasleft())) ++parted;
        if (!_both("AB-door", tA, tB, amt, SOLVE_GAS)) ++parted;
        if (!_both("BA-all", tB, tA, amt, gasleft())) ++parted;
        if (!_both("BA-door", tB, tA, amt, SOLVE_GAS)) ++parted;
    }

    function test_C32_G52_Row3144e14() public {
        assertEq(_row(314489826864555), 0, "G52 row 3.144e14: the Solver and the reference part on this many of the four calls");
    }

    function test_C32_G52_Row4114e31() public {
        assertEq(_row(41141242679016527236888784983895), 0, "G52 row 4.114e31: the Solver and the reference part on this many of the four calls");
    }

    function test_C32_G52_Row3561e33() public {
        assertEq(_row(3561064541817202662281035381672388), 0, "G52 row 3.561e33: the Solver and the reference part on this many of the four calls");
    }
}

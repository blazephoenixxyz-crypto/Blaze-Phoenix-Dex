// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import {console2} from "forge-std/Test.sol";
import {BlazePhoenixRouter} from "../../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, Route, Leg, Hop, PoolInfo} from "../../src/BlazePhoenixCore.sol";
import {TokenSweepBase} from "./TokenSweep.t.sol";

interface IErc20SM {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}
interface IPoolIdSM {
    function factory() external view returns (address);
    function token0() external view returns (address);
    function token1() external view returns (address);
}
interface IV2PairSM {
    function getReserves() external view returns (uint112, uint112, uint32);
    function swap(uint256, uint256, address, bytes calldata) external;
}
interface ISolidlyPoolSM {
    function getAmountOut(uint256, address) external view returns (uint256);
    function swap(uint256, uint256, address, bytes calldata) external;
}
interface IV3PoolSM {
    function swap(address, bool, int256, uint160, bytes calldata) external returns (int256, int256);
}

/// @notice The bench of `SwapTop10Matrix.t.sol`: the top-10 DEXes of each chain the router serves,
///         one cell per (pool, direction, size), and one `test_` per edge case. Reuses
///         `TokenSweepBase` (the Hub/Solver/Router/Quoter deploy, `_v4Wire`, fee and spacing rows)
///         and pins its own block per chain, because the top-10 of 2026-12-09 holds venues the
///         August fixtures' blocks predate.
///
///         What every settled cell asserts (the owner's order of 2026-12-09):
///          1. the dry run is the simulate of the exact calldata (`snapshotState`, `swapExactIn`,
///             `revertToState`) — the eth_call a wallet runs before it signs. Same state, same
///             block: the fill must equal it TO THE WEI, so no tolerance is used for it;
///          2. the real swap is sent with `userMinOut` = that dry run (the minimum at its exact
///             limit) and must settle, with the recipient's `balanceOf` delta equal to the return;
///          3. the exact door's `exactOut` (`Quoter.previewRouteExact`) is never above the fill and
///             within 1 bps of it — the band documented in test/fork/FidelityMatrix.t.sol:170 and
///             docs/papers/whitepaper-v2.3.1.md:1322-1331 (no new tolerance is introduced here);
///          4. the Router and the Hub hold 0 of both tokens afterwards;
///          5. the gas of the Router fill and of a direct swap on the same pool are logged as a
///             `GAS` TSV row; the direct swap's output is logged beside the Router's.
///         Sizes come from the pool's own `tokenIn` balance (an inferred proxy of its depth on a
///         concentrated pool; a V4 cell reads the chain's reference V3 pool instead, because the
///         PoolManager's balance is shared by every V4 pool). DUST and CAP may be refused, and a
///         refusal must carry `RouterE`; every other size must settle.
abstract contract SwapTop10MatrixBase is TokenSweepBase {
    struct Cell {
        string dex;
        address pool;     // 0 for a V4 cell: found among the Hub's V4 hits by `fee`
        address factory;  // asserted on the fork (0 for V4)
        address tA;
        address tB;
        uint24 fee;       // V4 selector only
        address ref;      // the pool whose tokenIn balance sizes the cell
    }

    address internal constant USER = address(0x5A11CE11);
    uint8 internal constant DUST = 0;
    uint8 internal constant SMALL = 1;
    uint8 internal constant MED = 2;
    uint8 internal constant P1 = 3;
    uint8 internal constant P5 = 4;
    uint8 internal constant CAP = 5;

    Cell[] internal cells;
    address private _cbPool;
    string[] private _reds;

    function _chain() internal pure virtual returns (string memory);
    function _pinBlock() internal pure virtual returns (uint256);
    function _wire() internal virtual;
    function _cells() internal virtual;

    function _n() internal pure override returns (uint256) { return 0; }
    function _at(uint256) internal pure override returns (string memory, address) { return ("", address(0)); }
    function _label() internal pure override returns (string memory) { return " swap top-10 matrix"; }

    /// Every chain on dRPC, Base included (the owner's order of 2026-12-09). foundry.toml routes the
    /// `base` alias to the public endpoint for a measured reason (its comment at l.212-237);
    /// SWAPMATRIX_BASE_PUBLIC=1 takes that alias instead.
    function setUp() public {
        string memory key = vm.envOr("DRPC_KEY", string(""));
        if (bytes(key).length == 0) { vm.skip(true); return; }
        string memory c = _chain();
        if (keccak256(bytes(c)) == keccak256("base") && vm.envOr("SWAPMATRIX_BASE_PUBLIC", false)) {
            vm.createSelectFork("base", _pinBlock());
        } else {
            vm.createSelectFork(string.concat("https://lb.drpc.live/", c, "/", key), _pinBlock());
        }
        _wire();
        _cells();
    }

    // ───────────────────────────── pool identity ─────────────────────────────

    /// The pool is the one written in the file: factory, tokens and liquidity read on the fork.
    function _assertIdentity(uint256 i) internal view {
        Cell memory c = cells[i];
        if (c.pool == address(0)) return;
        assertEq(IPoolIdSM(c.pool).factory(), c.factory, string.concat(c.dex, ": factory"));
        (address t0, address t1) = c.tA < c.tB ? (c.tA, c.tB) : (c.tB, c.tA);
        assertEq(IPoolIdSM(c.pool).token0(), t0, string.concat(c.dex, ": token0"));
        assertEq(IPoolIdSM(c.pool).token1(), t1, string.concat(c.dex, ": token1"));
        assertGt(IErc20SM(c.tA).balanceOf(c.pool), 0, string.concat(c.dex, ": no tA liquidity"));
        assertGt(IErc20SM(c.tB).balanceOf(c.pool), 0, string.concat(c.dex, ": no tB liquidity"));
    }

    /// The Hub's own row for the pool (its kind, fee, spacing, hooks). A pool the Hub does not
    /// discover is a red cell: the router cannot see the venue.
    function _hit(Cell memory c) internal view returns (PoolInfo memory h) {
        PoolInfo[] memory hits = hub.discoverFor(c.tA, c.tB);
        for (uint256 k; k < hits.length; ++k) {
            if (hits[k].pool == address(0)) continue;
            bool v4 = hits[k].kind == BPC.KIND_V4 || hits[k].kind == BPC.KIND_V4_NATIVE;
            if (c.pool != address(0) ? hits[k].pool == c.pool : (v4 && hits[k].fee == c.fee)) return hits[k];
        }
        revert(string.concat(c.dex, ": pool not discovered by the Hub"));
    }

    /// One leg, filled as the Solver fills it (BlazePhoenixSolver.sol:1536-1545).
    function _leg(PoolInfo memory h, address tIn, uint256 amt) internal pure returns (Leg memory) {
        return Leg({
            pool: h.pool, hooks: h.hooks, kind: h.kind, fee: h.fee, tickSpacing: h.tickSpacing,
            zeroForOne: h.token0 == tIn, stable: h.stable, amountIn: amt, expectedOut: 0,
            auxId: BPC.kindHasAny(h.kind, BPC.A_CONC_SING)
                ? bytes32(uint256(uint160(h.token0 == tIn ? h.token1 : h.token0))) : bytes32(0)
        });
    }

    function _wrap(Hop[] memory hops) internal pure returns (Route memory) {
        return Route({hops: hops, totalOut: 0, singleOut: 0, singleOutFloor: 0, expectedImpactBps: 0,
            confidenceWad: 0, estGas: 0, hasSurplus: false, isV4Bundle: false});
    }

    function _route1(uint256 i, address tIn, address tOut, uint256 amt) internal view returns (Route memory) {
        Leg[] memory legs = new Leg[](1);
        legs[0] = _leg(_hit(cells[i]), tIn, amt);
        Hop[] memory hops = new Hop[](1);
        hops[0] = Hop({tokenIn: tIn, tokenOut: tOut, amountIn: amt, expectedOut: 0, legs: legs});
        return _wrap(hops);
    }

    function _size(uint256 i, address tIn, uint8 s) internal view returns (uint256 a) {
        if (s == DUST) return 1000;
        Cell memory c = cells[i];
        uint256 bal = IErc20SM(tIn).balanceOf(c.ref == address(0) ? c.pool : c.ref);
        a = s == SMALL ? bal / 10_000 : s == MED ? bal / 1_000 : s == P1 ? bal / 100 : s == P5 ? bal / 20 : bal / 2;
        if (a == 0) a = 1;
    }

    function _sizeName(uint8 s) internal pure returns (string memory) {
        return s == DUST ? "dust" : s == SMALL ? "small" : s == MED ? "med" : s == P1 ? "p1" : s == P5 ? "p5" : "cap";
    }

    // ───────────────────────────── the cell ─────────────────────────────

    function _fund(address tIn, uint256 amt) internal {
        deal(tIn, USER, amt);
        vm.prank(USER);
        IErc20SM(tIn).approve(address(router), amt);
    }

    function _assertEmpty(address a, address b, string memory tag) internal view {
        assertEq(IErc20SM(a).balanceOf(address(router)), 0, string.concat(tag, ": Router holds tokenIn"));
        assertEq(IErc20SM(b).balanceOf(address(router)), 0, string.concat(tag, ": Router holds tokenOut"));
        assertEq(IErc20SM(a).balanceOf(address(hub)), 0, string.concat(tag, ": Hub holds tokenIn"));
        assertEq(IErc20SM(b).balanceOf(address(hub)), 0, string.concat(tag, ": Hub holds tokenOut"));
    }

    function _assertRouterE(bytes memory err, uint16 code, string memory tag) internal pure {
        assertEq(err.length, 36, string.concat(tag, ": not a RouterE(uint16) revert"));
        assertEq(bytes4(err), BlazePhoenixRouter.RouterE.selector, string.concat(tag, ": selector"));
        uint256 got;
        assembly { got := mload(add(err, 36)) }
        if (code != type(uint16).max) assertEq(got, code, string.concat(tag, ": RouterE code"));
    }

    /// The dry run: the exact calldata simulated on this state, then the state put back.
    function _dryRun(Route memory r, address tIn, uint256 amt) internal returns (bool ok, uint256 sim, bytes memory err) {
        uint256 snap = vm.snapshotState();
        _fund(tIn, amt);
        vm.prank(USER);
        try router.swapExactIn(r, amt, 1, USER, block.timestamp) returns (uint256 o) { ok = true; sim = o; }
        catch (bytes memory e) { err = e; }
        vm.revertToStateAndDelete(snap);
    }

    /// Runs one size cell; `dir` true is tA -> tB.
    function _cell(uint256 i, bool dir, uint8 s) internal {
        _assertIdentity(i);
        Cell memory c = cells[i];
        (address tIn, address tOut) = dir ? (c.tA, c.tB) : (c.tB, c.tA);
        uint256 amt = _size(i, tIn, s);
        string memory tag = string.concat(_chain(), "/", c.dex, "/", dir ? "AtoB" : "BtoA", "/", _sizeName(s));
        Route memory r = _route1(i, tIn, tOut, amt);

        (bool ok, uint256 sim, bytes memory err) = _dryRun(r, tIn, amt);
        if (!ok) {
            assertTrue(s == DUST || s == CAP, string.concat(tag, ": the dry run reverted at a size that must settle"));
            _assertRouterE(err, type(uint16).max, tag);
            _assertEmpty(tIn, tOut, tag);
            console2.log(string.concat("REFUSED\t", tag), uint256(uint32(bytes4(err))));
            return;
        }
        uint256 exactOut; bool exactOk;
        uint256 snap = vm.snapshotState();
        try quoter.previewRouteExact(r, amt) returns (Route memory, uint256 x) { exactOut = x; exactOk = true; } catch {}
        vm.revertToStateAndDelete(snap);

        uint256 direct; uint256 gDirect;
        snap = vm.snapshotState();
        (direct, gDirect) = _direct(c, tIn, amt);
        vm.revertToStateAndDelete(snap);

        _fund(tIn, amt);
        uint256 before = IErc20SM(tOut).balanceOf(USER);
        vm.prank(USER);
        uint256 g0 = gasleft();
        uint256 out = router.swapExactIn(r, amt, sim, USER, block.timestamp);
        uint256 gRouter = g0 - gasleft();

        assertEq(IErc20SM(tOut).balanceOf(USER) - before, out, string.concat(tag, ": balanceOf delta != return"));
        assertEq(out, sim, string.concat(tag, ": fill != dry run (same state, same block)"));
        assertTrue(exactOk, string.concat(tag, ": the exact door reverted on a route that settles"));
        assertLe(exactOut, out, string.concat(tag, ": exact door above the fill (FidelityMatrix.t.sol:170)"));
        assertLe((out - exactOut) * 10_000, exactOut, string.concat(tag, ": exact door > 1 bps under the fill (whitepaper-v2.3.1.md:1322)"));
        // A one-leg route through a pool never beats that pool taken directly (the fee is on the input).
        if (direct > 0) assertLe(out, direct, string.concat(tag, ": the Router beat the pool it routes through"));
        _assertEmpty(tIn, tOut, tag);
        console2.log(string.concat("SPENT\t", tag), amt - IErc20SM(tIn).balanceOf(USER));
        _gasRow(tag, amt, out, exactOut, direct, gRouter, gDirect);
    }

    function _gasRow(string memory tag, uint256 amt, uint256 out, uint256 exactOut, uint256 direct, uint256 gR, uint256 gD) internal pure {
        console2.log(string.concat("GAS\t", tag, "\tamt/out/exact/direct/gasRouter/gasDirect\t",
            vm.toString(amt), "\t", vm.toString(out), "\t", vm.toString(exactOut), "\t",
            vm.toString(direct), "\t", vm.toString(gR), "\t", vm.toString(gD)));
    }

    // ───────────────────────────── the direct reference ─────────────────────────────

    /// The same input straight into the pool, outside the Router: the reference the owner asked
    /// for. V2 at the 0.3 % fee of Uniswap V2 (Base UniV2 is the only V2 row), Solidly through the
    /// pool's own `getAmountOut`, the concentrated families through `swap` with this contract
    /// paying the callback. A V4 pool has no direct path here (logged as 0).
    function _direct(Cell memory c, address tIn, uint256 amt) internal returns (uint256 out, uint256 g) {
        if (c.pool == address(0)) return (0, 0);
        PoolInfo memory h = _hit(c);
        address tOut = tIn == c.tA ? c.tB : c.tA;
        deal(tIn, address(this), amt);
        uint256 b0 = IErc20SM(tOut).balanceOf(address(this));
        uint256 g0 = gasleft();
        bool zfo = IPoolIdSM(c.pool).token0() == tIn;
        if (h.kind == BPC.KIND_V2 || h.kind == BPC.KIND_SOLIDLY) {
            uint256 o;
            if (h.kind == BPC.KIND_SOLIDLY) {
                o = ISolidlyPoolSM(c.pool).getAmountOut(amt, tIn);
            } else {
                (uint112 r0, uint112 r1, ) = IV2PairSM(c.pool).getReserves();
                (uint256 ri, uint256 ro) = zfo ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
                o = (amt * 997 * ro) / (ri * 1000 + amt * 997);
            }
            IErc20SM(tIn).transfer(c.pool, amt);
            try IV2PairSM(c.pool).swap(zfo ? 0 : o, zfo ? o : 0, address(this), "") {} catch { return (0, 0); }
        } else {
            _cbPool = c.pool;
            try IV3PoolSM(c.pool).swap(address(this), zfo, int256(amt),
                zfo ? 4295128740 : 1461446703485210103287273052203988822378723970341, "") {} catch { _cbPool = address(0); return (0, 0); }
            _cbPool = address(0);
        }
        g = g0 - gasleft();
        out = IErc20SM(tOut).balanceOf(address(this)) - b0;
    }

    function _pay(int256 d0, int256 d1) internal {
        require(msg.sender == _cbPool && _cbPool != address(0), "callback: not the pool under test");
        if (d0 > 0) IErc20SM(IPoolIdSM(msg.sender).token0()).transfer(msg.sender, uint256(d0));
        if (d1 > 0) IErc20SM(IPoolIdSM(msg.sender).token1()).transfer(msg.sender, uint256(d1));
    }
    function uniswapV3SwapCallback(int256 a, int256 b, bytes calldata) external { _pay(a, b); }
    function pancakeV3SwapCallback(int256 a, int256 b, bytes calldata) external { _pay(a, b); }
    function algebraSwapCallback(int256 a, int256 b, bytes calldata) external { _pay(a, b); }

    // ───────────────────────────── edge cases ─────────────────────────────

    function _settleAt(uint256 i, uint256 minOut, uint256 deadline) internal returns (bool ok, uint256 out, bytes memory err) {
        Cell memory c = cells[i];
        uint256 amt = _size(i, c.tA, SMALL);
        Route memory r = _route1(i, c.tA, c.tB, amt);
        _fund(c.tA, amt);
        vm.prank(USER);
        try router.swapExactIn(r, amt, minOut, USER, deadline) returns (uint256 o) { ok = true; out = o; }
        catch (bytes memory e) { err = e; }
    }

    function _simSmall(uint256 i) internal returns (uint256 sim) {
        Cell memory c = cells[i];
        uint256 amt = _size(i, c.tA, SMALL);
        bool ok; bytes memory err;
        (ok, sim, err) = _dryRun(_route1(i, c.tA, c.tB, amt), c.tA, amt);
        assertTrue(ok, string.concat(c.dex, ": the small dry run reverted"));
    }

    /// minOut at the dry run's exact value settles.
    function _edgeMinOutExact(uint256 i) internal {
        _assertIdentity(i);
        uint256 sim = _simSmall(i);
        (bool ok, uint256 out, ) = _settleAt(i, sim, block.timestamp);
        assertTrue(ok, "minOut == dry run must settle");
        assertEq(out, sim, "fill != dry run");
        _assertEmpty(cells[i].tA, cells[i].tB, cells[i].dex);
    }

    /// minOut one wei above the dry run is refused with RouterE(5) (BlazePhoenixRouter.sol:1729),
    /// and nothing is left behind: the user keeps the input, the Router and the Hub hold nothing.
    function _edgeMinOutPlusOne(uint256 i) internal {
        _assertIdentity(i);
        uint256 sim = _simSmall(i);
        uint256 amt = _size(i, cells[i].tA, SMALL);
        (bool ok, , bytes memory err) = _settleAt(i, sim + 1, block.timestamp);
        assertFalse(ok, "minOut + 1 wei must be refused");
        _assertRouterE(err, 5, "minOut+1");
        assertEq(IErc20SM(cells[i].tA).balanceOf(USER), amt, "the refused input must stay with the user");
        _assertEmpty(cells[i].tA, cells[i].tB, cells[i].dex);
    }

    /// A deadline one second in the past is refused with RouterE(4) (BlazePhoenixRouter.sol:620);
    /// a deadline equal to now settles.
    function _edgeDeadline(uint256 i) internal {
        _assertIdentity(i);
        (bool ok, , bytes memory err) = _settleAt(i, 1, block.timestamp - 1);
        assertFalse(ok, "an expired deadline must be refused");
        _assertRouterE(err, 4, "deadline");
        _assertEmpty(cells[i].tA, cells[i].tB, cells[i].dex);
        (ok, , ) = _settleAt(i, 1, block.timestamp);
        assertTrue(ok, "deadline == now must settle");
    }

    /// userMinOut = 0 is refused with RouterE(10) (BlazePhoenixRouter.sol:458).
    function _edgeZeroMinOut(uint256 i) internal {
        (bool ok, , bytes memory err) = _settleAt(i, 0, block.timestamp);
        assertFalse(ok, "minOut 0 must be refused");
        _assertRouterE(err, 10, "minOut0");
    }

    /// Native ETH in through `swapExactInNative` (BlazePhoenixRouter.sol:518), on a cell whose tA
    /// is the chain's WETH: the dry run of the same call, then the fill to the wei.
    function _edgeNativeIn(uint256 i) internal {
        _assertIdentity(i);
        Cell memory c = cells[i];
        assertEq(c.tA, _weth(), "the native cell must start in WETH");
        uint256 amt = _size(i, c.tA, SMALL);
        Route memory r = _route1(i, c.tA, c.tB, amt);
        vm.deal(USER, amt * 2);
        uint256 snap = vm.snapshotState();
        vm.prank(USER);
        uint256 sim = router.swapExactInNative{value: amt}(r, 1, USER, block.timestamp);
        vm.revertToStateAndDelete(snap);
        uint256 before = IErc20SM(c.tB).balanceOf(USER);
        vm.prank(USER);
        uint256 g0 = gasleft();
        uint256 out = router.swapExactInNative{value: amt}(r, sim, USER, block.timestamp);
        uint256 g = g0 - gasleft();
        assertEq(out, sim, "native fill != dry run");
        assertEq(IErc20SM(c.tB).balanceOf(USER) - before, out, "native delta != return");
        assertEq(address(router).balance, 0, "Router holds ETH");
        _assertEmpty(c.tA, c.tB, "native");
        _gasRow(string.concat(_chain(), "/", c.dex, "/nativeIn"), amt, out, 0, 0, g, 0);
    }

    /// Two hops over two different DEXes: tA -(cell i)-> mid -(cell j)-> tB, mid shared.
    function _twoHop(uint256 i, uint256 j, address a, address mid, address b) internal {
        _assertIdentity(i); _assertIdentity(j);
        uint256 amt = _size(i, a, SMALL);
        // The second hop's planned input is the first hop's own dry run, as a plan would carry it.
        (bool ok0, uint256 midOut, ) = _dryRun(_route1(i, a, mid, amt), a, amt);
        assertTrue(ok0, "2hop: the first hop's dry run reverted");
        Hop[] memory hops = new Hop[](2);
        Leg[] memory l0 = new Leg[](1); l0[0] = _leg(_hit(cells[i]), a, amt);
        Leg[] memory l1 = new Leg[](1); l1[0] = _leg(_hit(cells[j]), mid, midOut);
        hops[0] = Hop({tokenIn: a, tokenOut: mid, amountIn: amt, expectedOut: midOut, legs: l0});
        hops[1] = Hop({tokenIn: mid, tokenOut: b, amountIn: midOut, expectedOut: 0, legs: l1});
        Route memory r = _wrap(hops);
        (bool ok, uint256 sim, bytes memory err) = _dryRun(r, a, amt);
        if (!ok) { _assertRouterE(err, type(uint16).max, "2hop"); revert("2hop: the dry run reverted"); }
        _fund(a, amt);
        vm.prank(USER);
        uint256 g0 = gasleft();
        uint256 out = router.swapExactIn(r, amt, sim, USER, block.timestamp);
        uint256 g = g0 - gasleft();
        assertEq(out, sim, "2hop fill != dry run");
        _assertEmpty(a, b, "2hop"); _assertEmpty(mid, b, "2hop mid");
        _gasRow(string.concat(_chain(), "/2hop/", cells[i].dex, "+", cells[j].dex), amt, out, 0, 0, g, 0);
    }

    /// Three hops: MAX_HOPS = 2 (BlazePhoenixCore.sol:140) and the Router refuses with RouterE(3)
    /// (BlazePhoenixRouter.sol:1068). A refusal cell, not a skip.
    function _threeHopRefused(uint256 i) internal {
        Cell memory c = cells[i];
        uint256 amt = _size(i, c.tA, SMALL);
        Hop[] memory hops = new Hop[](3);
        for (uint256 k; k < 3; ++k) {
            Leg[] memory l = new Leg[](1);
            bool fwd = k != 1;
            l[0] = _leg(_hit(c), fwd ? c.tA : c.tB, k == 0 ? amt : 0);
            hops[k] = Hop({tokenIn: fwd ? c.tA : c.tB, tokenOut: fwd ? c.tB : c.tA, amountIn: k == 0 ? amt : 0, expectedOut: 0, legs: l});
        }
        _fund(c.tA, amt);
        vm.prank(USER);
        try router.swapExactIn(_wrap(hops), amt, 1, USER, block.timestamp) returns (uint256) {
            revert("3 hops must be refused");
        } catch (bytes memory err) { _assertRouterE(err, 3, "3hop"); }
        _assertEmpty(c.tA, c.tB, "3hop");
    }

    /// One hop split 50/50 over two pools of the same pair (cells i and j).
    function _split(uint256 i, uint256 j) internal {
        _assertIdentity(i); _assertIdentity(j);
        Cell memory c = cells[i];
        uint256 amt = _size(i, c.tA, SMALL);
        uint256 half = amt / 2;
        Leg[] memory legs = new Leg[](2);
        legs[0] = _leg(_hit(c), c.tA, half);
        legs[1] = _leg(_hit(cells[j]), c.tA, amt - half);
        Hop[] memory hops = new Hop[](1);
        hops[0] = Hop({tokenIn: c.tA, tokenOut: c.tB, amountIn: amt, expectedOut: 0, legs: legs});
        Route memory r = _wrap(hops);
        (bool ok, uint256 sim, ) = _dryRun(r, c.tA, amt);
        assertTrue(ok, "split: the dry run reverted");
        _fund(c.tA, amt);
        vm.prank(USER);
        uint256 g0 = gasleft();
        uint256 out = router.swapExactIn(r, amt, sim, USER, block.timestamp);
        uint256 g = g0 - gasleft();
        assertEq(out, sim, "split fill != dry run");
        _assertEmpty(c.tA, c.tB, "split");
        _gasRow(string.concat(_chain(), "/split/", c.dex, "+", cells[j].dex), amt, out, 0, 0, g, 0);
    }

    // ───────────────────────────── the mega test ─────────────────────────────

    /// External so the mega test can catch one cell's failure and go on. Not a test.
    function cellExt(uint256 i, bool dir, uint8 s) external {
        require(msg.sender == address(this), "self only");
        _cell(i, dir, s);
    }

    /// Every (pool, direction, size) of the chain; each cell on the same pinned state; fails once
    /// at the end with the list of every red cell.
    function _mega() internal {
        for (uint256 i; i < cells.length; ++i) {
            for (uint256 d; d < 2; ++d) {
                for (uint8 s; s <= CAP; ++s) {
                    uint256 snap = vm.snapshotState();
                    try this.cellExt(i, d == 0, s) {}
                    catch (bytes memory e) {
                        _reds.push(string.concat(cells[i].dex, d == 0 ? "/AtoB/" : "/BtoA/", _sizeName(s), " ", _reason(e)));
                    }
                    vm.revertToStateAndDelete(snap);
                }
            }
        }
        string memory all;
        for (uint256 k; k < _reds.length; ++k) all = string.concat(all, "\n  RED ", _reds[k]);
        console2.log(string.concat("MEGA ", _chain(), " cells=", vm.toString(cells.length * 12), " red=", vm.toString(_reds.length)));
        assertEq(_reds.length, 0, string.concat("red cells:", all));
    }

    function _reason(bytes memory e) internal pure returns (string memory) {
        if (e.length >= 68 && bytes4(e) == 0x08c379a0) {
            bytes memory s = new bytes(e.length - 4);
            for (uint256 k; k < s.length; ++k) s[k] = e[k + 4];
            return abi.decode(s, (string));
        }
        return vm.toString(e);
    }
}

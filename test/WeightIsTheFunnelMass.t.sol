// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

/// @title EQ-W: the weight of a row is the mass the funnel judged it on
/// @notice Red at 48340b8 (since 6a5b546, "the weights are the depths"): a singleton book weighed
///         the declared side of its current tick while the funnel (`Solver._dropDust`) seats it on
///         max(declared, held over FUNNEL_STRETCHES). Read on `BlazePhoenixMath.select` alone,
///         with the oracle written here from the figures the funnel itself reads
///         (`BPC.outSide18`, `BPC.v4Held`, `BPC.to18`): no Solver, no psi.
/// @dev    Mutants: [eqw-1] (the mass is the declared side again), [eqw-2] (the weight's horizon
///         is one stretch, not the funnel's).

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixMath, IHubMath} from "../src/BlazePhoenixMath.sol";
import {BlazePhoenixCore as BPC, PoolInfo, MAX_LEGS_PER_HOP} from "../src/BlazePhoenixCore.sol";
import {MockV4TickManager} from "./mocks/MockV4TickManager.sol";

contract HubOfOneManager {
    address public v4PoolManager;
    constructor(address m) { v4PoolManager = m; }
    function getSlot(bytes32) external pure returns (uint256) { return 0; }
    function discoverFor(address, address) external pure returns (PoolInfo[] memory r) { return r; }
}

contract WeightIsTheFunnelMassTest is Test {
    int24 internal constant TS = 60;
    address internal constant T0 = address(0xA11CE);   // tokenIn (zeroForOne)
    address internal constant T1 = address(0xB0B);
    uint256 internal constant C = type(uint128).max;
    MockV4TickManager internal mgr;
    IHubMath internal hub;
    uint24 internal nextFee = 100;

    function setUp() public {
        mgr = new MockV4TickManager();
        hub = IHubMath(address(new HubOfOneManager(address(mgr))));
    }

    /// A book thin on its current tick and `liqDeep` on the range under it. `below`: priced at
    /// tick -1 (sqrtP under 1, so one wei of liquidity declares nothing) instead of tick 1.
    function _book(uint128 liqNow, uint128 liqDeep, bool below) internal returns (PoolInfo memory p, bytes32 pid) {
        uint24 fee = nextFee++;
        pid = BPC.computeV4PoolId(T0, T1, fee, TS, address(0));
        int24 lo = below ? int24(-60) : int24(0);
        mgr.initialize(pid, mgr.sqrtAt(below ? int24(-1) : int24(1)), below ? int24(-1) : int24(1), fee);
        if (liqNow != 0) mgr.addPosition(pid, lo, lo + 60, TS, liqNow);
        if (liqDeep != 0) mgr.addPosition(pid, -6000, lo, TS, liqDeep);
        p = PoolInfo({active: true, stable: false, kind: BPC.KIND_V4, fee: fee, tickSpacing: TS,
            token0: T0, token1: T1, pool: address(uint160(uint256(pid))), hooks: address(0)});
    }

    /// What the probe hands the split (`_quoteArms` mass, floored by `_buildHop`) and what the
    /// funnel judges the book on (`_dropDust` / `_heldBooks`), both from Core, outside the Math.
    function _oracle(bytes32 pid, uint8 dOut) internal view returns (uint256 depth, uint256 funnel, uint256 held, uint256 v) {
        (uint160 sp, uint128 liq, , , ) = BPC.v4SqrtAndLiq(address(mgr), pid);
        uint256 decl = BPC.outSide18(liq, sp, true, dOut);
        v = uint256(liq) * sp / (1 << 96);
        held = BPC.v4Held(address(mgr), pid, TS, true, 2);
        uint256 h18 = BPC.to18(held > C ? C : held, dOut);
        funnel = decl == 0 ? 0 : (h18 > decl ? h18 : decl);   // a book that declares nothing is not walked
        depth = decl == 0 ? 1 : decl;
    }

    /// The book beside one pair row of depth `pairDepth`, one rate: the weights `select` returns.
    function _weights(PoolInfo memory book, uint256 bookDepth, uint256 pairDepth)
        internal view returns (uint256 wBook, uint256 wPair, uint256 sum)
    {
        PoolInfo[] memory c = new PoolInfo[](2);
        c[0] = book;
        c[1] = PoolInfo({active: true, stable: false, kind: BPC.KIND_V2, fee: 3000, tickSpacing: 0,
            token0: T0, token1: T1, pool: address(0x2222), hooks: address(0)});
        uint256[] memory rates = new uint256[](2);
        uint256[] memory depths = new uint256[](2);
        uint256[] memory bals = new uint256[](2);
        uint256[] memory fe = new uint256[](2);
        (rates[0], rates[1]) = (1e18, 1e18);
        (depths[0], depths[1]) = (bookDepth, pairDepth);
        bals[1] = type(uint128).max;
        (fe[0], fe[1]) = (3000, 3000);
        (uint256 nBand, uint256 n, uint256 s, uint256[] memory map, uint256[] memory psis) =
            BlazePhoenixMath.select(rates, depths, bals, fe, c, T0, hub, MAX_LEGS_PER_HOP);
        assertEq(nBand, 2, "premise: both rows are in the band");
        assertEq(n, 2, "premise: both rows reach the split");
        (wBook, wPair) = map[0] == 0 ? (psis[0], psis[1]) : (psis[1], psis[0]);
        sum = s;
    }

    /// THE FINDING, on the weights. Current tick 1 wei, the range under it 1e24: the funnel seats
    /// the book on what it holds; the split must feed it on the same figure, to the wei.
    function test_EQW_AThinTickDeepNeighbourBookWeighsWhatItHolds() public {
        (PoolInfo memory p, bytes32 pid) = _book(1, 1_000_000e18, false);
        (uint256 depth, uint256 funnel, , ) = _oracle(pid, 18);
        assertGt(funnel, 1e23, "fixture: the book holds capital next to its tick");
        assertEq(depth, 1, "fixture: its current tick declares one wei");
        (uint256 wBook, uint256 wPair, uint256 sum) = _weights(p, depth, 100_000e18);
        assertEq(wBook, funnel, "the book weighs other than the mass the funnel judged");
        assertEq(wPair, 100_000e18, "a row that is not a book weighs other than its depth");
        assertEq(sum, wBook + wPair, "the sum is not the weights'");
    }

    /// S2, the other direction: a book that holds LESS than it declares keeps its declared side.
    function test_EQW_ABookHoldingLessThanItDeclaresKeepsItsDeclaredSide() public {
        (PoolInfo memory p, bytes32 pid) = _book(1e24, 0, false);
        (uint256 depth, uint256 funnel, uint256 held, uint256 v) = _oracle(pid, 18);
        assertLt(held, v, "fixture: the walk reads less than the declared side");
        (uint256 wBook, , ) = _weights(p, depth, 100_000e18);
        assertEq(wBook, depth, "a walk under the declared side lowered the weight");
        assertEq(wBook, funnel, "the weight is not the funnel's mass");
    }

    /// A book that declares nothing (one wei under price 1) is not walked by the funnel and is
    /// not raised here: it keeps the floor, however deep the range under it.
    function test_EQW_ABookThatDeclaresNothingKeepsTheFloor() public {
        (PoolInfo memory p, bytes32 pid) = _book(1, 1_000_000e18, true);
        (uint256 depth, uint256 funnel, , uint256 v) = _oracle(pid, 18);
        assertEq(v, 0, "fixture: the current tick declares nothing");
        assertEq(funnel, 0, "fixture: the funnel does not walk it");
        (uint256 wBook, , ) = _weights(p, depth, 100_000e18);
        assertEq(wBook, 1, "a book that declares nothing was raised");
    }

    /// BLIND, the whole family of books: any liquidity on the tick and under it (0, 1 and the
    /// top included by the bounds), either side of price 1, tokenOut of 0 to 18 decimals, any
    /// pair depth. The weight is the funnel's figure to the wei; the pair's is its depth.
    function testFuzz_EQW_TheWeightIsTheMassTheFunnelJudged(
        uint128 liqNow, uint128 liqDeep, uint8 dOut, bool below, uint256 pairDepth
    ) public {
        liqNow = uint128(bound(liqNow, 1, uint128(type(int128).max) / 2));
        liqDeep = uint128(bound(liqDeep, 0, uint128(type(int128).max) / 2));
        dOut = uint8(bound(dOut, 0, 18));
        pairDepth = bound(pairDepth, 1, C * 1e18);
        (PoolInfo memory p, bytes32 pid) = _book(liqNow, liqDeep, below);
        (uint256 depth, uint256 funnel, , ) = _oracle(pid, dOut);
        (uint256 wBook, uint256 wPair, uint256 sum) = _weights(p, depth, pairDepth);
        assertEq(wBook, funnel == 0 ? 1 : funnel, "the book weighs other than the mass the funnel judged");
        assertEq(wPair, pairDepth, "a row that is not a book weighs other than its depth");
        assertEq(sum, wBook + wPair, "the sum is not the weights'");
    }

    /// THE LIMIT OF THE RULE, PINNED: past 18 decimals `to18` divides, and the weight (carried
    /// as a ratio, the Math reads no decimals) is never above the funnel's figure and under it
    /// by at most held / declared + 2 (the floor of the declared side, scaled).
    function test_EQW_Limit_PastEighteenDecimalsTheWeightIsTheFunnelMassUpToTheFloor() public {
        (PoolInfo memory p, bytes32 pid) = _book(1e18, 1_000_000e18, false);
        (uint256 depth, uint256 funnel, uint256 held, uint256 v) = _oracle(pid, 24);
        (uint256 wBook, , ) = _weights(p, depth, 1e12);
        emit log_named_uint("funnel_mass", funnel);
        emit log_named_uint("weight", wBook);
        assertLe(wBook, funnel, "the weight is above the funnel's mass");
        assertLe(funnel - wBook, held / v + 2, "the weight is under the funnel's mass by more than the floor");
    }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

/// @title EQ-READ on the walks: a book that reaches the split is walked once for its mass
/// @notice Red at f401ae4 (since c7a7898, EQ-W): a singleton book whose depth is above 1 was walked
///         by the band's vote (`BlazePhoenixMath._depthWeightedMedian`, sixteen stretches) and then
///         again by the weight (`_weights` -> `BPC.v4HeldMass`, the funnel's two stretches), same
///         key, same unbounded amount, no fee: the second walk is the first one's opening. The
///         mass now leaves the vote's walk (EQ-PREFIX: what a walk held when its
///         FUNNEL_STRETCHES-th stretch closed is the shorter walk's figure, at any bar and any
///         length). A book of depth 1 has no vote to lower and is not walked by the vote: the
///         weight still reads it, once.
/// @dev    Counted on `BlazePhoenixMath.select` alone, on the manager's storage: a walk reads the
///         price word twice and the liquidity word once, `v4SqrtAndLiq` reads each once; both
///         signatures are measured here on Core's public doors, never assumed.
///         Mutants: [eqr-1] (the weight walks again a book the vote walked), [eqr-2] (the mass the
///         vote's walk carries closes at one stretch, not the funnel's).

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixMath, IHubMath} from "../src/BlazePhoenixMath.sol";
import {BlazePhoenixCore as BPC, PoolInfo, MAX_LEGS_PER_HOP} from "../src/BlazePhoenixCore.sol";
import {MockV4TickManager} from "./mocks/MockV4TickManager.sol";
import {HubOfOneManager} from "./WeightIsTheFunnelMass.t.sol";

contract OneWalkPerBookTest is Test {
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

    function _book(uint128 liqNow, uint128 liqDeep) internal returns (PoolInfo memory p, bytes32 pid) {
        uint24 fee = nextFee++;
        pid = BPC.computeV4PoolId(T0, T1, fee, TS, address(0));
        mgr.initialize(pid, mgr.sqrtAt(1), 1, fee);
        if (liqNow != 0) mgr.addPosition(pid, 0, 60, TS, liqNow);
        if (liqDeep != 0) mgr.addPosition(pid, -6000, 0, TS, liqDeep);
        p = PoolInfo({active: true, stable: false, kind: BPC.KIND_V4, fee: fee, tickSpacing: TS,
            token0: T0, token1: T1, pool: address(uint160(uint256(pid))), hooks: address(0)});
    }

    /// The manager's storage keys behind a book's price word and liquidity word, read off the mock.
    function _keys(bytes32 pid) internal returns (bytes32 kPrice, bytes32 kLiq) {
        uint256 base = uint256(keccak256(abi.encode(pid, uint256(6))));
        vm.record();
        mgr.extsload(bytes32(base));
        (bytes32[] memory rd, ) = vm.accesses(address(mgr));
        kPrice = rd[0];
        vm.record();
        mgr.extsload(bytes32(base + 3));
        (rd, ) = vm.accesses(address(mgr));
        kLiq = rd[0];
    }

    function _count(bytes32 kPrice, bytes32 kLiq) internal returns (uint256 s, uint256 l) {
        (bytes32[] memory rd, ) = vm.accesses(address(mgr));
        for (uint256 i; i < rd.length; ++i) {
            if (rd[i] == kPrice) ++s;
            if (rd[i] == kLiq) ++l;
        }
    }

    /// Walks of `pid` in what was recorded: (price reads, liquidity reads) solved against the
    /// two signatures measured on Core's own doors.
    function _walks(bytes32 pid, uint256 s, uint256 l) internal returns (uint256 walks) {
        (bytes32 kP, bytes32 kL) = _keys(pid);
        vm.record();
        BPC.v4Held(address(mgr), pid, TS, true, 2);
        (uint256 sw, uint256 lw) = _count(kP, kL);
        vm.record();
        BPC.v4SqrtAndLiq(address(mgr), pid);
        (uint256 sq, uint256 lq) = _count(kP, kL);
        uint256 det = sw * lq - lw * sq;
        assertGt(det, 0, "instrument: a walk and a price read have the same signature");
        assertEq((s * lq - l * sq) % det, 0, "instrument: the reads are not a whole number of walks");
        walks = (s * lq - l * sq) / det;
    }

    /// One `select` over the book beside a pair row at the same rate: the book's weight, and the
    /// price and liquidity reads the manager served for it.
    function _select(PoolInfo memory book, bytes32 pid, uint256 bookDepth, uint256 pairDepth)
        internal returns (uint256 wBook, uint256 s, uint256 l)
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
        (bytes32 kP, bytes32 kL) = _keys(pid);
        vm.record();
        (uint256 nBand, uint256 n, , uint256[] memory map, uint256[] memory psis) =
            BlazePhoenixMath.select(rates, depths, bals, fe, c, T0, hub, MAX_LEGS_PER_HOP);
        (s, l) = _count(kP, kL);
        assertEq(nBand, 2, "premise: both rows are in the band");
        assertEq(n, 2, "premise: both rows reach the split");
        wBook = map[0] == 0 ? psis[0] : psis[1];
    }

    /// The funnel's figure for the book, from Core, outside the Math (`_dropDust` / `_heldBooks`).
    function _oracle(bytes32 pid) internal view returns (uint256 depth, uint256 funnel) {
        (uint160 sp, uint128 liq, , , ) = BPC.v4SqrtAndLiq(address(mgr), pid);
        uint256 decl = BPC.outSide18(liq, sp, true, 18);
        uint256 held = BPC.v4Held(address(mgr), pid, TS, true, 2);
        if (held > C) held = C;
        funnel = decl == 0 ? 1 : (held > decl ? held : decl);
        depth = decl == 0 ? 1 : decl;
    }

    /// THE FINDING. A book with a vote (depth above 1) and more under its tick than on it: the
    /// vote walks it, and the weight must not walk it again.
    function test_EQREAD_ABookTheVoteWalkedIsNotWalkedAgainForItsWeight() public {
        (PoolInfo memory p, bytes32 pid) = _book(1e18, 1e24);
        (uint256 depth, uint256 funnel) = _oracle(pid);
        assertGt(depth, 1, "fixture: the book has a vote to lower");
        assertGt(funnel, depth, "fixture: the book holds more than it declares");
        (uint256 w, uint256 s, uint256 l) = _select(p, pid, depth, 1e18);
        emit log_named_uint("walks_of_the_book", _walks(pid, s, l));
        assertEq(_walks(pid, s, l), 1, "the book is walked other than once in one select");
        assertEq(w, funnel, "the book weighs other than the mass the funnel judged");
    }

    /// CONTROL, green before and after: a book of depth 1 has no vote, and the weight reads it.
    function test_EQREAD_ABookOfDepthOneIsWalkedOnceByTheWeight() public {
        (PoolInfo memory p, bytes32 pid) = _book(1, 1e24);
        (uint256 depth, uint256 funnel) = _oracle(pid);
        assertEq(depth, 1, "fixture: one wei on the tick");
        (uint256 w, uint256 s, uint256 l) = _select(p, pid, depth, 1e18);
        assertEq(_walks(pid, s, l), 1, "the book is walked other than once in one select");
        assertEq(w, funnel, "the book weighs other than the mass the funnel judged");
    }

    /// BLIND, the family: any liquidity on the tick (1 and the top by the bounds) and under it
    /// (0 included), any pair depth. One walk, and the weight is the funnel's figure to the wei
    /// whichever of the two walks produced it.
    function testFuzz_EQREAD_OneWalkAndTheFunnelsMass(uint128 liqNow, uint128 liqDeep, uint256 pairDepth) public {
        liqNow = uint128(bound(liqNow, 1, uint128(type(int128).max) / 2));
        liqDeep = uint128(bound(liqDeep, 0, uint128(type(int128).max) / 2));
        pairDepth = bound(pairDepth, 1, C * 1e18);
        (PoolInfo memory p, bytes32 pid) = _book(liqNow, liqDeep);
        (uint256 depth, uint256 funnel) = _oracle(pid);
        (uint256 w, uint256 s, uint256 l) = _select(p, pid, depth, pairDepth);
        assertEq(_walks(pid, s, l), 1, "the book is walked other than once in one select");
        assertEq(w, funnel, "the book weighs other than the mass the funnel judged");
    }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// =============================================================================
//  ONE READ PER STATE EPOCH - the post-swap epoch of a reserves leg (V2, Solidly).
//
//  After a reserves leg executes, two doors asked the pair the same question in the same
//  state: the Router (Core.tickDepth18: getReserves + balanceOf x2 + decimals x2) and then
//  the Hub (Core.reservesHeld: getReserves + balanceOf x2). The owner of the gate measures
//  instead: the Router hands the Hub THE ASK (the one depth word no producer emits, the
//  anchor bit over a zero depth) and the hop's (tokenIn, tokenOut); the Hub runs the one
//  depth producer itself, and a non-zero mass on a reserves kind IS the held predicate.
//
//  Equality this file pins (S = registry word, L = the Hub's logs):
//      (S, L) after recordSwap(tIn, tOut, ASK)
//   == (S, L) after recordSwap(t0, t1, tickDepth18(pool, kind, t0, t1, 0, 0, in, out, zfo))
//  for every reserves kind, both directions, every reserve/balance/amount/decimals/clock.
//
//  RED on 0d32d2f (the tree before the change):
//    test_ReservesLeg_PoolIsReadOncePerPostSwapEpoch  (4 getReserves, 4 balanceOf)
//    testFuzz_AskEqualsTheRoutersOwnWord / test_Ask_* (the ask was an anchored zero depth)
// =============================================================================

import {Test, Vm} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../../src/BlazePhoenixSolver.sol";
import {BlazePhoenixRouter} from "../../src/BlazePhoenixRouter.sol";
import {BlazePhoenixCore as BPC, RoutePlan} from "../../src/BlazePhoenixCore.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockV2Pair} from "../mocks/MockV2Pair.sol";

contract RecordDepthOneReadTest is Test {
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    BlazePhoenixRouter router;
    MockERC20 tA;
    MockERC20 tB;
    MockV2Pair pair;
    address t0;
    address t1;
    bytes32 key;
    address user = address(0xBEEF);

    uint256 constant R = 1_000_000e18;

    function setUp() public {
        vm.warp(1_764_547_200);
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(0));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        router = new BlazePhoenixRouter(address(hub), address(solver), address(this), address(0xFEE1), address(0xFEE2));
        hub.setRoles(address(router), address(solver), address(0xC0DE));
        tA = new MockERC20("A", "A");
        tB = new MockERC20("B", "B");
        pair = new MockV2Pair(address(tA), address(tB));
        (t0, t1) = address(tA) < address(tB) ? (address(tA), address(tB)) : (address(tB), address(tA));
        MockERC20(t0).mint(address(pair), R);
        MockERC20(t1).mint(address(pair), R);
        pair.setReserves(uint112(R), uint112(R));
        hub.seedPool(address(pair), BPC.KIND_V2, 30, address(0), t0, t1);
        key = hub.keyOf(address(pair), t0, t1);
    }

    // ── the Router door: counts (red-first) and the word it leaves ──────────────────────

    function _swap(address tIn, address tOut, uint256 amt) internal returns (uint256 out) {
        RoutePlan memory plan = solver.findBestRoutePlan(tIn, tOut, amt);
        MockERC20(tIn).mint(user, amt);
        vm.prank(user);
        MockERC20(tIn).approve(address(router), amt);
        vm.prank(user);
        out = router.swapExactIn(plan.best, amt, 1, user, block.timestamp + 1);
    }

    /// The pair's reserves are read three times by a one-leg swap: the in-frame quote, the
    /// execution, and ONE post-swap read. tokenOut's balance of the pair three times: the
    /// quote's `heldBy`, the pair's own sync inside its swap, and that same one post-swap
    /// read. (Before: four and four, the post-swap epoch read once by each door.)
    function test_ReservesLeg_PoolIsReadOncePerPostSwapEpoch() public {
        RoutePlan memory plan = solver.findBestRoutePlan(address(tA), address(tB), 1_000e18);
        tA.mint(user, 1_000e18);
        vm.prank(user);
        tA.approve(address(router), 1_000e18);
        vm.expectCall(address(pair), abi.encodeWithSelector(MockV2Pair.getReserves.selector), 3);
        vm.expectCall(address(tB), abi.encodeWithSignature("balanceOf(address)", address(pair)), 3);
        vm.prank(user);
        router.swapExactIn(plan.best, 1_000e18, 1, user, block.timestamp + 1);
    }

    /// Both directions through the real door: the word the registry holds after the swap is
    /// the word the Router's own recipe gives when the TEST runs it on the post-swap state
    /// with the amounts the Hub published.
    function test_RouterDoor_RowIsTheOldRecipesWord_BothDirections() public {
        _doorCase(address(tA), address(tB), 1_000e18);
        skip(977);
        _doorCase(address(tB), address(tA), 3_333e18);
        skip(1);
        _doorCase(address(tA), address(tB), 7); // dust: ticks the bucket, anchors nothing
    }

    function _doorCase(address tIn, address tOut, uint256 amt) internal {
        uint256 s0 = hub.getSlot(key);
        vm.recordLogs();
        _swap(tIn, tOut, amt);
        (uint256 vin, uint256 vout, uint256 n) = _volume(vm.getRecordedLogs());
        assertEq(n, 1, "one Volume per executed leg");
        uint256 w = BPC.tickDepth18(address(pair), BPC.KIND_V2, t0, t1, address(0), bytes32(0), vin, vout, tIn == t0);
        uint256 want = BPC.tickSlot(s0, w >= BPC.TICK_ANCHORED, w & (BPC.TICK_ANCHORED - 1), uint32(block.timestamp));
        assertEq(hub.getSlot(key), want, "row == tickSlot(old row, the Router recipe's word)");
    }

    function _volume(Vm.Log[] memory logs) internal view returns (uint256 vin, uint256 vout, uint256 n) {
        bytes32 sig = keccak256("Volume(bytes32,uint256,uint256)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(hub) && logs[i].topics[0] == sig) {
                (vin, vout) = abi.decode(logs[i].data, (uint256, uint256));
                ++n;
            }
        }
    }

    // ── the Hub door: ask-shape against old-shape, from one state ───────────────────────

    /// Runs both shapes of the call from the same snapshot and returns (row, #Volume) of each.
    function _both(uint8 kind, bool zfo, uint256 ain, uint256 aout)
        internal returns (uint256 sOld, uint256 nOld, uint256 sAsk, uint256 nAsk)
    {
        uint256 word = BPC.tickDepth18(address(pair), kind, t0, t1, address(0), bytes32(0), ain, aout, zfo);
        (address tIn, address tOut) = zfo ? (t0, t1) : (t1, t0);
        uint256 snap = vm.snapshotState();
        vm.recordLogs();
        vm.prank(address(router));
        hub.recordSwap(address(pair), kind, 30, address(0), t0, t1, ain, aout, word);
        (, , nOld) = _volume(vm.getRecordedLogs());
        sOld = hub.getSlot(key);
        require(vm.revertToState(snap), "snap");
        vm.recordLogs();
        vm.prank(address(router));
        hub.recordSwap(address(pair), kind, 30, address(0), tIn, tOut, ain, aout, BPC.TICK_ANCHORED);
        (, , nAsk) = _volume(vm.getRecordedLogs());
        sAsk = hub.getSlot(key);
    }

    function _eq(uint8 kind, bool zfo, uint256 ain, uint256 aout) internal returns (uint256 sAsk, uint256 nAsk) {
        uint256 sOld; uint256 nOld;
        (sOld, nOld, sAsk, nAsk) = _both(kind, zfo, ain, aout);
        assertEq(sAsk, sOld, "ask row == old row");
        assertEq(nAsk, nOld, "ask logs == old logs");
    }

    /// A material trade: the ask anchors exactly as the Router's word did (non-vacuity: the
    /// clock moved).
    function test_Ask_MaterialTradeAnchorsLikeTheRoutersWord() public {
        uint256 s0 = hub.getSlot(key);
        skip(600);
        (uint256 s, uint256 n) = _eq(BPC.KIND_V2, true, 5_000e18, 4_900e18);
        assertEq(n, 1, "refreshed");
        assertEq(BPC.decodeLastUpdateTs(s), uint32(block.timestamp), "non-vacuity: anchored, clock stamped");
        assertTrue(s != s0, "non-vacuity: the row moved");
    }

    /// The pair declares more than it holds: neither shape refreshes the row.
    function test_Ask_LyingPairIsNotRefreshed() public {
        uint256 s0 = hub.getSlot(key);
        pair.setReserves(uint112(R + 1), uint112(R));
        skip(600);
        (uint256 s, uint256 n) = _eq(BPC.KIND_V2, true, 5_000e18, 4_900e18);
        assertEq(s, s0, "the liar's row is untouched");
        assertEq(n, 0, "and no volume is published for it");
    }

    /// Held, but the depth is zero (an empty side): the old path refreshed it unanchored at
    /// bucket 0; the ask must not read "zero mass" as "not held".
    function test_Ask_HeldButEmptySideStillRefreshesUnanchored() public {
        pair.setReserves(0, uint112(R));
        skip(600);
        (uint256 s, uint256 n) = _eq(BPC.KIND_V2, false, 5_000e18, 4_900e18);
        assertEq(n, 1, "non-vacuity: refreshed (held with zero depth)");
        assertEq(BPC.decodeBucket(s), 0, "bucket 0");
    }

    /// The decimals pair with the amounts by token, in both directions (6 against 18).
    function test_Ask_DecimalsFollowTheTokenInBothDirections() public {
        vm.mockCall(t0, abi.encodeWithSignature("decimals()"), abi.encode(uint8(6)));
        MockERC20(t0).mint(address(pair), type(uint64).max);
        skip(600);
        // 1e9 raw of the 6-decimals token is 1e21 normalised: material against 1e24.
        (uint256 sA, ) = _eq(BPC.KIND_V2, true, 1e9, 1e21);
        (uint256 sB, ) = _eq(BPC.KIND_V2, false, 1e21, 1e9);
        assertEq(BPC.decodeLastUpdateTs(sA), uint32(block.timestamp), "non-vacuity: 0->1 anchors");
        assertEq(BPC.decodeLastUpdateTs(sB), uint32(block.timestamp), "non-vacuity: 1->0 anchors");
    }

    /// The ask exists for reserves kinds only. Any other kind handing the bare anchor word is
    /// read as before: anchored, zero depth, and the Hub runs no producer for it.
    function test_Ask_OnlyReservesKindsAreAsked() public {
        uint256 s0 = hub.getSlot(key);
        skip(600);
        vm.prank(address(router));
        hub.recordSwap(address(pair), BPC.KIND_V3, 30, address(0), t0, t1, 5_000e18, 4_900e18, BPC.TICK_ANCHORED);
        uint256 want = BPC.tickSlot(s0, true, 0, uint32(block.timestamp));
        assertEq(hub.getSlot(key), want, "row == tickSlot(old row, anchored, zero depth)");
        assertTrue(want != BPC.tickSlot(s0, false, 0, uint32(block.timestamp)), "non-vacuity: the anchor bit shows in the row");
    }

    /// META-META: blind over the family. Reserves, balances (short or long of the reserves),
    /// amounts, direction, the two decimals, the clock, the row's kind against the leg's.
    function testFuzz_AskEqualsTheRoutersOwnWord(
        uint112 r0, uint112 r1, uint128 b0, uint128 b1, uint256 ain, uint256 aout,
        bool zfo, uint8 d0, uint8 d1, uint32 dt, bool solidly
    ) public {
        ain = bound(ain, 1, type(uint200).max);
        d0 = uint8(bound(d0, 0, 30));
        d1 = uint8(bound(d1, 0, 30));
        vm.mockCall(t0, abi.encodeWithSignature("decimals()"), abi.encode(d0));
        vm.mockCall(t1, abi.encodeWithSignature("decimals()"), abi.encode(d1));
        deal(t0, address(pair), b0);
        deal(t1, address(pair), b1);
        pair.setReserves(r0, r1);
        skip(bound(dt, 0, 30 days));
        _eq(solidly ? BPC.KIND_SOLIDLY : BPC.KIND_V2, zfo, ain, aout);
    }
}

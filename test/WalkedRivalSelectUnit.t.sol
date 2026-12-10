// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

/// @title The walked rival, read on `BlazePhoenixMath.select` alone
/// @notice For every concentrated pool i (A_CONC_POOL) of every hop (tIn, tOut, a) with base b:
///           stays(i) <=> p_i > p_b, the edge dropped i, attested(i), W_i(a) ended,
///                        and W_i(a) * 1e18 / a > r_b
///         (`BlazePhoenixMath._walkedAbove`, X1c L1). These tests hand `select` the probe pass
///         directly, with one real book behind the rival's row (test/mocks/MockV3TickPool.sol):
///         a wide position and an initialized tick every spacing under the price, so each
///         stretch of the walk is one spacing wide and each crossing costs one read. The walk
///         has V3_PAY_READS = 12 reads, five before the first stretch: a walk that spends its
///         input in stretch k has 8 - 2k left, so it ends inside the reads for k <= 3, on its
///         last read for k = 4, and is cut from k = 5 up.
/// @dev    ORACLE. The amounts are written from the book's own geometry (the token0 a stretch
///         takes between two tick prices, plus the fee), not asked of the library. W_i(a) is
///         asked of its one producer, `BlazePhoenixCore.v3PaysOnBudget`; the code under test is
///         the predicate over it, in the Math.
///         Green at 057ae47 (the fix). Every `Stays` test here is red at d68ab45, where no
///         concentrated pool above the edge stayed (measured 2026-12-10).
///         [L1-m] STATED IS THE WALK'S DOMAIN: an amount past `BPC.V3_PAY_MAX_IN` is not stated,
///         and `select` answers. Red at 2cbbd55 (panic 0x11 at 2^248 - 1, measured 2026-12-10):
///         test_Leaves_AtTheLargestStatedAmount_AndAnswers, test_Leaves_AnAmountPastTheWalksCeiling
///         and testFuzz_StaysIffTheRuleSaysSo.
///         Mutants (.github/scripts/mutants.py, "X1c walked rival [L1-*]"):
///         L1-a (the attestation is not read)      -> test_Leaves_AnUnattestedPool_AndStaysOnEachAttestation
///         L1-b (a cut walk counts as ended)       -> test_Leaves_WhenTheReadsCutTheWalk
///         L1-c (a book that does not answer)      -> test_Leaves_ABookThatDoesNotAnswer
///         L1-d (`>` reads `>=`)                   -> test_Leaves_WhenTheBookPaysTheBaseOrLess
///         L1-e (an unstated amount is asked)      -> test_Leaves_WhenNoAmountIsStated
///         L1-f (the low bits of a wide amount)    -> test_Leaves_AnAmountPastTheWord
///         L1-g (the amount stays in the budget)   -> test_TheAmountMovesNothingButTheWalkedRival
///         L1-h (the rule reads one family)        -> test_Stays_EveryConcentratedKind,
///                                                    testFuzz_StaysIffTheRuleSaysSo
///         L1-i (the reads outlast the stretches)  -> test_Pin_TheReadsCutBeforeTheStretches
///         L1-j (a row under the base is walked)   -> test_Leaves_ARowUnderTheBase_WhateverItsBookPays
///         L1-k (a row the band keeps is walked)   -> test_ARowTheBandKeepsIsNotWalked
///         L1-m (an amount past the walk's ceiling is walked) -> test_Leaves_AnAmountPastTheWalksCeiling
///         L1-n (the ceiling a byte wider)         -> test/V3PaysAmountCeiling.t.sol
///         [L1-o] THE BOOK ANSWERS (decision #112): a pool that answers fee, tickSpacing, slot0
///         and liquidity and does not answer `tickBitmap(int16)` or `ticks(int24)` is read by the
///         walk as a book with no ticks, and its walk ends on the single-range model. At the gate
///         that is not a measure: stays(i) also needs answers(i) (`BPC.v3BookAnswers`). The
///         promise's producer is not moved (the scenario lines below read it). Red at 461bb00
///         (measured 2026-12-10): test_Leaves_ABookWithNoBitmap_ThoughItsWalkEnds,
///         test_Leaves_ABookWithNoTicks_ThoughItsWalkEnds, test_Leaves_ABookWhoseGetterAnswersShort
///         and testFuzz_StaysIffTheBookAnswers.
///         L1-o (the gate does not ask the book)   -> test_Leaves_ABookWithNoBitmap_ThoughItsWalkEnds
///         L1-p (only the bitmap is asked)         -> test_Leaves_ABookWithNoTicks_ThoughItsWalkEnds
///         L1-q (the answer's length is not read)  -> test_Leaves_ABookWhoseGetterAnswersShort

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixMath, IHubMath} from "../src/BlazePhoenixMath.sol";
import {BlazePhoenixCore as BPC, PoolInfo, MAX_LEGS_PER_HOP} from "../src/BlazePhoenixCore.sol";
import {MockV3TickPool} from "./mocks/MockV3TickPool.sol";

/// The three reads `select` makes on the Hub: a pair's slot (its tier), the PoolManager (never
/// asked here) and `discoverFor`, which answers the one pool a test seats with `derive`.
contract WalkHub {
    mapping(bytes32 => uint256) public getSlot;
    address public derived;
    function setTier(bytes32 key, uint8 tier) external { getSlot[key] = uint256(tier) << 40; }
    function v4PoolManager() external pure returns (address) { return address(0); }
    function derive(address pool) external { derived = pool; }
    function discoverFor(address, address) external view returns (PoolInfo[] memory hits) {
        if (derived == address(0)) return hits;
        hits = new PoolInfo[](1);
        hits[0].pool = derived;
    }
}

/// A book that answers what `book` answers, except the getter a test mutes, in each way a
/// getter can fail to answer.
contract MutedBook {
    address internal immutable book;
    mapping(bytes4 => uint8) public how;
    constructor(address b) { book = b; }
    function mute(bytes4 sel, uint8 h) external { how[sel] = h; }
    fallback() external {
        uint256 h = how[msg.sig];
        (bool ok, bytes memory r) = book.staticcall(msg.data);
        require(ok, "book");
        uint256 len = r.length;
        if (h == 1) assembly { revert(0, 0) }                       // REVERTS: no such getter
        if (h == 2) revert("no such getter");                       // REASON: 100 bytes of revert data
        if (h == 3) len = 0;                                        // EMPTY: succeeds, answers nothing
        if (h == 4) len = msg.sig == 0xf30dba93 ? 63 : 31;          // SHORT: a byte under what is read
        if (h == 5) {                                               // ONLY_ZERO: answers argument 0 alone
            uint256 arg;
            assembly { arg := calldataload(4) }
            if (arg != 0) assembly { revert(0, 0) }
        }
        assembly { return(add(r, 0x20), len) }
    }
}

contract WalkedRivalSelectUnitTest is Test {
    // The two getters of the book the walk reads past its opening, written from their signatures.
    bytes4 internal constant BITMAP = bytes4(keccak256("tickBitmap(int16)"));
    bytes4 internal constant TICKS  = bytes4(keccak256("ticks(int24)"));
    uint8 internal constant ANSWERS = 0;
    uint8 internal constant REVERTS = 1;
    uint8 internal constant REASON = 2;
    uint8 internal constant EMPTY = 3;
    uint8 internal constant SHORT = 4;
    uint8 internal constant ONLY_ZERO = 5;

    address internal constant T_IN  = address(0xA11);   // token0 of the book: the walk goes down
    address internal constant T_OUT = address(0xB0B);
    uint256 internal constant FEE   = 3000;      // pips, every row and the book
    uint256 internal constant RATE  = 1e18;      // the base's rate: the book pays about twice it
    uint256 internal constant HEAVY = 1e24;      // the base's vote
    uint256 internal constant LIGHT = 1e18;      // every other vote
    uint256 internal constant RIVAL = 2;         // the rival's row
    int24   internal constant P0    = 6930;      // 1.0001^6930: about 1.9997 out per in
    int24   internal constant TS    = 10;
    uint128 internal constant LIQ   = 1e24;
    uint256 internal constant Q96   = 1 << 96;

    // what attests the rival's row
    uint8 internal constant NOBODY = 0;
    uint8 internal constant SWEEP = 1;     // `active`
    uint8 internal constant CURATED = 2;   // tier 0
    uint8 internal constant FACTORY = 3;   // `discoverFor` answers it

    WalkHub internal hub;
    MockV3TickPool internal pool;
    uint256 internal rivalBps = 20_000;    // the rival's rate, in bps of the base's

    function setUp() public {
        hub = new WalkHub();
        pool = new MockV3TickPool(T_IN, T_OUT, uint24(FEE), TS);
        pool.initialize(P0);
        pool.addPosition(P0 - 20000, P0 + 20000, LIQ);
        // One wei of liquidity from each tick under the price up: an initialized tick a spacing.
        for (int24 k = 1; k <= 12; k++) pool.addPosition(P0 - k * TS, P0 + 20000, 1);
    }

    /// The token0 the book takes, fee included, to walk from the price to the middle of stretch
    /// k (k >= 1): the whole of the k - 1 stretches before it and half of the k-th.
    function _amountEndingInStretch(uint256 k) internal view returns (uint256 a) {
        for (uint256 j = 1; j <= k; j++) {
            uint256 hi = pool.sqrtAt(P0 - int24(int256(j - 1)) * TS);
            uint256 lo = pool.sqrtAt(P0 - int24(int256(j)) * TS);
            uint256 full = BPC.mulDiv(BPC.mulDiv(uint256(LIQ), Q96, lo), hi - lo, hi);
            a += j == k ? full / 2 : full;
        }
        a = a * 1e6 / (1e6 - FEE);
    }

    function _walk(uint256 a, uint256 reads) internal view returns (uint256 w, uint256 left) {
        return BPC.v3PaysOnBudget(address(pool), a, true, type(uint256).max, reads);
    }

    function _row(address p, uint8 kind, bool active) private pure returns (PoolInfo memory) {
        return PoolInfo({active: active, stable: false, kind: kind, fee: uint24(FEE), tickSpacing: TS,
            token0: T_IN, token1: T_OUT, pool: p, hooks: address(0)});
    }

    /// Three rows: the base (the heavy vote) and a light row, both at `rb`, and the rival at
    /// `rivalBps` of `rb` (twice it unless a test says so: the edge drops it,
    /// test/MeasuredRivalSelectUnit.t.sol) on `at`, the pool
    /// behind it. `word` is `select`'s budget word as the caller wrote it.
    function _select(address at, uint8 kind, uint8 who, uint256 rb, uint256 word)
        private returns (uint256 nBand, uint256 n, uint256[] memory map)
    {
        PoolInfo[] memory c = new PoolInfo[](3);
        c[0] = _row(address(0x1000), BPC.KIND_V2, true);
        c[1] = _row(address(0x1001), BPC.KIND_V2, true);
        c[RIVAL] = _row(at, kind, who == SWEEP);
        hub.setTier(BPC.pairKey(at, T_IN, T_OUT), who == CURATED ? 0 : 1);
        hub.derive(who == FACTORY ? at : address(0));

        uint256[] memory rates  = new uint256[](3);
        uint256[] memory depths = new uint256[](3);
        uint256[] memory bals   = new uint256[](3);
        uint256[] memory fe     = new uint256[](3);
        (rates[0], rates[1], rates[RIVAL]) = (rb, rb, rb * rivalBps / 10_000);
        (depths[0], depths[1], depths[RIVAL]) = (HEAVY, LIGHT, LIGHT);
        for (uint256 i; i < 3; i++) { bals[i] = depths[i]; fe[i] = FEE; }
        (nBand, n,, map,) = BlazePhoenixMath.select(rates, depths, bals, fe, c, T_IN, IHubMath(address(hub)), word);
    }

    function _stays(address at, uint8 kind, uint8 who, uint256 rb, uint256 a) private returns (bool stays) {
        (uint256 nBand,, uint256[] memory map) =
            _select(at, kind, who, rb, BlazePhoenixMath.budgetAt(MAX_LEGS_PER_HOP, a));
        assertGe(nBand, 2, "the base and its neighbour are kept");
        for (uint256 j; j < nBand; j++) if (map[j] == RIVAL) stays = true;
        assertEq(nBand, stays ? 3 : 2, "the band is the base, its neighbour and the rival or not");
    }

    function _stays(uint8 who, uint256 rb, uint256 a) private returns (bool) {
        return _stays(address(pool), BPC.KIND_V3, who, rb, a);
    }

    // ---------------------------------------------------------------- the walk ends: it stays

    function test_Stays_WhenTheWalkEndsInsideTheReads() public {
        for (uint256 k = 1; k <= 3; k++) {
            uint256 a = _amountEndingInStretch(k);
            (uint256 w, uint256 left) = _walk(a, BPC.V3_PAY_READS);
            assertEq(left, 8 - 2 * k, "scenario: the walk ends in stretch k");
            assertGt(BPC.mulDiv(w, 1e18, a), RATE, "scenario: the book pays above the base");
            assertTrue(_stays(SWEEP, RATE, a), "an ended walk above the base keeps the pool");
        }
    }

    function test_Stays_EveryConcentratedKind() public {
        uint256 a = _amountEndingInStretch(1);
        uint256 seen;
        for (uint256 kind; kind < 256; kind++) {
            if (!BPC.kindHas(uint8(kind), BPC.A_CONC_POOL)) continue;
            ++seen;
            assertTrue(_stays(address(pool), uint8(kind), SWEEP, RATE, a), "the rule reads the bit, not the family");
        }
        assertGe(seen, 2, "V3 and Algebra carry the bit at least");
    }

    // ------------------------------------------------------- the walk does not end: the edge

    function test_Leaves_WhenTheWalkEndsOnItsLastRead() public {
        uint256 a = _amountEndingInStretch(4);
        (uint256 w, uint256 left) = _walk(a, BPC.V3_PAY_READS);
        (uint256 w1, uint256 left1) = _walk(a, BPC.V3_PAY_READS + 1);
        assertEq(left, 0, "scenario: no read is left");
        assertEq(left1, 1, "scenario: one more read is not spent, the input ended");
        assertEq(w, w1, "scenario: the figure is the whole walk's");
        assertGt(BPC.mulDiv(w, 1e18, a), RATE, "scenario: the book pays above the base");
        assertFalse(_stays(SWEEP, RATE, a), "ending on the last read is not told from a cut: the edge");
    }

    function test_Leaves_WhenTheReadsCutTheWalk() public {
        for (uint256 k = 5; k <= 9; k += 4) {
            uint256 a = _amountEndingInStretch(k);
            (uint256 w, uint256 left) = _walk(a, BPC.V3_PAY_READS);
            (, uint256 left1) = _walk(a, BPC.V3_PAY_READS + 1);
            assertEq(left, 0, "scenario: no read is left");
            assertEq(left1, 0, "scenario: one more read is spent too, the walk is cut");
            assertGt(BPC.mulDiv(w, 1e18, a), RATE, "scenario: the cut figure is above the base");
            assertFalse(_stays(SWEEP, RATE, a), "a walk the reads cut is not a measure");
        }
    }

    function test_Leaves_ABookThatDoesNotAnswer() public {
        uint256 a = _amountEndingInStretch(1);
        address mute = address(0xDEAD0001);   // no code: fee() answers nothing
        (uint256 w, uint256 left) = BPC.v3PaysOnBudget(mute, a, true, type(uint256).max, BPC.V3_PAY_READS);
        assertEq(w, type(uint256).max, "scenario: no book, no figure");
        assertGt(left, 0, "scenario: the reads did not cut it");
        assertFalse(_stays(mute, BPC.KIND_V3, SWEEP, RATE, a), "absent is not measured");
        // The same answer from a pool that has both tick getters and no price: `w != max` is
        // its only guard (c29: a codeless pool is also turned away by answers(i), so alone it
        // no longer witnesses this clause; mutant L1-c survived on it, measured 2026-12-10).
        address noPrice = _muted(bytes4(keccak256("slot0()")), EMPTY);
        assertTrue(BPC.v3BookAnswers(noPrice), "scenario: the tick getters answer");
        (w, left) = _walkOf(noPrice, a);
        assertEq(w, type(uint256).max, "scenario: no price, no figure");
        assertGt(left, 0, "scenario: the reads did not cut it");
        assertFalse(_stays(noPrice, BPC.KIND_V3, SWEEP, RATE, a), "a book with no price is not measured");
    }

    // --------------------------------------------------- the book does not answer: the edge [L1-o]

    function _muted(bytes4 sel, uint8 how) private returns (address) {
        MutedBook m = new MutedBook(address(pool));
        m.mute(sel, how);
        return address(m);
    }

    function _walkOf(address book, uint256 a) private view returns (uint256 w, uint256 left) {
        return BPC.v3PaysOnBudget(book, a, true, type(uint256).max, BPC.V3_PAY_READS);
    }

    function test_Stays_ABookBehindAForwarder() public {
        uint256 a = _amountEndingInStretch(2);
        (uint256 wBook, uint256 leftBook) = _walk(a, BPC.V3_PAY_READS);
        address m = _muted(BITMAP, ANSWERS);
        (uint256 w, uint256 left) = _walkOf(m, a);
        assertEq(w, wBook, "control: the forwarder is the book");
        assertEq(left, leftBook, "control: on the same reads");
        assertTrue(_stays(m, BPC.KIND_V3, SWEEP, RATE, a), "a book that answers stays as before");
    }

    function test_Leaves_ABookWithNoBitmap_ThoughItsWalkEnds() public {
        uint256 a = _amountEndingInStretch(1);
        (uint256 wBook,) = _walk(a, BPC.V3_PAY_READS);
        for (uint8 how = REVERTS; how <= REASON; how++) {
            address m = _muted(BITMAP, how);
            (uint256 w, uint256 left) = _walkOf(m, a);
            assertEq(left, 6, "scenario: the producer's walk ends, in its first stretch, on the model");
            assertEq(w, wBook, "scenario: the promise's figure is the producer's, not moved");
            assertGt(BPC.mulDiv(w, 1e18, a), RATE, "scenario: that figure is above the base");
            assertFalse(_stays(m, BPC.KIND_V3, SWEEP, RATE, a), "a bitmap that is not answered is not a book with no ticks");
        }
    }

    function test_Leaves_ABookWithNoTicks_ThoughItsWalkEnds() public {
        for (uint256 k = 1; k <= 2; k++) {
            uint256 a = _amountEndingInStretch(k);
            (uint256 wBook, uint256 leftBook) = _walk(a, BPC.V3_PAY_READS);
            for (uint8 how = REVERTS; how <= REASON; how++) {
                address m = _muted(TICKS, how);
                (uint256 w, uint256 left) = _walkOf(m, a);
                assertEq(left, leftBook, "scenario: the walk ends on the same reads, a crossing read as zero");
                assertEq(left, 8 - 2 * k, "scenario: in stretch k");
                assertGe(w, wBook, "scenario: a crossing that removes nothing pays no less");
                assertGt(BPC.mulDiv(w, 1e18, a), RATE, "scenario: that figure is above the base");
                assertFalse(_stays(m, BPC.KIND_V3, SWEEP, RATE, a), "ticks that are not answered are not empty ticks");
            }
        }
    }

    function test_Leaves_ABookWhoseGetterAnswersShort() public {
        uint256 a = _amountEndingInStretch(1);
        for (uint256 g; g < 2; g++) {
            for (uint8 how = EMPTY; how <= SHORT; how++) {
                address m = _muted(g == 0 ? BITMAP : TICKS, how);
                (uint256 w, uint256 left) = _walkOf(m, a);
                assertTrue(left != 0 && w != type(uint256).max, "scenario: the producer's walk ends");
                assertGt(BPC.mulDiv(w, 1e18, a), RATE, "scenario: above the base");
                assertFalse(_stays(m, BPC.KIND_V3, SWEEP, RATE, a), "a call that succeeds under the word read is not an answer");
            }
        }
    }

    /// THE RULE'S LIMIT, pinned: the gate asks word 0 and tick 0, the walk reads the words its
    /// price is in. A book that answers argument 0 alone still ends. Closing it needs the walk
    /// itself to say which reads were answered (the shared walk in the Core, not this gate).
    function test_Limit_ABookThatAnswersOnlyArgumentZero_StillEnds() public {
        uint256 a = _amountEndingInStretch(1);
        address m = _muted(BITMAP, ONLY_ZERO);
        (uint256 w, uint256 left) = _walkOf(m, a);
        assertEq(left, 6, "scenario: the walk's own word is not answered, it ends on the model");
        assertGt(BPC.mulDiv(w, 1e18, a), RATE, "scenario: above the base");
        assertTrue(_stays(m, BPC.KIND_V3, SWEEP, RATE, a), "limit: the gate's question is the getter, not each word");
    }

    // ------------------------------------------------------------------- rows the walk is not for

    function test_Leaves_ARowUnderTheBase_WhateverItsBookPays() public {
        uint256 a = _amountEndingInStretch(1);
        rivalBps = 5_000;
        assertFalse(_stays(SWEEP, RATE, a), "the lower edge is the base's: a row under it is not walked");
    }

    function test_ARowTheBandKeepsIsNotWalked() public {
        uint256 a = _amountEndingInStretch(1);
        rivalBps = 10_010;
        assertTrue(_stays(NOBODY, RATE, a), "scenario: above the base and inside the band, the edge keeps it unasked");
        vm.expectCall(address(pool), bytes(""), 0);
        assertTrue(_stays(SWEEP, RATE, a), "attested, it stays on the band's word: its book is not asked");
    }

    // ------------------------------------------------------------ the walk pays the base or less

    function test_Leaves_WhenTheBookPaysTheBaseOrLess() public {
        uint256 a = _amountEndingInStretch(2);
        (uint256 w, uint256 left) = _walk(a, BPC.V3_PAY_READS);
        assertGt(left, 0, "scenario: the walk ends");
        uint256 paid = BPC.mulDiv(w, 1e18, a);
        (, uint256 specOut,,,) = pool.specSwap(a, true, 4295128740);
        assertEq(w, specOut, "seam: the walked figure is what the book's own swap pays");
        assertFalse(_stays(SWEEP, 2 * RATE, a), "a book that pays under the base leaves");
        assertFalse(_stays(SWEEP, paid + 1, a), "one wei of rate under the base leaves");
        assertFalse(_stays(SWEEP, paid, a), "the base's own rate leaves: strictly above");
        assertTrue(_stays(SWEEP, paid - 1, a), "one wei of rate above the base stays");
    }

    // ---------------------------------------------------------------------------- attestation

    function test_Leaves_AnUnattestedPool_AndStaysOnEachAttestation() public {
        uint256 a = _amountEndingInStretch(1);
        assertFalse(_stays(NOBODY, RATE, a), "no sweep, no curated tier, no factory: not walked");
        assertTrue(_stays(SWEEP, RATE, a), "the sweep's bit");
        assertTrue(_stays(CURATED, RATE, a), "the curated tier");
        assertTrue(_stays(FACTORY, RATE, a), "the factory derives it");
    }

    function test_AnUnattestedPoolIsNeverAsked() public {
        uint256 a = _amountEndingInStretch(1);
        vm.expectCall(address(pool), bytes(""), 0);
        assertFalse(_stays(NOBODY, RATE, a), "not walked");
    }

    // ------------------------------------------------------------------------------ the amount

    function test_Leaves_WhenNoAmountIsStated() public {
        // Nothing is walked and nobody is asked who vouches for the pool.
        vm.expectCall(address(hub), abi.encodeWithSelector(WalkHub.discoverFor.selector), 0);
        assertFalse(_stays(FACTORY, RATE, 0), "a = 0 is not stated");
        (uint256 nBand,,) = _select(address(pool), BPC.KIND_V3, FACTORY, RATE, MAX_LEGS_PER_HOP);
        assertEq(nBand, 2, "a caller that writes the budget alone states no amount");
    }

    function test_TheSameRowStaysOnceTheAmountIsStated() public {
        assertTrue(_stays(FACTORY, RATE, _amountEndingInStretch(1)), "control of the a = 0 test");
    }

    function test_Leaves_AtOneWei() public {
        (uint256 w, uint256 left) = _walk(1, BPC.V3_PAY_READS);
        assertEq(w, 0, "scenario: the fee takes the wei");
        assertGt(left, 0, "scenario: the walk ends");
        assertFalse(_stays(SWEEP, RATE, 1), "a walk that pays nothing is not above the base");
    }

    function test_Leaves_AtTheLargestStatedAmount_AndAnswers() public {
        uint256 a = (uint256(1) << 248) - 1;
        uint256 word = BlazePhoenixMath.budgetAt(MAX_LEGS_PER_HOP, a);
        assertEq(word >> 8, a, "the largest amount the word states, whole");
        assertEq(uint8(word), MAX_LEGS_PER_HOP, "and the budget under it");
        assertFalse(_stays(SWEEP, RATE, a), "no book ends that walk: the edge, and no revert");
    }

    /// [L1-m] The walk answers for amounts up to `BPC.V3_PAY_MAX_IN`; past it nothing is asked of
    /// the book, whatever the word still holds.
    function test_Leaves_AnAmountPastTheWalksCeiling() public {
        uint256 top = BPC.V3_PAY_MAX_IN;
        // Amounts this deep book would still answer for (its own edge is near 2^236): the guard is
        // read on what is asked, not on a revert. The top of the word is the test above.
        uint256[3] memory past = [top + 1, top + _amountEndingInStretch(1), uint256(1) << 200];
        vm.expectCall(address(pool), abi.encodeWithSelector(MockV3TickPool.slot0.selector), 0);
        for (uint256 i; i < 3; i++) {
            assertEq(BlazePhoenixMath.budgetAt(MAX_LEGS_PER_HOP, past[i]) >> 8, past[i], "scenario: the word holds it");
            assertFalse(_stays(SWEEP, RATE, past[i]), "past the ceiling: not stated, the edge, and no revert");
        }
    }

    function test_AtTheWalksCeilingTheBookIsStillAsked() public {
        vm.expectCall(address(pool), abi.encodeWithSelector(MockV3TickPool.slot0.selector));
        assertFalse(_stays(SWEEP, RATE, BPC.V3_PAY_MAX_IN), "control: walked, and the reads cut it");
    }

    function test_Leaves_AnAmountPastTheWord() public {
        uint256 good = _amountEndingInStretch(1);
        assertTrue(_stays(SWEEP, RATE, good), "control: the low bits alone would keep the pool");
        uint256[3] memory wide = [uint256(1) << 248, (uint256(1) << 248) + good, type(uint256).max];
        for (uint256 i; i < 3; i++) {
            assertEq(BlazePhoenixMath.budgetAt(MAX_LEGS_PER_HOP, wide[i]), MAX_LEGS_PER_HOP, "not stated");
            assertFalse(_stays(SWEEP, RATE, wide[i]), "never the low bits of an amount that does not fit");
        }
    }

    /// The word's one producer, on the whole domain: the amount and the budget come back apart,
    /// or the amount is not stated.
    function testFuzz_BudgetAt_RoundTrip(uint8 budget, uint256 a) public pure {
        uint256 word = BlazePhoenixMath.budgetAt(budget, a);
        assertEq(uint8(word), budget, "the budget is the low byte");
        assertEq(word >> 8, a >> 248 == 0 ? a : 0, "the amount whole, or not stated");
    }

    /// The amount is read by the walked rival and by nothing else: with a row nobody attests,
    /// `select` answers the same with and without it, under a budget that cuts the band.
    function test_TheAmountMovesNothingButTheWalkedRival() public {
        uint256 a = _amountEndingInStretch(1);
        (uint256 nBand0, uint256 n0, uint256[] memory map0) = _select(address(pool), BPC.KIND_V3, NOBODY, RATE, 1);
        (uint256 nBand1, uint256 n1, uint256[] memory map1) =
            _select(address(pool), BPC.KIND_V3, NOBODY, RATE, BlazePhoenixMath.budgetAt(1, a));
        assertEq(nBand0, 2, "scenario: two rows in the band");
        assertEq(n0, 1, "scenario: a budget of one leg cuts it to one");
        assertEq(nBand1, nBand0, "the same band");
        assertEq(n1, n0, "the same cut: the budget is the low byte");
        assertEq(keccak256(abi.encode(map1)), keccak256(abi.encode(map0)), "the same order");
    }

    // --------------------------------------------------------------------- the family, blind

    /// The identity on the whole family, the oracle written from the rule over the walk's one
    /// producer: stays <=> attested, stated, ended, and paid strictly above the base.
    function testFuzz_StaysIffTheRuleSaysSo(uint256 a, uint256 rb, uint8 who, bool algebra, uint8 shape) public {
        who = who % 4;
        // the amount: three in four inside the book's first ten stretches, the rest anywhere
        a = shape % 4 != 0 ? bound(a, 0, _amountEndingInStretch(10)) : a;
        // the base's rate: around what the book pays, both sides
        rb = bound(rb, 1e17, 4e18);
        uint256 stated = a <= BPC.V3_PAY_MAX_IN ? a : 0;
        bool want;
        if (who != NOBODY && stated != 0) {
            (uint256 w, uint256 left) = _walk(stated, BPC.V3_PAY_READS);
            want = left != 0 && w != type(uint256).max && BPC.mulDiv(w, 1e18, stated) > rb;
        }
        assertEq(_stays(address(pool), algebra ? BPC.KIND_ALGEBRA : BPC.KIND_V3, who, rb, a), want, "the rule");
    }

    /// The same identity with the book's answer in it, blind over the family: every way a
    /// getter fails, either getter, every attestation, both concentrated kinds, any amount.
    /// Counts as a failure (written before the run, c29): a book with a muted getter that
    /// stays, or a book that answers both and leaves where the rule over its walk keeps it.
    function testFuzz_StaysIffTheBookAnswers(uint256 a, uint256 rb, uint8 who, bool algebra, bool ticks, uint8 how)
        public
    {
        who = who % 4;
        how = how % 5;
        a = bound(a, 0, _amountEndingInStretch(10));
        rb = bound(rb, 1e17, 4e18);
        address m = _muted(ticks ? TICKS : BITMAP, how);
        bool want;
        if (how == ANSWERS && who != NOBODY && a != 0) {
            (uint256 w, uint256 left) = _walkOf(m, a);
            want = left != 0 && w != type(uint256).max && BPC.mulDiv(w, 1e18, a) > rb;
        }
        assertEq(_stays(m, algebra ? BPC.KIND_ALGEBRA : BPC.KIND_V3, who, rb, a), want, "the rule, on a book that answers");
    }

    // -------------------------------------------------------------------------------- the pin

    /// ENDED is read as `left != 0`. That holds only while the reads cut the walk before the
    /// stretches do: five reads open it, so at most V3_PAY_READS - 5 stretches are read.
    function test_Pin_TheReadsCutBeforeTheStretches() public pure {
        assertLt(BPC.V3_PAY_READS - 5, BPC.V4_WALK_MAX_STEPS, "a walk the stretches cut would keep reads and read as ended");
    }
}

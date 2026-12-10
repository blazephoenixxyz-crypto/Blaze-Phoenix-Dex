// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

/// @title The amount the walk answers for (`BlazePhoenixCore.V3_PAY_MAX_IN`)
/// @notice For every V3-shaped book (any fee, spacing, price, tick, liquidity, bitmap and
///         liquidityNet), both directions, every budget of reads and every a in [1, V3_PAY_MAX_IN]:
///           v3PaysOnBudget(book, a, ...) answers: no step of its arithmetic reverts on the amount.
///         Past the ceiling the walk may revert, and it does on a book of one wei of liquidity:
///         `outV3` (token1 in) moves the price by amtAfterFee * 2^96 / L and adds it to the
///         price, in one word. The ceiling is 2^(256 - 96) - 1.
/// @dev    ORACLE. The edge of the worst book is written from that book's geometry (a fee of one
///         pip, seven stretches of two wei each), not asked of the library; the first amount
///         that reverts is then MEASURED by bisection and must be that edge. The fuzz is blind:
///         the book is whatever the seed says, and any revert of the walk is a failure.
///         The walk is not changed by the fix of [L1-m] (the guard is the reader's,
///         `BlazePhoenixMath._walkedAbove`): these tests measure the producer's own domain.
///         Mutant (.github/scripts/mutants.py, "X1c walked rival [L1-n]"): the ceiling a byte
///         wider -> test_TheCeilingIsTheWorstBooksEdge, and the fuzz below.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC} from "../src/BlazePhoenixCore.sol";
import {MockV3TickPool} from "./mocks/MockV3TickPool.sol";

/// A book that answers whatever it was told: the six reads of the walk, nothing else.
contract FreeBook {
    uint24 public fee;
    int24 public tickSpacing;
    uint128 public liquidity;
    uint160 internal sp;
    int24 internal tk;
    uint256 internal seed;
    uint256 internal density;   // 0 no tick initialized, 1 one in eight, 2 one in two, 3 every tick

    function set(uint24 f, int24 ts, uint160 p, int24 t, uint128 l, uint256 s, uint256 d) external {
        (fee, tickSpacing, sp, tk, liquidity, seed, density) = (f, ts, p, t, l, s, d);
    }

    function slot0() external view returns (uint160, int24) { return (sp, tk); }

    function tickBitmap(int16 w) external view returns (uint256 word) {
        if (density == 0) return 0;
        if (density == 3) return type(uint256).max;
        word = uint256(keccak256(abi.encode(seed, w, 0)));
        if (density == 1) word &= uint256(keccak256(abi.encode(seed, w, 1))) & uint256(keccak256(abi.encode(seed, w, 2)));
    }

    /// Any int128 on an even seed, a few wei either way on an odd one (the liquidity stays thin).
    function ticks(int24 t) external view returns (uint128, int128 net) {
        net = int128(uint128(uint256(keccak256(abi.encode(seed, t, 3)))));
        if (seed & 1 == 1) net %= 4;
    }
}

contract V3PaysAmountCeilingTest is Test {
    uint256 internal constant CEIL = BPC.V3_PAY_MAX_IN;
    bytes internal constant PANIC_11 = abi.encodeWithSignature("Panic(uint256)", uint256(0x11));

    FreeBook internal book;
    address internal asked;

    function setUp() public {
        book = new FreeBook();
        asked = address(book);
    }

    function ask(address pool, uint256 a, bool zfo, uint256 reads) external view returns (uint256 w, uint256 left) {
        return BPC.v3PaysOnBudget(pool, a, zfo, type(uint256).max, reads);
    }

    function _answers(uint256 a, bool zfo, uint256 reads) internal view returns (bool ok, bytes memory why) {
        try this.ask(asked, a, zfo, reads) { ok = true; } catch (bytes memory r) { why = r; }
    }

    /// The first amount in (lo, hi] the walk reverts on, by bisection: it answers at `lo` and
    /// reverts at `hi`.
    function _firstRevert(bool zfo, uint256 lo, uint256 hi) internal view returns (uint256) {
        (bool okLo,) = _answers(lo, zfo, BPC.V3_PAY_READS);
        (bool okHi,) = _answers(hi, zfo, BPC.V3_PAY_READS);
        require(okLo && !okHi, "bisection: answers at lo, reverts at hi");
        while (hi - lo > 1) {
            uint256 mid = lo + (hi - lo) / 2;
            (bool ok,) = _answers(mid, zfo, BPC.V3_PAY_READS);
            if (ok) lo = mid; else hi = mid;
        }
        return hi;
    }

    /// The worst book: one wei of liquidity, a fee of one pip, no tick initialized, token1 in
    /// from price 1. Seven reads are seven stretches of a bitmap word each; a stretch takes one
    /// wei and one wei of fee, so 14 wei are spent and the rest is priced by `outV3` on L = 1.
    function _worstBook() internal {
        book.set(1, 1, uint160(1 << 96), 0, 1, 0, 0);
    }

    // -------------------------------------------------------------------------------- the edge

    function test_TheCeilingIsTheWorstBooksEdge() public {
        _worstBook();
        // amtAfterFee * 2^96 + P reaches 2^256 at amtAfterFee = 2^160 - 1 = CEIL (P is 2^96 and a
        // little): the first amount whose 999999 millionths reach CEIL, plus the 14 wei spent.
        uint256 edge = (CEIL * 1e6 + 999_998) / 999_999 + 14;

        (uint256 w, uint256 left) = this.ask(asked, CEIL, false, BPC.V3_PAY_READS);
        assertEq(left, 0, "scenario: the reads cut the walk, the rest is priced on the last range");
        assertEq(w, 0, "the walk answers at the ceiling: one wei of liquidity pays under a wei");

        (bool ok,) = _answers(edge - 1, false, BPC.V3_PAY_READS);
        assertTrue(ok, "a wei under the edge the walk still answers");
        bytes memory why;
        (ok, why) = _answers(edge, false, BPC.V3_PAY_READS);
        assertFalse(ok, "at the edge it reverts");
        assertEq(keccak256(why), keccak256(PANIC_11), "the price past the word: panic 0x11");

        assertEq(_firstRevert(false, CEIL, type(uint256).max), edge, "measured: the first amount that reverts");
        assertLe(edge - CEIL, CEIL / 999_999 + 15, "the ceiling sits under the edge by the fee of one pip, no more");
    }

    /// The book of test/WalkedRivalSelectUnit.t.sol (token0 in, fee 3000, L = 1e24): only the
    /// fee product of `outV3` can overflow, at 2^256 / 997000 and what the stretches took.
    function test_ADeepBooksEdgeIsTheFeeProduct_FarPastTheCeiling() public {
        MockV3TickPool pool = new MockV3TickPool(address(0xA11), address(0xB0B), 3000, 10);
        pool.initialize(6930);
        pool.addPosition(6930 - 20000, 6930 + 20000, 1e24);
        for (int24 k = 1; k <= 12; k++) pool.addPosition(6930 - k * 10, 6930 + 20000, 1);
        asked = address(pool);
        uint256 product = type(uint256).max / 997_000;
        uint256 edge = _firstRevert(true, CEIL, type(uint256).max);
        emit log_named_uint("measured edge of the deep book", edge);
        emit log_named_uint("edge - floor((2^256 - 1) / 997000)", edge - product);
        assertGt(edge, product, "the fee product fits up to 2^256 / 997000");
        assertLt(edge - product, 1 << 72, "plus what the stretches read took");
        (, bytes memory why) = _answers(edge, true, BPC.V3_PAY_READS);
        assertEq(keccak256(why), keccak256(PANIC_11), "the fee product past the word: panic 0x11");
    }

    // ------------------------------------------------------------------- the family, blind

    /// Every book the seed can say, every amount up to the ceiling: the walk answers.
    function testFuzz_TheWalkAnswersUpToItsCeiling(uint256 a, uint256 s) public {
        bool zfo = _pick(s, 0) & 1 == 0;
        uint256 m = _pick(s, 1) % 4;
        uint24 fee = uint24(m == 0 ? 1 : m == 3 ? 999_999 : bound(_pick(s, 2), 1, m == 1 ? 10_000 : 999_999));
        m = _pick(s, 3) % 3;
        int24 ts = int24(int256(m == 0 ? 1 : bound(_pick(s, 4), 1, m == 1 ? 200 : 16_384)));
        int24 tick = int24(bound(int256(_pick(s, 5)), _pick(s, 6) & 1 == 0 ? -100_000 : BPC.V4_MIN_TICK,
            _pick(s, 6) & 1 == 0 ? int256(100_000) : BPC.V4_MAX_TICK));
        // the price: the tick's own (the walk goes on), or any word the book cares to answer
        uint160 sp = _pick(s, 7) % 4 != 0 ? BPC.sqrtPriceAtTick(tick) : uint160(_pick(s, 8));
        m = _pick(s, 9) % 3;
        uint128 liq = uint128(m == 0 ? 1 : m == 1 ? bound(_pick(s, 10), 0, 16) : _pick(s, 10));
        book.set(fee, ts, sp, tick, liq, _pick(s, 11), _pick(s, 12) % 4);

        m = _pick(s, 13) % 3;
        a = m == 0 ? CEIL : bound(a, m == 1 ? CEIL - (CEIL >> 10) : 1, CEIL);
        uint256 reads = _pick(s, 14) % 4 == 0 ? _pick(s, 15) % 41 : BPC.V3_PAY_READS;

        (bool ok, bytes memory why) = _answers(a, zfo, reads);
        if (!ok) emit log_named_bytes("the walk reverted with", why);
        assertTrue(ok, "the walk answers for every amount up to its ceiling");
    }

    function _pick(uint256 s, uint256 k) private pure returns (uint256) {
        return uint256(keccak256(abi.encode(s, k)));
    }
}

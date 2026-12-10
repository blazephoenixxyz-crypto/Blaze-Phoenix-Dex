// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// =============================================================================
//  U1: ONE READ PER EPOCH (the value read travels with the call).
//
//  IDENTITY. For every target t and calldata d, two STATICCALL(t, d) issued by our code with
//  no CALL / CREATE between them return the same bytes. The second one is waste: the first
//  answer is carried. No family, chain, token or address enters the rule.
//
//  ORACLE. `_dups` is the forge twin of reports c3/dup.py: over the recorded account accesses,
//  a STATICCALL by our frame is a duplicate iff the same (target, calldata) was already issued
//  since the last state-changing frame. It names no selector and no pool family.
//
//  Red at origin/main 0d32d2f: `legQuoteImpact` on a concentrated pool reads fee() twice
//  (quoteV3Fee, then v3PaysOnBudget) and the walk reads slot0 twice (price, then tick).
//  Measured on Base, Slipstream WETH/USDC: the second fee() costs 28 247 gas.
//
//  BYTE FOR BYTE. `CoreRefU1.sol` is src/BlazePhoenixCore.sol at bbcb02c with the library
//  renamed, nothing else. The differential fuzz asks both libraries the same question over
//  every pool family and every kind byte, and the raw returndata must be equal.
//
//  LIMIT, pinned below: slot0() and liquidity() are still asked once with 4 bytes of calldata
//  (v3StateAndDynFee, getLiquidity) and once with 36 (the walk's reader). Different calldata is
//  outside the identity: a getter is free to answer padded calldata differently.
//
//  LIMIT 2, found by the blind fuzz and named in the oracle: the walk asks tickBitmap(word)
//  again when the next stretch starts in the same word. That read is `_v4NextTick`'s, shared
//  with the V4 walk, and is left as it is here; the fuzz subtracts it by name and nothing else.
//
//  THE QUANTITY (SHARED_QUANTITIES.md, row `feeRead`): the pool's answer to fee() that
//  `legQuoteImpact` asked, carried into the walk as `feeRead`; V3_FEE_UNREAD where the caller
//  holds none and the walk asks. One producer per epoch, two readers (the single-range quote,
//  the walk): `test_U1_ConcentratedLeg_ReadsEachGetterOncePerEpoch` and the differential fuzz.
//
//  SEAMS of the two-word read, each with its guard and its test (green at 0d32d2f as well:
//  these watch what the fix must keep, the mutants are theirs):
//   - length: the tick is taken only from an answer that holds it (64 bytes). A pool that
//     answers slot0 short reads as tick 0, never as what the memory held from the read before
//     (`test_U1_ShortSlot0_SameAnswerAsReference`, against the frozen copy).
//   - gas: every read the walk is fed is forwarded its whole GAS_CAP or the frame reverts
//     empty, whatever the reads before it spent (`test_U1_StarvedSlot0_FullAnswerOrNothing`,
//     the edge built on purpose; `testFuzz_U1_UnderEveryGas_FullAnswerOrNothing`, blind).
//   - length of the price: the price is taken only from an answer that holds it (32 bytes);
//     every length from 0 to 225 is asked (`test_U1_Slot0Seam_PriceIsReadOnlyFromAnAnswerThatHoldsIt`).
//   - the cap: slot0() is handed GAS_CAP and no more, so a slot0 that must spend the cap before
//     it answers has no answer (`test_U1_Slot0Seam_PastTheCapThereIsNoAnswer`).
//   - the sentinel: every uint24 a pool can answer is a carried read, 0xFFFFFF included; only
//     V3_FEE_UNREAD is asked again (`test_U1_TopFee_IsACarriedRead_NotTheSentinel`).
//   Blind over both seams of the one slot0 read: `testFuzz_U1_Slot0Seam_AnyBurnAnyLength_SameAnswerAsReference`.
// =============================================================================

import {Test} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {BlazePhoenixCore as BPC, Leg} from "../../src/BlazePhoenixCore.sol";
import {BlazePhoenixCoreRefU1 as REF, Leg as RefLeg} from "../ref/CoreRefU1.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockV3TickPool} from "../mocks/MockV3TickPool.sol";
import {MockV2Pair} from "../mocks/MockV2Pair.sol";
import {MockSolidlyPair} from "../mocks/MockSolidlyPair.sol";
import {MockAlgebraPool} from "../mocks/MockAlgebraPool.sol";

/// @dev A V3 book behind a face the test chooses; every getter is passed through to `inner`.
///      SHORT: tickSpacing() answers two words, the second all ones, and slot0 asked with 36
///      bytes of calldata answers ONE word (asked bare, it answers in full). BURN: slot0() and
///      tickSpacing() each spend `burn` gas before they answer.
contract FacedPool {
    address immutable inner;
    uint256 immutable burn;
    bool immutable short_;

    constructor(address i, uint256 b, bool s) {
        inner = i;
        burn = b;
        short_ = s;
    }

    fallback() external {
        uint256 g0 = gasleft();
        (bool ok, bytes memory r) = inner.staticcall(msg.data);
        bytes4 s = msg.sig;
        uint256 n = r.length;
        if (s == 0x3850c7bd || s == 0xd0c93a7c) {
            while (g0 - gasleft() < burn) {}
            if (short_ && s == 0x3850c7bd && msg.data.length > 4) n = 32;
            if (short_ && s == 0xd0c93a7c) { n = 64; assembly { mstore(add(r, 0x40), not(0)) } }
        }
        assembly {
            if iszero(ok) { revert(add(r, 0x20), n) }
            return(add(r, 0x20), n)
        }
    }
}

/// @dev The walk's slot0 read (36 bytes of calldata) at its two seams: it spends `burn` gas
///      before it answers, and answers the first `n` bytes of what `inner` answers. Every
///      other read is `inner`'s, untouched.
contract Slot0Seam {
    address immutable inner;
    uint256 public burn;
    uint256 public n = type(uint256).max;

    constructor(address i) { inner = i; }

    function set(uint256 b, uint256 n_) external { burn = b; n = n_; }

    fallback() external {
        uint256 g0 = gasleft();
        (bool ok, bytes memory r) = inner.staticcall(msg.data);
        uint256 len = r.length;
        if (msg.sig == 0x3850c7bd && msg.data.length > 4) {
            uint256 b = burn;
            while (g0 - gasleft() < b) {}
            if (n < len) len = n;
        }
        assembly {
            if iszero(ok) { revert(add(r, 0x20), len) }
            return(add(r, 0x20), len)
        }
    }
}

contract NewFrame {
    function lqi(Leg calldata leg, address tin, address tout, uint256 amt) external view returns (uint256, uint256, bool) {
        return BPC.legQuoteImpact(leg, tin, tout, amt);
    }
    function pays(address pool, uint256 amt, bool zfo, uint256 f, uint256 reads) external view returns (uint256, uint256) {
        return BPC.v3PaysOnBudget(pool, amt, zfo, f, reads);
    }
}

contract RefFrame {
    function lqi(RefLeg calldata leg, address tin, address tout, uint256 amt) external view returns (uint256, uint256, bool) {
        return REF.legQuoteImpact(leg, tin, tout, amt);
    }
    function pays(address pool, uint256 amt, bool zfo, uint256 f, uint256 reads) external view returns (uint256, uint256) {
        return REF.v3PaysOnBudget(pool, amt, zfo, f, reads);
    }
}

contract ReadOncePerEpoch is Test {
    NewFrame neu;
    RefFrame old;
    MockERC20 A;
    MockERC20 B;
    address[] pools;      // one per family: V3 book, V2 pair, Solidly pair, Algebra pool, codeless
    mapping(bytes32 => bool) seen;
    uint256 nonce;
    uint256 bitmapDups;   // of the last count: repeats of tickBitmap(int16), the walk's own (see LIMIT 2)

    function setUp() public {
        neu = new NewFrame();
        old = new RefFrame();
        A = new MockERC20("AAA", "AAA");
        B = new MockERC20("BBB", "BBB");
        MockV3TickPool v3 = new MockV3TickPool(address(A), address(B), 3000, 60);
        v3.initialize(1);
        v3.addPosition(0, 60, 1e21);
        v3.addPosition(-887220, 887220, 1e17);
        MockV2Pair v2 = new MockV2Pair(address(A), address(B));
        v2.setReserves(1e21, 2e21);
        MockSolidlyPair so = new MockSolidlyPair(address(A), address(B), false);
        so.setReserves(1e21, 2e21);
        MockAlgebraPool al = new MockAlgebraPool(address(A), address(B), 500);
        al.setState(uint160(1 << 96), 1e21);
        pools = [address(v3), address(v2), address(so), address(al), address(0xC0DE1E55)];
        for (uint256 i; i < 4; ++i) { A.mint(pools[i], 1e22); B.mint(pools[i], 1e22); }
    }

    function _leg(uint256 p, uint8 kind, bool zfo) internal view returns (Leg memory l, address tin, address tout) {
        l.pool = pools[p % pools.length];
        l.kind = kind;
        l.fee = 3000;
        l.tickSpacing = 60;
        l.zeroForOne = zfo;
        (address t0, address t1) = address(A) < address(B) ? (address(A), address(B)) : (address(B), address(A));
        (tin, tout) = zfo ? (t0, t1) : (t1, t0);
    }

    /// @dev c3/dup.py in forge. `strict`: the key is the calldata as sent (the identity).
    ///      Otherwise trailing zero bytes are dropped first, which also counts a getter asked
    ///      once bare and once padded: the residue the identity does not cover.
    function _dups(VmSafe.AccountAccess[] memory recs, address ours, bool strict) internal returns (uint256 n) {
        bytes32 epoch = keccak256(abi.encode(++nonce));
        bitmapDups = 0;
        for (uint256 i; i < recs.length; ++i) {
            VmSafe.AccountAccessKind k = recs[i].kind;
            if (k == VmSafe.AccountAccessKind.Call || k == VmSafe.AccountAccessKind.Create) {
                if (recs[i].accessor == ours) epoch = keccak256(abi.encode(epoch, i));
                continue;
            }
            if (k != VmSafe.AccountAccessKind.StaticCall || recs[i].accessor != ours) continue;
            bytes memory d = recs[i].data;
            if (!strict) {
                uint256 len = d.length;
                while (len > 4 && d[len - 1] == 0) --len;
                assembly ("memory-safe") { mstore(d, len) }
            }
            bytes32 key = keccak256(abi.encode(epoch, recs[i].account, d));
            if (seen[key]) { ++n; if (bytes4(d) == 0x5339c296) ++bitmapDups; }
            seen[key] = true;
        }
    }

    function _count(uint256 p, uint8 kind, bool zfo, uint256 amt, bool strict) internal returns (uint256) {
        (Leg memory l, address tin, address tout) = _leg(p, kind, zfo);
        vm.startStateDiffRecording();
        neu.lqi(l, tin, tout, amt);
        return _dups(vm.stopAndReturnStateDiff(), address(neu), strict);
    }

    // ---- the case: a concentrated pool, the measured Slipstream shape -----------------------
    function test_U1_ConcentratedLeg_ReadsEachGetterOncePerEpoch() public {
        assertEq(_count(0, BPC.KIND_V3, true, 1e18, true), 0, "legQuoteImpact repeats a read inside one epoch");
    }

    // ---- the family: every pool, every kind byte, both directions, any amount ---------------
    function testFuzz_U1_NoRepeatedReadInAnyFamily(uint256 p, uint8 kind, bool zfo, uint256 amt) public {
        uint256 n = _count(p, kind, zfo, bound(amt, 0, 1e24), true);
        assertEq(n - bitmapDups, 0, "a read repeated inside one epoch");
    }

    // ---- the family, exhaustively: every kind byte on every pool (no list of kinds) ---------
    function test_U1_NoRepeatedRead_EveryKindEveryPool() public {
        for (uint256 p; p < pools.length; ++p) for (uint256 k; k < 256; ++k) {
            uint256 n = _count(p, uint8(k), true, 1e18, true);
            assertEq(n - bitmapDups, 0, "a read repeated inside one epoch");
        }
    }

    // ---- the limit of the rule, pinned: bare vs padded calldata is not the same question ----
    function test_U1_Limit_BareAndPaddedReadsStay() public {
        assertEq(_count(0, BPC.KIND_V3, true, 1e18, false), 2, "slot0 and liquidity: bare once, padded once");
    }

    // ---- byte for byte against the frozen copy, the whole family, blind ---------------------
    function testFuzz_U1_SameAnswerAsReference_LegQuoteImpact(uint256 p, uint8 kind, bool zfo, uint256 amt) public view {
        (Leg memory l, address tin, address tout) = _leg(p, kind, zfo);
        bytes memory cd = abi.encodeWithSelector(NewFrame.lqi.selector, l, tin, tout, bound(amt, 0, 1e24));
        (bool okN, bytes memory rN) = address(neu).staticcall(cd);
        (bool okO, bytes memory rO) = address(old).staticcall(cd);
        assertEq(okN, okO, "one reverts, the other answers");
        assertEq(keccak256(rN), keccak256(rO), "legQuoteImpact differs from the reference");
    }

    function testFuzz_U1_SameAnswerAsReference_Walk(uint256 p, bool zfo, uint256 amt, uint256 f, uint256 reads) public view {
        bytes memory cd = abi.encodeWithSelector(
            NewFrame.pays.selector, pools[p % pools.length], bound(amt, 0, 1e24), zfo, f, bound(reads, 0, 40)
        );
        (bool okN, bytes memory rN) = address(neu).staticcall(cd);
        (bool okO, bytes memory rO) = address(old).staticcall(cd);
        assertEq(okN, okO, "one reverts, the other answers");
        assertEq(keccak256(rN), keccak256(rO), "v3PaysOnBudget differs from the reference");
    }

    // ---- extremes of the walk's read budget and of the amount, both directions --------------
    function test_U1_SameAnswerAsReference_Extremes() public view {
        uint256[6] memory amts = [uint256(0), 1, 2, 1e18, 1e24, type(uint128).max];
        uint256[7] memory rds = [uint256(0), 1, 5, 6, 7, 12, type(uint256).max];
        for (uint256 p; p < pools.length; ++p) for (uint256 a; a < 6; ++a) for (uint256 r; r < 7; ++r) for (uint256 z; z < 2; ++z) {
            bytes memory cd = abi.encodeWithSelector(NewFrame.pays.selector, pools[p], amts[a], z == 0, amts[5 - a], rds[r]);
            (bool okN, bytes memory rN) = address(neu).staticcall(cd);
            (bool okO, bytes memory rO) = address(old).staticcall(cd);
            assertEq(okN, okO, "one reverts, the other answers");
            assertEq(keccak256(rN), keccak256(rO), "v3PaysOnBudget differs from the reference at an extreme");
        }
    }

    // ---- seam 1, length: a short slot0 answer is tick 0, never the memory of the read before -
    function _sameAsRef(bytes memory cd, string memory what) internal view {
        (bool okN, bytes memory rN) = address(neu).staticcall(cd);
        (bool okO, bytes memory rO) = address(old).staticcall(cd);
        assertEq(okN, okO, "one reverts, the other answers");
        assertEq(keccak256(rN), keccak256(rO), what);
    }

    function test_U1_ShortSlot0_SameAnswerAsReference() public {
        FacedPool fp = new FacedPool(pools[0], 0, true);
        uint256[5] memory amts = [uint256(1), 1e15, 1e18, 1e21, 1e24];
        uint256 walked;
        for (uint256 a; a < 5; ++a) for (uint256 z; z < 2; ++z) {
            (Leg memory l, address tin, address tout) = _leg(0, BPC.KIND_V3, z == 0);
            l.pool = address(fp);
            _sameAsRef(
                abi.encodeWithSelector(NewFrame.lqi.selector, l, tin, tout, amts[a]),
                "legQuoteImpact differs from the reference on a short slot0"
            );
            _sameAsRef(
                abi.encodeWithSelector(NewFrame.pays.selector, address(fp), amts[a], z == 0, 7, BPC.V3_PAY_READS),
                "v3PaysOnBudget differs from the reference on a short slot0"
            );
            (, uint256 left) = neu.pays(address(fp), amts[a], z == 0, 7, BPC.V3_PAY_READS);
            if (left + 5 <= BPC.V3_PAY_READS) ++walked; // fee, tickSpacing, price, tick, liquidity
        }
        assertGt(walked, 0, "no case walked past the short slot0: nothing was compared");
    }

    // ---- seam 2, gas: a fed read gets its whole GAS_CAP or the frame refuses, empty ---------
    /// @dev The edge, built: tickSpacing() and slot0() each spend all but 1/64 of GAS_CAP, the
    ///      most a getter can spend and still answer. Between the gas at which fee() may be
    ///      asked (CL_FEE_FLOOR) and a quarter of a cap above it, what tickSpacing() left is
    ///      under the floor of slot0: the frame must refuse there, not answer the caller's `f`.
    function test_U1_StarvedSlot0_FullAnswerOrNothing() public {
        FacedPool fp = new FacedPool(pools[0], BPC.GAS_CAP - BPC.GAS_CAP / 64, false);
        bytes memory cd = abi.encodeWithSelector(NewFrame.pays.selector, address(fp), 1e18, true, 7, BPC.V3_PAY_READS);
        (bool ok0, bytes memory full) = address(neu).staticcall(cd);
        assertTrue(ok0, "the walk answers at full gas");
        (, uint256 left) = abi.decode(full, (uint256, uint256));
        assertLe(left + 5, BPC.V3_PAY_READS, "at full gas the walk goes past slot0");
        uint256 answered;
        uint256 refused;
        uint256 fine = BPC.CL_FEE_FLOOR + BPC.GAS_CAP / 4;
        for (uint256 g = BPC.CL_FEE_FLOOR - BPC.GAS_CAP / 16; g < BPC.CL_FEE_FLOOR + 4 * BPC.GAS_CAP; g += g < fine ? 53 : 997) {
            (bool ok, bytes memory r) = address(neu).staticcall{gas: g}(cd);
            if (!ok) {
                ++refused;
                assertEq(r.length, 0, "a refusal carries no data");
                continue;
            }
            ++answered;
            assertEq(keccak256(r), keccak256(full), "a starved walk answered, and not what the book pays");
        }
        assertGt(answered, 0, "the sweep never reached a gas that answers");
        assertGt(refused, 0, "the sweep never reached a gas that refuses");
    }

    /// @dev The same law, blind: any spend a getter can make and still answer, any gas, any
    ///      amount, both directions, any single-range figure `f` handed in.
    function testFuzz_U1_UnderEveryGas_FullAnswerOrNothing(uint256 burn, uint256 g, uint256 amt, bool zfo, uint256 f) public {
        FacedPool fp = new FacedPool(pools[0], bound(burn, 0, BPC.GAS_CAP - BPC.GAS_CAP / 64), false);
        bytes memory cd = abi.encodeWithSelector(
            NewFrame.pays.selector, address(fp), bound(amt, 0, 1e24), zfo, f, BPC.V3_PAY_READS
        );
        (bool ok0, bytes memory full) = address(neu).staticcall(cd);
        (bool ok, bytes memory r) = address(neu).staticcall{gas: bound(g, 0, BPC.CL_FEE_FLOOR + 4 * BPC.GAS_CAP)}(cd);
        if (!ok) {
            assertEq(r.length, 0, "a refusal carries no data");
            return;
        }
        assertTrue(ok0, "answered under less gas, refused under all of it");
        assertEq(keccak256(r), keccak256(full), "a starved walk answered, and not what the book pays");
    }

    // ---- what the carried read is worth here (mock pool: the floor of the saving) -----------
    function test_U1_GasOfTheCarriedReads() public {
        (Leg memory l, address tin, address tout) = _leg(0, BPC.KIND_V3, true);
        uint256 g0 = gasleft(); old.lqi(_ref(l), tin, tout, 1e18); uint256 gOld = g0 - gasleft();
        g0 = gasleft(); neu.lqi(l, tin, tout, 1e18); uint256 gNew = g0 - gasleft();
        emit log_named_uint("legQuoteImpact gas, reference", gOld);
        emit log_named_uint("legQuoteImpact gas, carried  ", gNew);
        assertLe(gNew, gOld, "carrying a read costs more than repeating it");
    }

    // ---- seam 3, the price word: read only from an answer long enough to hold it -----------
    /// @dev Every length around the two words the walk takes. Under 32 bytes there is no
    ///      price: the walk answers the caller's `f` with three reads spent (fee, tickSpacing,
    ///      price), never the calldata the short answer landed on.
    function test_U1_Slot0Seam_PriceIsReadOnlyFromAnAnswerThatHoldsIt() public {
        Slot0Seam s = new Slot0Seam(pools[0]);
        uint256 R = BPC.V3_PAY_READS;
        for (uint256 n; n < 226; ++n) for (uint256 z; z < 2; ++z) {
            s.set(0, n);
            (uint256 out, uint256 left) = neu.pays(address(s), 1e18, z == 0, 7, R);
            if (n < 32) {
                assertEq(left, R - 3, "a slot0 answer too short to hold the price was walked past");
                assertEq(out, 7, "a slot0 answer too short to hold the price moved the answer off f");
            } else {
                assertLe(left + 5, R, "a slot0 answer that holds the price was not read");
            }
            _sameAsRef(
                abi.encodeWithSelector(NewFrame.pays.selector, address(s), 1e18, z == 0, 7, R),
                "v3PaysOnBudget differs from the reference on a truncated slot0"
            );
        }
    }

    // ---- seam 4, the cap: slot0() is handed GAS_CAP and no more ---------------------------
    /// @dev What the pool is handed is under GAS_CAP, and it must spend `burn` of it before it
    ///      answers: with burn >= GAS_CAP there is no answer, whatever gas the frame holds.
    function test_U1_Slot0Seam_PastTheCapThereIsNoAnswer() public {
        Slot0Seam s = new Slot0Seam(pools[0]);
        uint256 R = BPC.V3_PAY_READS;
        uint256[6] memory burns =
            [uint256(0), BPC.GAS_CAP / 2, BPC.GAS_CAP, BPC.GAS_CAP + 1, 2 * BPC.GAS_CAP, 16 * BPC.GAS_CAP];
        for (uint256 b; b < 6; ++b) for (uint256 z; z < 2; ++z) {
            s.set(burns[b], type(uint256).max);
            (uint256 out, uint256 left) = neu.pays(address(s), 1e18, z == 0, 7, R);
            if (burns[b] >= BPC.GAS_CAP) {
                assertEq(left, R - 3, "slot0 answered on more gas than the cap");
                assertEq(out, 7, "a slot0 past the cap moved the answer off f");
            } else {
                assertLe(left + 5, R, "a slot0 inside the cap was not read");
            }
            _sameAsRef(
                abi.encodeWithSelector(NewFrame.pays.selector, address(s), 1e18, z == 0, 7, R),
                "v3PaysOnBudget differs from the reference on a slot0 that burns"
            );
        }
    }

    // ---- seam 5, the sentinel: every uint24 a pool can answer is a read --------------------
    /// @dev fee() == 0xFFFFFF is the highest answer `getV3Fee` can hand on. It is carried like
    ///      any other (and refused by the walk as a fee of 100% or more); it is not "unread".
    function test_U1_TopFee_IsACarriedRead_NotTheSentinel() public {
        MockV3TickPool top = new MockV3TickPool(address(A), address(B), 0xFFFFFF, 60);
        top.initialize(1);
        top.addPosition(0, 60, 1e21);
        A.mint(address(top), 1e22);
        B.mint(address(top), 1e22);
        assertEq(top.fee(), 0xFFFFFF, "premise: the pool answers the top of uint24");
        pools.push(address(top));
        uint256 p = pools.length - 1;
        for (uint256 z; z < 2; ++z) {
            assertEq(_count(p, BPC.KIND_V3, z == 0, 1e18, true), 0, "the top fee a pool can answer was asked twice in one epoch");
            (Leg memory l, address tin, address tout) = _leg(p, BPC.KIND_V3, z == 0);
            _sameAsRef(
                abi.encodeWithSelector(NewFrame.lqi.selector, l, tin, tout, 1e18),
                "legQuoteImpact differs from the reference on the top fee"
            );
        }
    }

    /// @dev Both seams of the one slot0 read, blind: any spend, any length, any amount, both
    ///      directions, any `f`, any read budget. Same bytes as the frozen copy through both
    ///      doors; and no price where the answer cannot hold one.
    function testFuzz_U1_Slot0Seam_AnyBurnAnyLength_SameAnswerAsReference(
        uint256 burn, uint256 n, uint256 amt, bool zfo, uint256 f, uint256 reads
    ) public {
        Slot0Seam s = new Slot0Seam(pools[0]);
        burn = bound(burn, 0, 3 * BPC.GAS_CAP);
        n = bound(n, 0, 256);
        amt = bound(amt, 1, 1e24);
        reads = bound(reads, 0, 24);
        s.set(burn, n);
        _sameAsRef(
            abi.encodeWithSelector(NewFrame.pays.selector, address(s), amt, zfo, f, reads),
            "v3PaysOnBudget differs from the reference at a slot0 seam"
        );
        (Leg memory l, address tin, address tout) = _leg(0, BPC.KIND_V3, zfo);
        l.pool = address(s);
        _sameAsRef(
            abi.encodeWithSelector(NewFrame.lqi.selector, l, tin, tout, amt),
            "legQuoteImpact differs from the reference at a slot0 seam"
        );
        if (reads >= 6 && (n < 32 || burn >= BPC.GAS_CAP)) {
            (uint256 out, uint256 left) = neu.pays(address(s), amt, zfo, f, reads);
            assertEq(left, reads - 3, "a slot0 with no price was walked past");
            assertEq(out, f, "a slot0 with no price moved the answer off f");
        }
    }

    function _ref(Leg memory l) internal pure returns (RefLeg memory r) {
        r = abi.decode(abi.encode(l), (RefLeg));
    }
}

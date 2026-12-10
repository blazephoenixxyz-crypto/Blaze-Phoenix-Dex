// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// =============================================================================
//  GateDoorsFuzz — one fuzzed property per external door of the Gate and of its
//  wrapper. Written on origin/main 0d32d2f, where every door below had no fuzz
//  (docs/assurance/FUZZ_COVERAGE.md). Nothing here was red on that commit: this
//  file is the net under the doors, and each test names the mutant that turns it
//  red (.github/scripts/mutants.py, rows "gate-fuzz-1201").
//
//  Each property is universal over what the door is indexed by: every family
//  f in uint8 (no family constant is special), both directions, both argument
//  orders of the pair, any amount in the venue's range. The oracle is never the
//  Gate: the opcode walk, CREATE2, the short side and the materiality rule are
//  written again here, in another shape, with their constants as literals.
// =============================================================================

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixGate, BlazePhoenixGateWrapper} from "../src/BlazePhoenixGate.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {
    MockGateVenue, MockGateRegistry, MockGateAdapter, MockGateHostileAdapter
} from "./mocks/MockGateAdapters.sol";

/// Honest adapter whose answers are a function of EVERY argument the wrapper hands it, so a
/// wrapper that passes the wrong venue pool, aux word, direction or amount is seen.
contract GateEchoAdapter is MockGateAdapter {
    bytes32 public x0;
    bytes32 public x1;
    bool public sour;

    constructor(BlazePhoenixGate g, MockGateRegistry r) MockGateAdapter(g, r) {}

    function setAux(bytes32 a, bytes32 b) external { (x0, x1) = (a, b); }
    function setSour(bool s) external { sour = s; }

    function resolve(address t0, address t1, uint24, bytes calldata hint)
        external view override returns (address vp, bytes32, bytes32)
    {
        vp = abi.decode(hint, (address));
        require(REG.isPool(vp), "resolve: not the venue's pool");
        require(MockGateVenue(vp).token0() == t0 && MockGateVenue(vp).token1() == t1, "resolve: pair");
        return (vp, x0, x1);
    }

    function quote(address vp, bytes32 a, bytes32 b, bool zf, uint256 amt)
        external view override returns (uint256, uint256)
    {
        require(!sour, "sour");
        return (uint256(keccak256(abi.encode("quote", vp, a, b, zf, amt))), declaredDepth);
    }

    function quoteCall(address vp, bytes32 a, bytes32 b, bool zf, uint256 amt) external view override returns (uint256) {
        require(!sour, "sour");
        return uint256(keccak256(abi.encode("quoteCall", vp, a, b, zf, amt)));
    }
}

contract GateDoorsFuzzTest is Test {
    uint256 constant DELAY = 172_800; // 48 h, as a literal: not read from the Gate
    uint256 constant STOCK = 1_000_000e18;

    BlazePhoenixGate gate;
    MockGateRegistry reg;
    MockGateVenue venue;
    MockGateAdapter adapter;
    GateEchoAdapter echo;
    MockGateHostileAdapter hostile;
    MockERC20 t0;
    MockERC20 t1;

    // The callback payer: pays `asked + overBy - underBy`.
    uint256 overBy;
    uint256 underBy;

    function setUp() public {
        vm.warp(1_800_000_000);
        MockERC20 a = new MockERC20("A", "A");
        MockERC20 b = new MockERC20("B", "B");
        (t0, t1) = address(a) < address(b) ? (a, b) : (b, a);
        gate = new BlazePhoenixGate(address(this));
        reg = new MockGateRegistry();
        venue = _venue(STOCK, STOCK);
        adapter = new MockGateAdapter(gate, reg);
        echo = new GateEchoAdapter(gate, reg);
        hostile = new MockGateHostileAdapter(gate, reg);
    }

    // ─── helpers ───

    function _err(uint8 c) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(BlazePhoenixGate.GateE.selector, c);
    }

    function _venue(uint256 b0, uint256 b1) internal returns (MockGateVenue v) {
        v = new MockGateVenue(address(t0), address(t1));
        reg.add(address(v));
        t0.mint(address(v), b0);
        t1.mint(address(v), b1);
        v.sync();
    }

    function _accept(uint8 f, address a) internal {
        gate.proposeAdapter(f, a);
        vm.warp(vm.getBlockTimestamp() + DELAY);
        gate.acceptAdapter(f);
    }

    function _key(uint8 f, uint16 slot) internal pure returns (uint24) {
        return uint24(uint256(f) << 16 | slot);
    }

    function _pending(uint8 f) internal view returns (address a, uint64 eta, bytes32 h) {
        return gate.pendingOf(f);
    }

    /// `create` and `params` in ONE frame: the profile isolates top-level calls, and transient
    /// storage ends with the transaction.
    function createAndParams(address tA, address tB, uint24 key, bytes calldata hint)
        external returns (address w, address p0, address p1, uint24 pk, address pv, bytes32 px0, bytes32 px1)
    {
        w = gate.create(tA, tB, key, hint);
        (p0, p1, pk, pv, px0, px1) = gate.params();
    }

    function uniswapV3SwapCallback(int256 a0, int256 a1, bytes calldata) external {
        BlazePhoenixGateWrapper w = BlazePhoenixGateWrapper(msg.sender);
        (MockERC20 t, int256 amt) = a0 > 0 ? (MockERC20(w.token0()), a0) : (MockERC20(w.token1()), a1);
        if (amt <= 0) return;
        t.transfer(msg.sender, uint256(amt) + overBy - underBy);
    }

    /// The opcode walk again, as a countdown over PUSH data instead of an index jump.
    function _refClean(bytes memory c) internal pure returns (bool) {
        if (c.length == 0 || c[0] == 0xEF) return false;
        uint256 dataLeft;
        for (uint256 i; i < c.length; ++i) {
            if (dataLeft != 0) { --dataLeft; continue; }
            uint8 b = uint8(c[i]);
            if (b == 0xF4 || b == 0xF2 || b == 0xFF) return false;
            if (b >= 0x60 && b <= 0x7F) dataLeft = uint256(b) - 0x5F;
        }
        return true;
    }

    /// CREATE2 again, by abi.encodePacked.
    function _refWrapper(uint24 key) internal view returns (address) {
        bytes32 salt = keccak256(abi.encode(address(t0), address(t1), key));
        bytes32 init = keccak256(type(BlazePhoenixGateWrapper).creationCode);
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(gate), salt, init)))));
    }

    // ─── Gate.codeIsClean ───

    /// For every runtime code c: codeIsClean(c) == the opcode walk. The structured arms force
    /// the two cases random bytes rarely reach: a banned byte that is PUSH data (clean) and
    /// the same byte one position later, as an opcode (refused), at every PUSH width 1..32.
    function testFuzz_CodeIsClean_IsTheOpcodeWalkOverEveryCode(bytes memory code, uint8 width, uint8 bannedSeed, uint8 cut)
        public
    {
        address x = address(0xC0DE);
        vm.etch(x, code);
        assertEq(gate.codeIsClean(x), _refClean(code), "random code");

        uint256 n = bound(width, 1, 32);
        bytes1 banned = [bytes1(0xF4), bytes1(0xF2), bytes1(0xFF)][bannedSeed % 3];
        bytes memory data = new bytes(n);
        for (uint256 i; i < n; ++i) data[i] = banned;
        bytes memory asData = abi.encodePacked(bytes1(uint8(0x5F + n)), data, bytes1(0x00));
        vm.etch(x, asData);
        assertTrue(gate.codeIsClean(x), "a banned byte inside PUSH data is data");
        assertTrue(_refClean(asData), "reference: data");

        bytes memory asOp = abi.encodePacked(bytes1(uint8(0x5F + n)), data, banned);
        vm.etch(x, asOp);
        assertFalse(gate.codeIsClean(x), "the same byte after the data is an opcode");
        assertFalse(_refClean(asOp), "reference: opcode");

        // A PUSH whose data runs past the end of the code: the walk ends, nothing is an opcode.
        bytes memory truncated = new bytes(1 + bound(cut, 0, n - 1));
        truncated[0] = bytes1(uint8(0x5F + n));
        for (uint256 i = 1; i < truncated.length; ++i) truncated[i] = banned;
        vm.etch(x, truncated);
        assertTrue(gate.codeIsClean(x), "truncated PUSH data");

        vm.etch(x, "");
        assertFalse(gate.codeIsClean(x), "empty code");
        vm.etch(x, abi.encodePacked(bytes1(0xEF), code));
        assertFalse(gate.codeIsClean(x), "0xEF prefix");
    }

    // ─── Gate.proposeAdapter ───

    /// For every family f and every time T: only the curator proposes, only scanned code is
    /// proposed, and a proposal writes exactly (adapter, T + 48 h, codehash) and nothing live.
    function testFuzz_ProposeAdapter_OnlyTheCuratorWritesARowDueIn48h(uint8 f, address stranger, uint40 T, uint8 bannedSeed)
        public
    {
        vm.assume(stranger != address(this));
        vm.warp(bound(T, 1, type(uint40).max - DELAY));

        vm.prank(stranger);
        vm.expectRevert(_err(1));
        gate.proposeAdapter(f, address(adapter));

        address dirty = address(0xD1127);
        vm.etch(dirty, abi.encodePacked(bytes1(0x00), [bytes1(0xF4), bytes1(0xF2), bytes1(0xFF)][bannedSeed % 3]));
        vm.expectRevert(_err(6));
        gate.proposeAdapter(f, dirty);

        gate.proposeAdapter(f, address(adapter));
        (address a, uint64 eta, bytes32 h) = _pending(f);
        assertEq(a, address(adapter), "pending adapter");
        assertEq(eta, vm.getBlockTimestamp() + DELAY, "eta is now + 48 h, to the second");
        assertEq(h, address(adapter).codehash, "pending codehash");
        assertEq(gate.adapterOf(f), address(0), "a proposal is not live");
        assertEq(gate.liveAdapter(f), address(0), "a proposal does not execute");
        assertEq(gate.familiesUsed(), 0, "a proposal uses no family");
    }

    // ─── Gate.acceptAdapter ───

    /// For every pair of families f != g and every wait dt: accept lands only for the curator,
    /// only from eta on, only on the proposed code; it sets exactly family f's row and bit,
    /// and after the renounce a family that was ever live takes no proposal and no accept.
    function testFuzz_AcceptAdapter_LandsFromEtaOnTheProposedCodeAndSetsOneBit(
        uint8 f, uint8 g, uint32 dt, bool moved, address stranger
    ) public {
        vm.assume(f != g && stranger != address(this));
        vm.expectRevert(_err(8));
        gate.acceptAdapter(f);

        uint256 T = vm.getBlockTimestamp();
        gate.proposeAdapter(f, address(echo));
        uint256 wait = bound(dt, 0, 2 * DELAY);
        vm.warp(T + wait);

        vm.prank(stranger);
        vm.expectRevert(_err(1));
        gate.acceptAdapter(f);

        if (wait < DELAY) {
            vm.expectRevert(_err(7));
            gate.acceptAdapter(f);
            vm.warp(T + DELAY - 1);
            vm.expectRevert(_err(7));
            gate.acceptAdapter(f);
            vm.warp(T + DELAY); // exactly eta: accepted
        }
        bytes memory code = address(echo).code;
        bytes32 pin = address(echo).codehash;
        if (moved) {
            vm.etch(address(echo), abi.encodePacked(code, bytes1(0x00)));
            vm.expectRevert(_err(9));
            gate.acceptAdapter(f);
            vm.etch(address(echo), code);
        }
        gate.acceptAdapter(f);
        assertEq(gate.adapterOf(f), address(echo), "adapterOf");
        assertEq(gate.pinOf(f), pin, "pinOf");
        assertEq(gate.liveAdapter(f), address(echo), "live");
        assertEq(gate.familiesUsed(), uint256(1) << f, "one bit");
        (address pa, uint64 pe, bytes32 ph) = _pending(f);
        assertTrue(pa == address(0) && pe == 0 && ph == bytes32(0), "pending consumed");

        _accept(g, address(adapter));
        assertEq(gate.familiesUsed(), (uint256(1) << f) | (uint256(1) << g), "both bits, neither lost");
        assertEq(gate.liveAdapter(f), address(echo), "f untouched by g");

        // A replacement proposed before the renounce cannot land after it; a new family can.
        gate.proposeAdapter(f, address(adapter));
        gate.renounceControl();
        vm.warp(vm.getBlockTimestamp() + DELAY);
        vm.expectRevert(_err(10));
        gate.acceptAdapter(f);
        vm.expectRevert(_err(10));
        gate.proposeAdapter(g, address(echo));
        uint8 h = f;
        unchecked { while (h == f || h == g) ++h; }
        _accept(h, address(adapter));
        assertEq(gate.liveAdapter(h), address(adapter), "a new family is still added after the renounce");
        assertEq(gate.liveAdapter(f), address(echo), "f still the accepted adapter");
    }

    // ─── Gate.clearAdapter ───

    /// For every pair of families f != g: only the admin with live control clears, and a clear
    /// zeroes family f's adapter and pending row and nothing of family g.
    function testFuzz_ClearAdapter_OnlyLiveControlClearsOnlyThatFamily(uint8 f, uint8 g, address stranger, bool renounce)
        public
    {
        vm.assume(f != g && stranger != address(this));
        _accept(f, address(echo));
        _accept(g, address(adapter));
        gate.proposeAdapter(f, address(adapter));
        uint256 used = gate.familiesUsed();
        bytes32 pin = gate.pinOf(f);

        vm.prank(stranger);
        vm.expectRevert(_err(2));
        gate.clearAdapter(f);

        if (renounce) {
            gate.renounceControl();
            vm.expectRevert(_err(2));
            gate.clearAdapter(f);
            assertEq(gate.liveAdapter(f), address(echo), "after the renounce nothing is cleared");
            return;
        }
        gate.clearAdapter(f);
        assertEq(gate.adapterOf(f), address(0), "adapterOf cleared");
        assertEq(gate.liveAdapter(f), address(0), "no live adapter");
        (address pa, uint64 pe, bytes32 ph) = _pending(f);
        assertTrue(pa == address(0) && pe == 0 && ph == bytes32(0), "pending cleared");
        assertEq(gate.pinOf(f), pin, "the pin is left as it was");
        assertEq(gate.familiesUsed(), used, "used bits never clear");
        assertEq(gate.adapterOf(g), address(adapter), "g untouched");
        assertEq(gate.liveAdapter(g), address(adapter), "g still live");
    }

    // ─── Gate.liveAdapter ───

    /// For every family f and every code c: liveAdapter(f) is the accepted adapter exactly
    /// while keccak(code at that address) is the pin taken at the proposal, and zero otherwise.
    function testFuzz_LiveAdapter_IsTheAdapterOnlyWhileItsCodeIsThePin(uint8 f, bytes memory newCode) public {
        assertEq(gate.liveAdapter(f), address(0), "no adapter set");
        bytes memory code = address(echo).code;
        bytes32 pin = keccak256(code);
        _accept(f, address(echo));
        assertEq(gate.liveAdapter(f), address(echo), "live at the pin");
        vm.etch(address(echo), newCode);
        assertEq(gate.liveAdapter(f), keccak256(newCode) == pin ? address(echo) : address(0), "code moved");
        vm.etch(address(echo), code);
        assertEq(gate.liveAdapter(f), address(echo), "live again at the pin");
    }

    // ─── Gate.create, params, wrappersOf, wrapperAddress ───

    /// For every family, every slot run and both argument orders: a wrapper is created only by
    /// the curator, only for a sorted non-degenerate pair under a non-zero key of a live
    /// family; it lands at CREATE2(gate, keccak(t0, t1, key), init hash) = wrapperAddress in
    /// both orders; its immutables are the sorted pair, the key, the adapter's resolve answer;
    /// the pair's list holds key << 160 | wrapper in creation order, the same in both orders,
    /// and the fifth create is refused.
    function testFuzz_Create_LandsAtTheDerivedAddressWithTheResolvedParams(
        uint8 fam, uint16 slot, bool flip, bytes32 x0, bytes32 x1, address stranger
    ) public {
        vm.assume(stranger != address(this));
        uint16 s = uint16(bound(slot, 1, 65_000));
        echo.setAux(x0, x1);
        _accept(fam, address(echo));
        (address tA, address tB) = flip ? (address(t1), address(t0)) : (address(t0), address(t1));
        bytes memory hint = abi.encode(address(venue));
        {
            (address z0, address z1, uint24 zk, address zv, bytes32 zx0, bytes32 zx1) = gate.params();
            assertTrue(z0 == address(0) && z1 == address(0) && zk == 0 && zv == address(0), "params before any create");
            assertTrue(zx0 == bytes32(0) && zx1 == bytes32(0), "aux before any create");
        }

        vm.prank(stranger);
        vm.expectRevert(_err(1));
        gate.create(tA, tB, _key(fam, s), hint);
        vm.expectRevert(_err(3));
        gate.create(tA, tA, _key(fam, s), hint);
        vm.expectRevert(_err(3));
        gate.create(address(0), tB, _key(fam, s), hint);
        vm.expectRevert(_err(3));
        gate.create(tA, tB, 0, hint);
        vm.expectRevert(_err(4));
        gate.create(tA, tB, _key(fam ^ 1, s), hint);

        uint256[4] memory want;
        for (uint16 i; i < 4; ++i) {
            uint24 key = _key(fam, s + i);
            address predicted = gate.wrapperAddress(tA, tB, key);
            assertEq(predicted, gate.wrapperAddress(tB, tA, key), "wrapperAddress: order of the pair");
            assertEq(predicted, _refWrapper(key), "wrapperAddress: CREATE2");
            assertFalse(gate.isWrapper(predicted), "not a wrapper before create");

            (address w, address p0, address p1, uint24 pk, address pv, bytes32 px0, bytes32 px1) =
                this.createAndParams(tA, tB, key, hint);
            assertEq(w, predicted, "created where derived");
            assertTrue(gate.isWrapper(w), "isWrapper");
            assertTrue(p0 == address(t0) && p1 == address(t1) && pk == key && pv == address(venue), "params");
            assertTrue(px0 == x0 && px1 == x1, "params aux");

            BlazePhoenixGateWrapper x = BlazePhoenixGateWrapper(w);
            assertTrue(x.gate() == address(gate) && x.token0() == address(t0) && x.token1() == address(t1), "wrapper pair");
            assertTrue(x.fee() == key && x.family() == fam && x.venuePool() == address(venue), "wrapper key");
            assertTrue(x.aux0() == x0 && x.aux1() == x1, "wrapper aux, in order");

            want[i] = (uint256(key) << 160) | uint160(w);
            uint256[4] memory ab = gate.wrappersOf(tA, tB);
            uint256[4] memory ba = gate.wrappersOf(tB, tA);
            for (uint256 j; j < 4; ++j) {
                assertEq(ab[j], j <= i ? want[j] : 0, "list in creation order, zero past the last");
                assertEq(ba[j], ab[j], "wrappersOf: order of the pair");
            }
        }
        vm.expectRevert(_err(16));
        gate.create(tA, tB, _key(fam, s + 4), hint);
    }

    // ─── Gate.vitalOf ───

    /// For every venue holding (b0, b1) and every declared depth d: vitalOf reads
    /// min(d, min(b0, b1)) (18-decimal tokens), zero vitality for a wrapper never used, and
    /// zeros for an address the Gate did not create, a failing quote's depth, a cleared family.
    function testFuzz_VitalOf_DepthIsTheDeclaredWordCappedByTheShortSide(
        uint8 fam, uint112 b0, uint112 b1, uint256 declared, address other
    ) public {
        MockGateVenue v = _venue(b0, b1);
        echo.setDeclaredDepth(declared);
        _accept(fam, address(echo));
        address w = gate.create(address(t0), address(t1), _key(fam, 7), abi.encode(address(v)));
        vm.assume(other != w);

        uint256 shortSide = b0 < b1 ? b0 : b1;
        (uint256 vit, uint256 depth, uint256 psi) = gate.vitalOf(w);
        assertEq(depth, declared < shortSide ? declared : shortSide, "min(declared, short side)");
        assertEq(vit, 0, "never used");

        (vit, depth, psi) = gate.vitalOf(other);
        assertTrue(vit == 0 && depth == 0 && psi == 0, "not a wrapper of this Gate");

        echo.setSour(true);
        (, depth,) = gate.vitalOf(w);
        assertEq(depth, 0, "a failing quote declares nothing");
        echo.setSour(false);

        gate.clearAdapter(fam);
        (vit, depth, psi) = gate.vitalOf(w);
        assertTrue(vit == 0 && depth == 0 && psi == 0, "a cleared family does not rank");
    }

    // ─── Wrapper.swap ───

    /// For every family, direction, recipient, amount and overpayment: the wrapper forwards
    /// what ARRIVED (not what it asked), returns (asked, -landed) in V3's signs with landed =
    /// the recipient's delta = the venue's price of what arrived, and neither it nor the
    /// adapter keeps a wei of either token.
    function testFuzz_WrapperSwap_ForwardsWhatArrivedAndReturnsWhatLanded(
        uint8 fam, uint96 amt_, uint96 extra_, bool zf, uint160 rcpt
    ) public {
        _accept(fam, address(adapter));
        BlazePhoenixGateWrapper w =
            BlazePhoenixGateWrapper(gate.create(address(t0), address(t1), _key(fam, 1), abi.encode(address(venue))));
        address recipient = address(uint160(bound(rcpt, 0x10000, type(uint160).max)));
        vm.assume(recipient != address(venue) && recipient != address(adapter) && recipient != address(w));
        uint256 amt = bound(amt_, 1, STOCK);
        uint256 extra = bound(extra_, 0, STOCK - amt);
        (MockERC20 tIn, MockERC20 tOut) = zf ? (t0, t1) : (t1, t0);
        tIn.mint(address(this), amt + extra);
        uint256 payerBefore = tIn.balanceOf(address(this));
        uint256 rcptBefore = tOut.balanceOf(recipient);
        uint256 venueBefore = tIn.balanceOf(address(venue));

        overBy = extra;
        (int256 a0, int256 a1) = w.swap(recipient, zf, int256(amt), 0, "");
        overBy = 0;

        uint256 landed = (amt + extra) * 9_970 / 10_000; // MockGateVenue's price, as a literal
        assertEq(tOut.balanceOf(recipient) - rcptBefore, landed, "landed = the venue's price of what arrived");
        assertEq(zf ? a0 : a1, int256(amt), "input leg = asked");
        assertEq(zf ? a1 : a0, -int256(landed), "output leg = -landed");
        assertEq(payerBefore - tIn.balanceOf(address(this)), amt + extra, "payer paid");
        assertEq(tIn.balanceOf(address(venue)) - venueBefore, amt + extra, "all of it reached the venue");
        assertEq(t0.balanceOf(address(w)) + t1.balanceOf(address(w)), 0, "wrapper holds nothing");
        assertEq(t0.balanceOf(address(adapter)) + t1.balanceOf(address(adapter)), 0, "adapter holds nothing");
    }

    /// For every family, direction and amount: each refusal carries its own code. Not exact-in
    /// is 12 (0, -1 and int256.min spelled out), a short payment is 13, an adapter that keeps
    /// input or output is 14, a wrapper left holding either is 15, a cleared family is 4.
    function testFuzz_WrapperSwap_RefusesEachBreachByItsOwnCode(
        uint8 fam, int256 spec, uint96 amt_, uint96 short_, bool zf, uint8 modeSeed
    ) public {
        uint8 hfam = fam ^ 0x80;
        _accept(fam, address(adapter));
        _accept(hfam, address(hostile));
        bytes memory hint = abi.encode(address(venue));
        BlazePhoenixGateWrapper w = BlazePhoenixGateWrapper(gate.create(address(t0), address(t1), _key(fam, 1), hint));
        BlazePhoenixGateWrapper hw = BlazePhoenixGateWrapper(gate.create(address(t0), address(t1), _key(hfam, 1), hint));
        t0.mint(address(hostile), STOCK);
        t1.mint(address(hostile), STOCK);
        uint256 amt = bound(amt_, 2, STOCK);
        (zf ? t0 : t1).mint(address(this), 2 * amt);

        int256[4] memory notExactIn = [int256(0), int256(-1), type(int256).min, bound(spec, type(int256).min, 0)];
        for (uint256 i; i < 4; ++i) {
            vm.expectRevert(_err(12));
            w.swap(address(this), zf, notExactIn[i], 0, "");
        }

        underBy = bound(short_, 1, amt);
        vm.expectRevert(_err(13));
        w.swap(address(this), zf, int256(amt), 0, "");
        underBy = 0;

        uint8[4] memory modes = [1, 2, 8, 9]; // KEEP_INPUT, SKIM_OUTPUT, REFUND_WRAPPER, OUT_TO_WRAPPER
        uint8[4] memory codes = [14, 14, 15, 15];
        for (uint256 i; i < 4; ++i) {
            uint256 k = (uint256(modeSeed) + i) % 4;
            hostile.setMode(modes[k]);
            vm.expectRevert(_err(codes[k]));
            hw.swap(address(this), zf, int256(amt), 0, "");
        }

        gate.clearAdapter(fam);
        vm.expectRevert(_err(4));
        w.swap(address(this), zf, int256(amt), 0, "");
    }

    /// For every family, direction and amount, one wei either side of both thresholds: the
    /// wrapper's use count ticks exactly when out != 0, paid >= vIn >> 16 and out >= vOut >> 16
    /// (the venue's balances before the push, each in its own token).
    function testFuzz_WrapperSwap_TicksExactlyWhenMaterialOnBothSides(
        uint8 fam, uint80 paid_, uint8 dIn_, uint8 dOut_, uint16 lowIn, uint16 lowOut, bool zf
    ) public {
        uint256 paid = bound(paid_, 2, 1e20);
        uint256 dIn = bound(dIn_, 0, 2);
        uint256 dOut = bound(dOut_, 0, 2);
        uint256 vIn = ((paid + dIn - 1) << 16) | lowIn;
        uint256 vOut = ((paid + dOut - 1) << 16) | lowOut;
        MockGateVenue v = zf ? _venue(vIn, vOut) : _venue(vOut, vIn);
        v.setPayBps(10_000); // out == paid
        _accept(fam, address(adapter));
        BlazePhoenixGateWrapper w =
            BlazePhoenixGateWrapper(gate.create(address(t0), address(t1), _key(fam, 1), abi.encode(address(v))));
        (zf ? t0 : t1).mint(address(this), paid);

        uint256 before = w.vitalSlot();
        w.swap(address(this), zf, int256(paid), 0, "");
        bool ticked = w.vitalSlot() != before;

        bool material = paid >= (vIn >> 16) && paid >= (vOut >> 16);
        assertEq(material, dIn <= 1 && dOut <= 1, "the construction: one wei either side of each threshold");
        assertEq(ticked, material, "ticks iff material on both sides");
    }

    // ─── Wrapper.quote, Wrapper.quoteCall ───

    /// For every family, direction, amount and aux pair: both quote doors return the live
    /// adapter's answer to exactly (venuePool, aux0, aux1, direction, amount), and zero when
    /// the adapter fails, its code moved, or its family was cleared.
    function testFuzz_WrapperQuoteDoors_AreTheLiveAdaptersAnswerOrZero(
        uint8 fam, bool zf, uint256 amtIn, bytes32 x0, bytes32 x1, uint256 declared, uint8 state
    ) public {
        echo.setAux(x0, x1);
        echo.setDeclaredDepth(declared);
        _accept(fam, address(echo));
        BlazePhoenixGateWrapper w =
            BlazePhoenixGateWrapper(gate.create(address(t0), address(t1), _key(fam, 1), abi.encode(address(venue))));

        (uint256 out, uint256 depth) = w.quote(zf, amtIn);
        assertEq(out, uint256(keccak256(abi.encode("quote", address(venue), x0, x1, zf, amtIn))), "quote: every argument");
        assertEq(depth, declared, "quote: the adapter's depth");
        assertEq(
            w.quoteCall(zf, amtIn),
            uint256(keccak256(abi.encode("quoteCall", address(venue), x0, x1, zf, amtIn))),
            "quoteCall: every argument"
        );

        state = state % 3;
        if (state == 0) echo.setSour(true);
        else if (state == 1) vm.etch(address(echo), abi.encodePacked(address(echo).code, bytes1(0x00)));
        else gate.clearAdapter(fam);
        (out, depth) = w.quote(zf, amtIn);
        assertTrue(out == 0 && depth == 0, "quote: zero without a live, answering adapter");
        assertEq(w.quoteCall(zf, amtIn), 0, "quoteCall: zero without a live, answering adapter");
    }
}

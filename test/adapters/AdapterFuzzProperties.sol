// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {AdapterHarness} from "./AdapterHarness.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {BlazePhoenixGate, BlazePhoenixGateWrapper, IExtAdapter} from "../../src/BlazePhoenixGate.sol";

/// The doors of every Gate adapter (resolve, exec, quote, quoteCall), fuzzed as identities that
/// hold for each adapter alone. One suite, eight instantiations (AdapterFuzzProperties.t.sol):
/// what differs between venues enters only through the hooks below, never through a branch on
/// the family. Each property has a registered mutant in .github/scripts/mutants.py ([ADP-..]).
///   F1 exec runs only for a wrapper created by THIS Gate          AdapterE(1) otherwise
///   F2 exec through the real wrapper delivers what quoteCall priced, to the recipient, and
///      leaves no token and no allowance behind
///   F3 quote != 0 implies quoteCall == quote; the venuePool argument is read or not, as pinned
///   F4 depth18 does not depend on amtIn and is the reported short side (reference below)
///   F5 resolve returns the venue only for the pair and hint the venue lists; refusals pinned
/// F6 (venue callbacks) lives in the concrete contracts: the selectors are adapter-specific.
abstract contract AdapterFuzzProperties is AdapterHarness {
    address internal constant RCPT = address(0xFEED5);

    /// The adapter under test, its wrapper on this Gate, and a wrapper of ANOTHER Gate on the
    /// same adapter, pair and hint.
    address internal pa;
    address internal pw;
    address internal pw2;
    BlazePhoenixGate internal gate2;

    // ─── hooks ───

    function _family() internal pure virtual returns (uint8);
    function _hint() internal view virtual returns (bytes memory);
    /// Who would be approved in PULL custody (the venue pool, or the Vault).
    function _spender() internal view virtual returns (address);
    /// The amounts the seeded venue fills, both ways.
    function _amtMin() internal view virtual returns (uint256) { return 1e6; }
    function _amtMax() internal view virtual returns (uint256);
    /// True when `quote` prices on-chain (out may be non-zero); false: out is always 0.
    function _viewQuotes() internal pure virtual returns (bool);
    /// What `quote` does with a codeless venuePool argument: 0 ignores it (the wrapper's own
    /// answer), 1 reads it and the call fails with no data, 2 reads it and answers (0, 0).
    function _foreignVenue() internal pure virtual returns (uint8);
    /// The independent reference of depth18, from the venue's own reported numbers; has = false
    /// when the adapter declares another formula (then only amtIn-independence is asserted).
    function _refDepth18() internal view virtual returns (bool has, uint256 d);
    /// A well-formed 32-byte hint for this adapter built from `seed`, and the code it is refused
    /// with when the venue lists no pool under it.
    function _hintFor(uint256 seed) internal view virtual returns (bytes memory hint, uint8 code);
    /// The tokens the venue's record of the pool lists.
    function _poolTokens() internal view virtual returns (address[] memory);
    /// Two distinct listed tokens (a, b): accepted, or refused with `code`.
    function _pairOutcome(address a, address b) internal view virtual returns (bool ok, uint8 code);
    /// The code for a pair with a token the pool does not list (or the same token twice).
    function _foreignPairCode() internal pure virtual returns (uint8);

    /// Called at the end of each concrete setUp.
    function _fuzzSetUp(address adapter, address wrapper) internal {
        (pa, pw) = (adapter, wrapper);
        gate2 = new BlazePhoenixGate(address(this));
        gate2.proposeAdapter(_family(), adapter);
        vm.warp(block.timestamp + gate2.ADAPTER_DELAY());
        gate2.acceptAdapter(_family());
        pw2 = gate2.create(address(t0), address(t1), BlazePhoenixGateWrapper(wrapper).fee(), _hint());
        assertTrue(!gate.isWrapper(pw2) && gate2.isWrapper(pw2), "pw2 is the other Gate's wrapper");
    }

    function _leg() internal view returns (address vp, bytes32 a0, bytes32 a1) {
        BlazePhoenixGateWrapper x = BlazePhoenixGateWrapper(pw);
        (vp, a0, a1) = (x.venuePool(), x.aux0(), x.aux1());
    }

    /// Independent of the Core: the shorter of two holdings, each scaled to 18 decimals.
    function _short18(uint256 x, uint8 dx, uint256 y, uint8 dy) internal pure returns (uint256) {
        uint256 nx = dx <= 18 ? x * 10 ** (18 - dx) : x / 10 ** (dx - 18);
        uint256 ny = dy <= 18 ? y * 10 ** (18 - dy) : y / 10 ** (dy - 18);
        return nx < ny ? nx : ny;
    }

    function _inList(address[] memory l, address t) internal pure returns (bool) {
        for (uint256 k; k < l.length; ++k) if (l[k] == t) return true;
        return false;
    }

    // ─── F1 WHO: exec only from a wrapper this Gate created ───

    function testFuzz_AdpProp_F1_ExecOnlyFromThisGatesWrapper(address c, uint8 pick, uint256 amt, bool z) public {
        address caller = [c, address(gate), pa, address(this), pw2, address(gate2)][pick % 6];
        vm.assume(!gate.isWrapper(caller) && caller != address(vm));
        (address vp, bytes32 a0, bytes32 a1) = _leg();
        amt = bound(amt, 1, _amtMax());
        // Something to steal, were the door open.
        t0.mint(pa, amt);
        t1.mint(pa, amt);
        uint256 r0 = t0.balanceOf(RCPT);
        uint256 r1 = t1.balanceOf(RCPT);
        vm.expectRevert(_aerr(1));
        vm.prank(caller);
        IExtAdapter(pa).exec(vp, a0, a1, z, amt, RCPT);
        assertEq(t0.balanceOf(pa), amt, "adapter t0 untouched");
        assertEq(t1.balanceOf(pa), amt, "adapter t1 untouched");
        assertEq(t0.balanceOf(RCPT) + t1.balanceOf(RCPT), r0 + r1, "recipient untouched");
    }

    // ─── F2 DELIVERS: exec through the real wrapper ───

    function testFuzz_AdpProp_F2_ExecDeliversTheQuoteCall(uint256 amt, bool z) public {
        amt = bound(amt, _amtMin(), _amtMax());
        (address vp, bytes32 a0, bytes32 a1) = _leg();
        (MockERC20 tIn, MockERC20 tOut) = z ? (t0, t1) : (t1, t0);
        BlazePhoenixGateWrapper x = BlazePhoenixGateWrapper(pw);

        // amtIn 0 is refused by the wrapper before the adapter runs.
        vm.expectRevert(_gerr(12));
        x.swap(RCPT, z, 0, 0, "");

        vm.prank(pw, address(0));
        (uint256 q, ) = IExtAdapter(pa).quote(vp, a0, a1, z, amt);
        uint256 snap = vm.snapshotState();
        vm.prank(pw, address(0));
        uint256 qc = IExtAdapter(pa).quoteCall(vp, a0, a1, z, amt);
        vm.revertToState(snap);

        uint256[4] memory held = [t0.balanceOf(pa), t1.balanceOf(pa), t0.balanceOf(pw), t1.balanceOf(pw)];
        uint256 before = tOut.balanceOf(RCPT);
        tIn.mint(address(this), amt);
        (int256 d0, int256 d1) = x.swap(RCPT, z, int256(amt), 0, "");
        uint256 out = uint256(-(z ? d1 : d0));
        assertEq(z ? d0 : d1, int256(amt), "the input side is amtIn");

        assertEq(tOut.balanceOf(RCPT) - before, out, "wrapper's answer = recipient's delta");
        assertGt(out, 0, "the venue pays");
        assertEq(out, qc, "delivered = quoteCall of the same state");
        if (q != 0) assertEq(out, q, "delivered = the view quote");
        assertLe(t0.balanceOf(pa), held[0], "adapter t0");
        assertLe(t1.balanceOf(pa), held[1], "adapter t1");
        assertEq(t0.balanceOf(pw), held[2], "wrapper t0");
        assertEq(t1.balanceOf(pw), held[3], "wrapper t1");
        assertEq(t0.allowance(pa, _spender()), 0, "allowance t0");
        assertEq(t1.allowance(pa, _spender()), 0, "allowance t1");
    }

    // ─── F3 QUOTE RULE: quote != 0 => quoteCall == quote; view-less venues answer 0 ───

    function testFuzz_AdpProp_F3_QuoteRule(uint256 amt, bool z) public {
        (address vp, bytes32 a0, bytes32 a1) = _leg();
        uint256[4] memory amts = [amt, 0, 1, _amtMax()];
        uint256 priced;
        for (uint256 k; k < 4; ++k) {
            vm.prank(pw, address(0));
            (uint256 q, ) = IExtAdapter(pa).quote(vp, a0, a1, z, amts[k]);
            if (!_viewQuotes()) {
                assertEq(q, 0, "a venue without a view quote answers 0");
                continue;
            }
            if (q == 0) continue;
            ++priced;
            vm.prank(pw, address(0));
            uint256 qc = IExtAdapter(pa).quoteCall(vp, a0, a1, z, amts[k]);
            assertEq(qc, q, "IExtAdapter rule: quoteCall = quote when quote != 0");
        }
        if (_viewQuotes()) assertGt(priced, 0, "anti-vacuity: amtMax is priced");
    }

    /// A venuePool other than the wrapper's: ignored, or read (a codeless one fails the call, or
    /// prices nothing), as each adapter is written (`_foreignVenue`).
    function testFuzz_AdpProp_F3_QuoteOfAForeignVenue(address f, uint256 amt, bool z) public {
        (address vp, bytes32 a0, bytes32 a1) = _leg();
        vm.assume(f.code.length == 0 && uint160(f) > 0x1000 && f != vp);
        amt = bound(amt, 0, _amtMax());
        vm.prank(pw, address(0));
        (uint256 q, uint256 d) = IExtAdapter(pa).quote(vp, a0, a1, z, amt);
        vm.prank(pw, address(0));
        (bool ok, bytes memory r) = pa.staticcall(abi.encodeCall(IExtAdapter.quote, (f, a0, a1, z, amt)));
        uint8 mode = _foreignVenue();
        if (mode == 1) {
            assertFalse(ok, "a codeless venue is read and fails");
            assertEq(r.length, 0, "with no revert data");
        } else if (mode == 2) {
            assertTrue(ok, "a codeless venue is read and answers");
            assertEq(r, abi.encode(uint256(0), uint256(0)), "nothing priced, no depth");
        } else {
            assertTrue(ok, "the venuePool argument is not read");
            (uint256 q2, uint256 d2) = abi.decode(r, (uint256, uint256));
            assertEq(q2, q, "same out");
            assertEq(d2, d, "same depth");
        }
    }

    // ─── F4 DEPTH: not a function of amtIn; the reported short side ───

    function testFuzz_AdpProp_F4_DepthIgnoresAmtIn(uint256 amt, uint256 pre, bool zp, bool z) public {
        pre = bound(pre, 0, _amtMax());
        if (pre >= _amtMin()) {
            // Unbalance the venue first: a depth that swaps sides or takes the max is seen.
            (MockERC20 tIn, ) = zp ? (t0, t1) : (t1, t0);
            tIn.mint(address(this), pre);
            BlazePhoenixGateWrapper(pw).swap(address(this), zp, int256(pre), 0, "");
        }
        (address vp, bytes32 a0, bytes32 a1) = _leg();
        vm.prank(pw, address(0));
        (, uint256 dz) = IExtAdapter(pa).quote(vp, a0, a1, z, 0);
        vm.prank(pw, address(0));
        (, uint256 d) = IExtAdapter(pa).quote(vp, a0, a1, z, amt);
        vm.prank(pw, address(0));
        (, uint256 dx) = IExtAdapter(pa).quote(vp, a0, a1, !z, type(uint256).max);
        assertGt(dz, 0, "anti-vacuity: the seeded venue declares a depth");
        assertEq(d, dz, "depth18(amtIn) = depth18(0)");
        assertEq(dx, dz, "nor the direction, nor uint256 max");
        (bool has, uint256 ref) = _refDepth18();
        if (has) assertEq(dz, ref, "the venue's reported short side, in 18 decimals");
    }

    // ─── F5 RESOLVE ───

    function testFuzz_AdpProp_F5_ResolveHintLength(bytes calldata hint, address a, address b) public {
        vm.assume(hint.length != 32);
        vm.expectRevert(_aerr(8));
        IExtAdapter(pa).resolve(a, b, 0, hint);
    }

    function testFuzz_AdpProp_F5_ResolveUnlistedHint(uint256 seed) public {
        (bytes memory hint, uint8 code) = _hintFor(seed);
        assertEq(hint.length, 32);
        vm.assume(keccak256(hint) != keccak256(_hint()));
        address a = address(t0);
        address b = address(t1);
        vm.expectRevert(_aerr(code));
        IExtAdapter(pa).resolve(a, b, 0, hint);
    }

    function testFuzz_AdpProp_F5_ResolvePairs(uint8 ia, uint8 ib, address r) public {
        address[] memory l = _poolTokens();
        address[] memory cand = new address[](l.length + 1);
        for (uint256 k; k < l.length; ++k) cand[k] = l[k];
        cand[l.length] = r;
        address a = cand[ia % cand.length];
        address b = cand[ib % cand.length];
        bytes memory hint = _hint();
        (address vp, bytes32 a0, bytes32 a1) = _leg();
        bool listed = a != b && _inList(l, a) && _inList(l, b);
        (bool ok, uint8 code) = listed ? _pairOutcome(a, b) : (false, _foreignPairCode());
        if (!ok) {
            vm.expectRevert(_aerr(code));
            IExtAdapter(pa).resolve(a, b, 0, hint);
            return;
        }
        (address v, bytes32 x0, bytes32 x1) = IExtAdapter(pa).resolve(a, b, 0, hint);
        assertEq(v, vp, "the venue's own pool");
        if (a == address(t0) && b == address(t1)) {
            assertEq(x0, a0, "aux0 as at create");
            assertEq(x1, a1, "aux1 as at create");
        }
    }
}

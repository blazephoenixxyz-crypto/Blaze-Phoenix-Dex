// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {AdapterFuzzProperties} from "./AdapterFuzzProperties.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {BlazePhoenixCore as BPC} from "../../src/BlazePhoenixCore.sol";
import {BlazePhoenixGateWrapper, IExtAdapter} from "../../src/BlazePhoenixGate.sol";
import {BlazePhoenixAdapterAlgebraIntegral} from "../../src/adapters/BlazePhoenixAdapterAlgebraIntegral.sol";
import {BlazePhoenixAdapterBalancerV2} from "../../src/adapters/BlazePhoenixAdapterBalancerV2.sol";
import {BlazePhoenixAdapterBalancerV3, IBalancerV3Vault} from "../../src/adapters/BlazePhoenixAdapterBalancerV3.sol";
import {BlazePhoenixAdapterCurveNG} from "../../src/adapters/BlazePhoenixAdapterCurveNG.sol";
import {BlazePhoenixAdapterCurveCryptoNG} from "../../src/adapters/BlazePhoenixAdapterCurveCryptoNG.sol";
import {BlazePhoenixAdapterInfinityCL, IInfinityCLPoolManager} from "../../src/adapters/BlazePhoenixAdapterInfinityCL.sol";
import {BlazePhoenixAdapterInfinityBin} from "../../src/adapters/BlazePhoenixAdapterInfinityBin.sol";
import {BlazePhoenixAdapterLB} from "../../src/adapters/BlazePhoenixAdapterLB.sol";
import {MockAlgebraFactory, MockAlgebraVenue, MockAlgebraPlugin} from "./mocks/MockAlgebraIntegral.sol";
import {MockBalancerFactory, MockBalancerV2Vault} from "./mocks/MockBalancerV2.sol";
import {MockBalancerV3Vault} from "./mocks/MockBalancerV3.sol";
import {MockCurveNGFactory, MockCurveNGPool} from "./mocks/MockCurveNG.sol";
import {MockCurveCryptoNGFactory, MockCurveCryptoNGPool} from "./mocks/MockCurveCryptoNG.sol";
import {MockInfVault, MockInfCLPoolManager, MockInfBinPoolManager} from "./mocks/MockInfinity.sol";
import {MockLBFactory, MockLBPair} from "./mocks/MockLB.sol";

/// Two tokens, sorted.
function _twoU(uint256 a, uint256 b) pure returns (uint256[] memory r) {
    r = new uint256[](2);
    r[0] = a;
    r[1] = b;
}

function _two(address a, address b) pure returns (address[] memory r) {
    r = new address[](2);
    (r[0], r[1]) = (a, b);
}

// ═══ Algebra Integral (PULL by callback) ═══

contract AdapterFuzzAlgebraIntegral is AdapterFuzzProperties {
    address internal constant CUSTOM = address(0xB1AC4);
    MockAlgebraFactory internal factory;
    MockAlgebraVenue internal venue;
    BlazePhoenixAdapterAlgebraIntegral internal adapter;

    function setUp() public {
        _tokens();
        factory = new MockAlgebraFactory();
        venue = factory.createCustomVenue(CUSTOM, address(t0), address(t1), address(new MockAlgebraPlugin()));
        venue.initialize(uint160(BPC.Q96), 0);
        venue.mintRange(-200, 200, 1e21);
        venue.mintRange(-96, 96, 1e21);
        venue.mintRange(-40, 40, 1e21);
        t0.mint(address(venue), 1_000e18);
        t1.mint(address(venue), 2_000e18);
        venue.sync();
        adapter = new BlazePhoenixAdapterAlgebraIntegral(
            address(gate), address(factory), address(factory.deployer()), keccak256(type(MockAlgebraVenue).creationCode)
        );
        _accept(_family(), address(adapter));
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 1; }
    function _hint() internal pure override returns (bytes memory) { return abi.encode(CUSTOM); }
    function _spender() internal view override returns (address) { return address(venue); }
    function _amtMax() internal pure override returns (uint256) { return 15e18; }
    function _viewQuotes() internal pure override returns (bool) { return true; }
    function _foreignVenue() internal pure override returns (uint8) { return 1; }
    function _refDepth18() internal view override returns (bool, uint256) {
        (uint128 r0, uint128 r1) = venue.getReserves();
        return (true, _short18(r0, 18, r1, 18));
    }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(seed), seed == 0 || seed > type(uint160).max ? 8 : 2);
    }
    function _poolTokens() internal view override returns (address[] memory) { return _two(address(t0), address(t1)); }
    /// The CREATE2 salt is (deployer, t0, t1): the reversed pair is not the record.
    function _pairOutcome(address a, address) internal view override returns (bool, uint8) {
        return a == address(t0) ? (true, 0) : (false, 2);
    }
    function _foreignPairCode() internal pure override returns (uint8) { return 2; }

    /// F6: outside an exec no caller is paid - not the venue, not address(0) (the transient
    /// venue's empty value), not anyone else - whatever the ask. Outside an exec the ceiling of an
    /// ask is 0, so the one ask the ceiling lets through is the ask of nothing: every sign of both
    /// deltas is asked at its edges (0, +-1, the two ends of int256) from every caller, not sampled.
    function testFuzz_AdpProp_F6_AI_AlgebraCallbackWho(address c, int256 d0, int256 d1) public {
        t0.mint(address(adapter), 1e18);
        t1.mint(address(adapter), 1e18);
        address[3] memory callers = [c, address(venue), address(0)];
        int256[6] memory e0 = [d0, 0, 1, -1, type(int256).min, type(int256).max];
        int256[6] memory e1 = [d1, 0, 1, -1, type(int256).min, type(int256).max];
        for (uint256 k; k < 108; ++k) {
            vm.expectRevert(_aerr(6));
            vm.prank(callers[k % 3]);
            adapter.algebraSwapCallback(e0[(k / 3) % 6], e1[k / 18], "");
        }
        assertEq(t0.balanceOf(address(adapter)) + t1.balanceOf(address(adapter)), 2e18, "nothing paid");
    }
}

// ═══ Balancer V2 (PULL by approval) ═══

contract AdapterFuzzBalancerV2 is AdapterFuzzProperties {
    bytes32 internal constant PID = keccak256("pool-1");
    MockBalancerV2Vault internal vault;
    BlazePhoenixAdapterBalancerV2 internal adapter;

    function setUp() public {
        _tokens();
        vault = new MockBalancerV2Vault();
        MockBalancerFactory f0 = new MockBalancerFactory();
        t0.mint(address(vault), 1_000_000e18);
        t1.mint(address(vault), 1_000_000e18);
        vault.registerPool(PID, address(0xB001), _two(address(t0), address(t1)));
        f0.add(address(0xB001));
        adapter = new BlazePhoenixAdapterBalancerV2(address(gate), address(vault), [address(f0), address(0), address(0), address(0)]);
        _accept(_family(), address(adapter));
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 2; }
    function _hint() internal pure override returns (bytes memory) { return abi.encode(PID); }
    function _spender() internal view override returns (address) { return address(vault); }
    function _amtMax() internal pure override returns (uint256) { return 1e23; }
    function _viewQuotes() internal pure override returns (bool) { return false; }
    function _foreignVenue() internal pure override returns (uint8) { return 0; }
    function _refDepth18() internal view override returns (bool, uint256) {
        (, uint256[] memory b, ) = vault.getPoolTokens(PID);
        return (true, _short18(b[0], 18, b[1], 18));
    }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(bytes32(seed)), 2);
    }
    function _poolTokens() internal view override returns (address[] memory) { return _two(address(t0), address(t1)); }
    function _pairOutcome(address, address) internal pure override returns (bool, uint8) { return (true, 0); }
    function _foreignPairCode() internal pure override returns (uint8) { return 3; }
}

// ═══ Balancer V3 (SETTLE in onUnlock) ═══

contract AdapterFuzzBalancerV3 is AdapterFuzzProperties {
    address internal constant POOL = address(0xB301);
    MockBalancerV3Vault internal vault;
    BlazePhoenixAdapterBalancerV3 internal adapter;

    function setUp() public {
        _tokens();
        vault = new MockBalancerV3Vault();
        MockBalancerFactory f0 = new MockBalancerFactory();
        t0.mint(address(vault), 1_000_000e18);
        t1.mint(address(vault), 1_000_000e18);
        IBalancerV3Vault.HooksConfig memory h;
        vault.registerPool(POOL, _two(address(t1), address(t0)), h);
        f0.add(POOL);
        vault.setPoolBalances(POOL, _twoU(700e18, 400e18)); // the pool's raw balances, registered (t1, t0)
        adapter = new BlazePhoenixAdapterBalancerV3(address(gate), address(vault), [address(f0), address(0)], [bytes32(0), bytes32(0)]);
        _accept(_family(), address(adapter));
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 3; }
    function _hint() internal pure override returns (bytes memory) { return abi.encode(POOL); }
    function _spender() internal view override returns (address) { return address(vault); }
    function _amtMax() internal pure override returns (uint256) { return 1e23; }
    function _viewQuotes() internal pure override returns (bool) { return false; }
    function _foreignVenue() internal pure override returns (uint8) { return 0; }
    function _refDepth18() internal view override returns (bool, uint256) {
        (, , uint256[] memory raw, ) = IBalancerV3Vault(address(vault)).getPoolTokenInfo(POOL);
        return (true, _short18(raw[0], 18, raw[1], 18));
    }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(address(uint160(seed))), 2);
    }
    function _poolTokens() internal view override returns (address[] memory) { return _two(address(t1), address(t0)); }
    function _pairOutcome(address, address) internal pure override returns (bool, uint8) { return (true, 0); }
    function _foreignPairCode() internal pure override returns (uint8) { return 3; }

    /// F6: onUnlock only from the Vault AND inside this adapter's own exec. `fromVault` is the
    /// Vault calling back out of turn (the mock's poke).
    function testFuzz_AdpProp_F6_BalV3_OnUnlockWho(address c, bool fromVault, uint256 amt) public {
        vm.assume(c != address(vault));
        amt = bound(amt, 1, 1e23);
        t0.mint(address(adapter), amt);
        if (fromVault) {
            bytes memory cd = abi.encodeCall(adapter.onUnlock, (POOL, address(t0), address(t1), amt, c));
            vm.expectRevert(_aerr(6));
            vault.poke(address(adapter), cd);
        } else {
            vm.expectRevert(_aerr(6));
            vm.prank(c);
            adapter.onUnlock(POOL, address(t0), address(t1), amt, c);
        }
        assertEq(t0.balanceOf(address(adapter)), amt, "nothing paid");
    }

    /// F6: onQuote refuses every caller but the Vault. PINNED: the check has no in-exec half, so
    /// the Vault itself outside a quote passes the adapter and is stopped by the Vault's own swap
    /// (the mock's "VaultIsNotUnlocked"); no token of the adapter moves.
    function testFuzz_AdpProp_F6_BalV3_OnQuoteWho(address c, uint256 amt, bool z) public {
        vm.assume(c != address(vault));
        amt = bound(amt, 1e6, 1e23);
        (address a, address b) = z ? (address(t0), address(t1)) : (address(t1), address(t0));
        t0.mint(address(adapter), amt);
        vm.expectRevert(_aerr(6));
        vm.prank(c);
        adapter.onQuote(POOL, a, b, amt);
        vm.expectRevert(bytes("VaultIsNotUnlocked"));
        vm.prank(address(vault));
        adapter.onQuote(POOL, a, b, amt);
        assertEq(t0.balanceOf(address(adapter)), amt, "nothing moved");
    }
}

/// The venues that are PAID FIRST AND TOLD THE AMOUNT AFTERWARDS (Curve's exchange_received): the
/// venue swaps what it measures and reads the adapter's figure only as a floor of it, so F2's
/// "delivered = quoteCall" cannot see a figure below amtIn. The floor's own edge sees it:
/// told == amtIn  <=>  a venue holding one wei less than amtIn refuses.
/// Every other family has no such figure: its venue either measures alone (LB), asks for the
/// input itself (Algebra, Balancer V2) or prices the figure it is given (Balancer V3, Infinity),
/// and there F2 sees a wrong figure as a wrong delivery.
abstract contract AdapterFuzzToldInput is AdapterFuzzProperties {
    /// The venue's own refusal of a holding short of the figure it was told.
    function _shortError() internal pure virtual returns (bytes memory);

    /// F2 TOLD = PAID: for every amtIn and both directions, a venue short of amtIn by any amount
    /// (1 wei, the edge, and a fuzzed one up to all of it) refuses the exec; one wei over, the
    /// surplus is the venue's and the recipient gets no less than the quoteCall.
    function testFuzz_AdpProp_F2_VenueIsToldExactlyAmtIn(uint256 amt, bool z, uint256 by) public {
        amt = bound(amt, _amtMin(), _amtMax());
        (address vp, bytes32 a0, bytes32 a1) = _leg();
        (MockERC20 tIn, MockERC20 tOut) = z ? (t0, t1) : (t1, t0);
        BlazePhoenixGateWrapper x = BlazePhoenixGateWrapper(pw);
        uint256 snap = vm.snapshotState();
        vm.prank(pw, address(0));
        uint256 qc = IExtAdapter(pa).quoteCall(vp, a0, a1, z, amt);
        vm.revertToState(snap);
        tIn.mint(address(this), amt);

        uint256[2] memory shorts = [uint256(1), bound(by, 1, amt)];
        for (uint256 k; k < 2; ++k) {
            snap = vm.snapshotState();
            vm.prank(vp);
            tIn.transfer(address(0xDEAD), shorts[k]); // the venue now holds less than its own book
            vm.expectRevert(_shortError());
            x.swap(RCPT, z, int256(amt), 0, "");
            vm.revertToState(snap);
        }

        tIn.mint(vp, 1);
        uint256 before = tOut.balanceOf(RCPT);
        x.swap(RCPT, z, int256(amt), 0, "");
        assertGe(tOut.balanceOf(RCPT) - before, qc, "one wei over: no less than the quoteCall");
    }
}

// ═══ Curve StableSwap-NG (PUSH) ═══

contract AdapterFuzzCurveNG is AdapterFuzzToldInput {
    MockCurveNGFactory internal factory;
    MockCurveNGPool internal pool;
    MockERC20 internal other;
    BlazePhoenixAdapterCurveNG internal adapter;

    function setUp() public {
        _tokens();
        other = new MockERC20("O", "O");
        factory = new MockCurveNGFactory();
        address[] memory coins = new address[](3);
        (coins[0], coins[1], coins[2]) = (address(t1), address(other), address(t0));
        uint256[] memory rate = new uint256[](3);
        (rate[0], rate[1], rate[2]) = (1e18, 1e18, 2e18); // token0 worth 2: an index mix-up is seen
        pool = new MockCurveNGPool(coins, rate);
        for (uint256 k; k < 3; ++k) MockERC20(coins[k]).mint(address(pool), 1_000_000e18);
        pool.sync();
        factory.register(address(pool), coins, new uint8[](3), false);
        adapter = new BlazePhoenixAdapterCurveNG(address(gate), address(factory));
        _accept(_family(), address(adapter));
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 2; }
    function _hint() internal view override returns (bytes memory) { return abi.encode(address(pool)); }
    function _spender() internal view override returns (address) { return address(pool); }
    function _amtMax() internal pure override returns (uint256) { return 1e23; }
    function _viewQuotes() internal pure override returns (bool) { return true; }
    function _foreignVenue() internal pure override returns (uint8) { return 1; }
    function _refDepth18() internal view override returns (bool, uint256) {
        return (true, _short18(pool.balances(2), 18, pool.balances(0), 18));
    }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(address(uint160(seed))), 2);
    }
    function _poolTokens() internal view override returns (address[] memory l) {
        l = new address[](3);
        (l[0], l[1], l[2]) = (address(t1), address(other), address(t0));
    }
    function _pairOutcome(address, address) internal pure override returns (bool, uint8) { return (true, 0); }
    function _foreignPairCode() internal pure override returns (uint8) { return 3; }
    function _shortError() internal pure override returns (bytes memory) { return abi.encodeWithSignature("Error(string)", "dx"); }
}

// ═══ Curve Twocrypto-NG (PUSH) ═══

contract AdapterFuzzCurveCryptoNG is AdapterFuzzToldInput {
    MockCurveCryptoNGFactory internal factory;
    MockCurveCryptoNGPool internal pool;
    BlazePhoenixAdapterCurveCryptoNG internal adapter;

    function setUp() public {
        _tokens();
        factory = new MockCurveCryptoNGFactory(2);
        address[] memory coins = _two(address(t1), address(t0));
        uint256[] memory rate = new uint256[](2);
        (rate[0], rate[1]) = (1e18, 2e18);
        pool = new MockCurveCryptoNGPool(coins, rate);
        t0.mint(address(pool), 1_000_000e18);
        t1.mint(address(pool), 1_000_000e18);
        pool.sync();
        factory.register(address(pool), coins);
        adapter = new BlazePhoenixAdapterCurveCryptoNG(address(gate), address(factory));
        _accept(_family(), address(adapter));
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 4; }
    function _hint() internal view override returns (bytes memory) { return abi.encode(address(pool)); }
    function _spender() internal view override returns (address) { return address(pool); }
    function _amtMax() internal pure override returns (uint256) { return 1e23; }
    function _viewQuotes() internal pure override returns (bool) { return true; }
    function _foreignVenue() internal pure override returns (uint8) { return 1; }
    function _refDepth18() internal view override returns (bool, uint256) {
        return (true, _short18(pool.balances(1), 18, pool.balances(0), 18));
    }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(address(uint160(seed))), 2);
    }
    function _poolTokens() internal view override returns (address[] memory) { return _two(address(t1), address(t0)); }
    function _pairOutcome(address, address) internal pure override returns (bool, uint8) { return (true, 0); }
    function _foreignPairCode() internal pure override returns (uint8) { return 3; }
    function _shortError() internal pure override returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", "user didn't give us coins");
    }
}

// ═══ PancakeSwap Infinity CL (SETTLE in lockAcquired) ═══

contract AdapterFuzzInfinityCL is AdapterFuzzProperties {
    MockInfVault internal vault;
    MockInfCLPoolManager internal cl;
    BlazePhoenixAdapterInfinityCL internal adapter;
    bytes32 internal id;

    function setUp() public {
        _tokens();
        vault = new MockInfVault();
        cl = new MockInfCLPoolManager(address(vault));
        vault.registerApp(address(cl));
        t0.mint(address(vault), 1e24);
        t1.mint(address(vault), 1e24);
        adapter = new BlazePhoenixAdapterInfinityCL(address(gate), address(cl), [address(0), address(0), address(0)]);
        _accept(_family(), address(adapter));
        id = cl.initialize(
            IInfinityCLPoolManager.PoolKey(address(t0), address(t1), address(0), address(cl), 2500, bytes32(uint256(50) << 16)),
            uint160(2 ** 96), 1000e18
        );
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 6; }
    function _hint() internal view override returns (bytes memory) { return abi.encode(id); }
    function _spender() internal view override returns (address) { return address(vault); }
    function _amtMax() internal pure override returns (uint256) { return 1e23; }
    function _viewQuotes() internal pure override returns (bool) { return false; }
    function _foreignVenue() internal pure override returns (uint8) { return 0; }
    /// depth18 is BPC.depthFromL18 of the pool's L at its price, not a short side of holdings:
    /// only the amtIn-independence is asserted here.
    function _refDepth18() internal pure override returns (bool, uint256) { return (false, 0); }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(bytes32(seed)), 2);
    }
    function _poolTokens() internal view override returns (address[] memory) { return _two(address(t0), address(t1)); }
    function _pairOutcome(address a, address) internal view override returns (bool, uint8) {
        return a == address(t0) ? (true, 0) : (false, 3);
    }
    function _foreignPairCode() internal pure override returns (uint8) { return 3; }

    /// F6: lockAcquired only from the Vault inside this adapter's own exec or quoteCall.
    function testFuzz_AdpProp_F6_InfCL_LockAcquiredWho(address c, bool fromVault, bytes calldata data) public {
        vm.assume(c != address(vault));
        t0.mint(address(adapter), 1e18);
        if (fromVault) {
            bytes memory cd = abi.encodeCall(adapter.lockAcquired, (data));
            vm.expectRevert(_aerr(6));
            vault.poke(address(adapter), cd);
        } else {
            vm.expectRevert(_aerr(6));
            vm.prank(c);
            adapter.lockAcquired(data);
        }
        assertEq(t0.balanceOf(address(adapter)), 1e18, "nothing paid");
    }
}

// ═══ PancakeSwap Infinity Bin (SETTLE in lockAcquired) ═══

contract AdapterFuzzInfinityBin is AdapterFuzzProperties {
    uint24 internal constant ACTIVE = 2 ** 23;
    MockInfVault internal vault;
    MockInfBinPoolManager internal bin;
    BlazePhoenixAdapterInfinityBin internal adapter;
    bytes32 internal id;

    function setUp() public {
        _tokens();
        vault = new MockInfVault();
        bin = new MockInfBinPoolManager(address(vault));
        vault.registerApp(address(bin));
        t0.mint(address(vault), 1e24);
        t1.mint(address(vault), 1e24);
        adapter = new BlazePhoenixAdapterInfinityBin(address(gate), address(bin), [address(0), address(0), address(0)]);
        _accept(_family(), address(adapter));
        id = bin.initialize(
            IInfinityCLPoolManager.PoolKey(address(t0), address(t1), address(0), address(bin), 2500, bytes32(uint256(10) << 16)),
            ACTIVE
        );
        bin.setBin(id, ACTIVE, 600e18, 400e18);
        bin.setBin(id, ACTIVE + 1, 0, 900e18);
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 7; }
    function _hint() internal view override returns (bytes memory) { return abi.encode(id); }
    function _spender() internal view override returns (address) { return address(vault); }
    function _amtMax() internal pure override returns (uint256) { return 1e23; }
    function _viewQuotes() internal pure override returns (bool) { return false; }
    function _foreignVenue() internal pure override returns (uint8) { return 0; }
    /// The active bin's reserves, X = token0.
    function _refDepth18() internal view override returns (bool, uint256) {
        (uint24 active, , ) = bin.getSlot0(id);
        (uint128 rx, uint128 ry, , ) = bin.getBin(id, active);
        return (true, _short18(rx, 18, ry, 18));
    }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(bytes32(seed)), 2);
    }
    function _poolTokens() internal view override returns (address[] memory) { return _two(address(t0), address(t1)); }
    function _pairOutcome(address a, address) internal view override returns (bool, uint8) {
        return a == address(t0) ? (true, 0) : (false, 3);
    }
    function _foreignPairCode() internal pure override returns (uint8) { return 3; }

    /// F6: lockAcquired only from the Vault inside this adapter's own exec or quoteCall.
    function testFuzz_AdpProp_F6_InfBin_LockAcquiredWho(address c, bool fromVault, bytes calldata data) public {
        vm.assume(c != address(vault));
        t0.mint(address(adapter), 1e18);
        if (fromVault) {
            bytes memory cd = abi.encodeCall(adapter.lockAcquired, (data));
            vm.expectRevert(_aerr(6));
            vault.poke(address(adapter), cd);
        } else {
            vm.expectRevert(_aerr(6));
            vm.prank(c);
            adapter.lockAcquired(data);
        }
        assertEq(t0.balanceOf(address(adapter)), 1e18, "nothing paid");
    }
}

// ═══ Liquidity Book (PUSH) ═══

contract AdapterFuzzLB is AdapterFuzzProperties {
    uint16 internal constant BS = 10;
    MockLBFactory internal factory;
    MockLBPair internal pair;
    BlazePhoenixAdapterLB internal adapter;

    function setUp() public {
        _tokens();
        factory = new MockLBFactory();
        pair = new MockLBPair(address(t1), address(t0)); // X = token1
        t1.mint(address(pair), 1_000e18);
        t0.mint(address(pair), 3_000e18);
        pair.sync();
        factory.register(pair, BS);
        adapter = new BlazePhoenixAdapterLB(address(gate), address(factory));
        _accept(_family(), address(adapter));
        _fuzzSetUp(address(adapter), gate.create(address(t0), address(t1), uint24(_family()) << 16 | 1, _hint()));
    }

    function _family() internal pure override returns (uint8) { return 1; }
    function _hint() internal pure override returns (bytes memory) { return abi.encode(uint256(BS)); }
    function _spender() internal view override returns (address) { return address(pair); }
    function _amtMax() internal pure override returns (uint256) { return 1_000e18; }
    function _viewQuotes() internal pure override returns (bool) { return true; }
    // The seeded leg is HOOKED: a codeless pair's hooks cannot be read, so `_hooksOk` is false and nothing is priced.
    function _foreignVenue() internal pure override returns (uint8) { return 2; }
    function _refDepth18() internal view override returns (bool, uint256) {
        (uint128 rx, uint128 ry) = pair.getReserves();
        return (true, _short18(rx, 18, ry, 18));
    }
    function _hintFor(uint256 seed) internal pure override returns (bytes memory, uint8) {
        return (abi.encode(seed), seed == 0 || seed > type(uint16).max ? 8 : 2);
    }
    function _poolTokens() internal view override returns (address[] memory) { return _two(address(t1), address(t0)); }
    function _pairOutcome(address, address) internal pure override returns (bool, uint8) { return (true, 0); }
    function _foreignPairCode() internal pure override returns (uint8) { return 2; }
}

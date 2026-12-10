// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// =============================================================================
//  R1, THE EXACT DOOR PRICES ONLY WHAT THE ROUTER SETTLES.
//  Red on 916bef6 (the tree before the fix): test_R1_Census_... refused 42 of 85 priced routes.
//
//  IDENTITY. For every route r of valid shape (a chain of hops, one to three legs a hop, every
//  leg a wired pool of the hop's pair), every order a in [1, 2^101) and every state s: let
//  (r', e) = Quoter.previewRouteExact(r, a) on s. Then
//        e > 0  =>  Router.swapExactIn(r', a, e) on the SAME s settles and delivers >= e.
//  Nothing moves between the question and the order: a refusal here is one the door could
//  have read. The door reads it with `_settles`, asked of the route it hands back: the Router's
//  measured refusals on the venues' dry-run, the floor the bytes carry (Router._execute,
//  `outCap < effMin`) and a funded pair leg that buys nothing (Router._execPairAmt) included.
//
//  BLIND. One seed draws everything: the hop count, the legs, which of the four tokens are
//  bridges (the fee calendar), both reserves of every pool log-uniform over 109 bits, the
//  order log-uniform over 101 bits, the legs' weights, and every figure a hand-built route
//  can claim (expectedOut, the hops' declared amounts, totalOut, singleOut, singleOutFloor,
//  the impact) among 0, 1, a log-uniform draw and 2^128 - 1. The fuzz seed is the repo's
//  pinned one (foundry.toml); the censuses' draws are keccak256("R1-tally", i) and
//  keccak256("R1c3-tally", i), i < 256, drawn before the guard was written.
//
//  THE PINS. On 916bef6 the door priced 85 and 96 of the draws and the Router settled 43 and
//  50 of them. PIN_A and PIN_B are the hash of (i, e, delivered) over those 43 and 50, taken
//  on 916bef6: the guard zeroes the refused routes and moves no other figure by a wei.
//
//  LIMIT. Reserve pairs only (MockV2Pair): no concentrated book, no V4, no hook, no adapter,
//  no taxed token. A green here does not close R1 for those families.
// =============================================================================

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixRouter} from "../src/BlazePhoenixRouter.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixQuoter} from "../src/BlazePhoenixQuoter.sol";
import {BlazePhoenixCore as BPC, Route, Hop, Leg} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV2Pair} from "./mocks/MockV2Pair.sol";
import {Origin} from "./mocks/MockOriginFactory.sol";

contract R1TheExactDoorAsksTheRouterTest is Test {
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    BlazePhoenixQuoter quoter;
    BlazePhoenixRouter router;
    address user = address(0x5E4);

    MockERC20[4] T;
    MockV2Pair[3][3] P; // [hop][leg]

    // Taken on 916bef6, where the Router settled 43 of the 85 and 50 of the 96 priced draws.
    bytes32 constant PIN_A = 0x94d63dc1ed4f33a74564f5ace8bc3de2878d575da982fe67f2bde90d4bac46da;
    bytes32 constant PIN_B = 0x828f2cf9e7c120dbdf63a61c0c3e2c075b57c6b92229e9d313b80d330f7d2b63;
    uint256 constant OTHER_REVERT = 9999;
    uint256 constant DOOR_REVERTED = type(uint256).max;

    function setUp() public {
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(0xBEEF));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        quoter = new BlazePhoenixQuoter(address(hub), address(solver));
        router = new BlazePhoenixRouter(
            address(hub), address(solver), address(this), address(0x7451), address(0x7452)
        );
        for (uint256 i; i < 4; i++) T[i] = new MockERC20("T", "T");
        hub.setRoles(address(this), address(solver), address(quoter));
        for (uint256 h; h < 3; h++) {
            for (uint256 l; l < 3; l++) {
                MockV2Pair p = new MockV2Pair(address(T[h]), address(T[h + 1]));
                Origin.wire(hub, address(p), address(T[h]), address(T[h + 1]), BPC.KIND_V2, 30);
                for (uint256 i; i < 5; i++) {
                    hub.recordSwap(address(p), BPC.KIND_V2, 30, address(0),
                        address(T[h]), address(T[h + 1]), 1e18, 1e18, 1e24);
                }
                P[h][l] = p;
            }
        }
        hub.setRoles(address(router), address(solver), address(quoter));
        vm.prank(user);
        T[0].approve(address(router), type(uint256).max);
    }

    // ---- the draws -------------------------------------------------------------------------

    function _u(uint256 seed, bytes32 tag) private pure returns (uint256) {
        return uint256(keccak256(abi.encode(seed, tag)));
    }

    function _pick(uint256 seed, bytes32 tag, uint256 lo, uint256 hi) private pure returns (uint256) {
        return lo + _u(seed, tag) % (hi - lo + 1);
    }

    /// @dev Log-uniform in [1, 2^(maxBits+1)): the bit length is drawn first, then the bits.
    function _log(uint256 seed, bytes32 tag, uint256 maxBits) private pure returns (uint256) {
        uint256 bits = _pick(seed, keccak256(abi.encode(tag, "bits")), 0, maxBits);
        return (uint256(1) << bits) | (_u(seed, tag) & ((uint256(1) << bits) - 1));
    }

    /// @dev A figure a hand-built route claims: 0, 1, a log-uniform draw or 2^128 - 1.
    function _claim(uint256 seed, bytes32 tag) private pure returns (uint256) {
        uint256 m = _pick(seed, keccak256(abi.encode(tag, "mode")), 0, 3);
        if (m < 2) return m;
        return m == 2 ? _log(seed, tag, 100) : type(uint128).max;
    }

    function _draw(uint256 seed) private returns (Route memory r, uint256 amountIn) {
        // The Hub seats a bounded number of bridges and refuses the next with HubE(7): a draw
        // of more keeps the ones the Hub seated, a state the Hub can be in.
        for (uint256 i; i < 4; i++) {
            if (_pick(seed, keccak256(abi.encode("bridge", i)), 0, 3) != 0) continue;
            try hub.addBridge(address(T[i])) {} catch (bytes memory e) {
                assertEq(e, abi.encodeWithSelector(BlazePhoenixHub.HubE.selector, 7), "draw: the Hub refused a bridge on another code");
            }
        }
        r.hops = new Hop[](_pick(seed, "hops", 1, 3));
        uint256 sum0;
        for (uint256 h; h < r.hops.length; h++) {
            Hop memory hop = r.hops[h];
            hop.tokenIn = address(T[h]);
            hop.tokenOut = address(T[h + 1]);
            hop.legs = new Leg[](_pick(seed, keccak256(abi.encode("legs", h)), 1, 3));
            uint256 sum;
            for (uint256 l; l < hop.legs.length; l++) {
                hop.legs[l] = _leg(seed, h, l);
                sum += hop.legs[l].amountIn;
            }
            if (h == 0) sum0 = sum;
            uint256 d = _pick(seed, keccak256(abi.encode("decl", h)), 0, 2);
            hop.amountIn = d == 0 ? sum : (d == 1 ? _log(seed, keccak256(abi.encode("declv", h)), 100) : 0);
            hop.expectedOut = _claim(seed, keccak256(abi.encode("hopOut", h)));
        }
        uint256 o = _pick(seed, "order", 0, 2);
        amountIn = o == 0 ? sum0 : (o == 1 ? _log(seed, "orderv", 100) : 1);
        r.totalOut = _claim(seed, "totalOut");
        r.singleOut = _claim(seed, "singleOut");
        r.singleOutFloor = _claim(seed, "singleOutFloor");
        r.expectedImpactBps = _pick(seed, "impact", 0, 10_000);
        r.confidenceWad = _pick(seed, "conf", 0, 1) * 1e18;
        T[0].mint(user, amountIn);
    }

    function _leg(uint256 seed, uint256 h, uint256 l) private returns (Leg memory leg) {
        MockV2Pair p = P[h][l];
        uint256 rIn = _log(seed, keccak256(abi.encode("rIn", h, l)), 108);
        uint256 rOut = _log(seed, keccak256(abi.encode("rOut", h, l)), 108);
        T[h].mint(address(p), rIn);
        T[h + 1].mint(address(p), rOut);
        bool z = address(T[h]) < address(T[h + 1]);
        p.setReserves(uint112(z ? rIn : rOut), uint112(z ? rOut : rIn));
        leg.pool = address(p);
        leg.kind = BPC.KIND_V2;
        leg.fee = 30;
        leg.zeroForOne = z;
        leg.amountIn = _log(seed, keccak256(abi.encode("w", h, l)), 100);
        leg.expectedOut = _claim(seed, keccak256(abi.encode("legOut", h, l)));
    }

    // ---- the two doors ---------------------------------------------------------------------

    /// @dev `code`: 0 settled; the RouterE code; OTHER_REVERT for any other revert.
    function _order(Route memory x, uint256 amountIn, uint256 minOut) private returns (uint256 code, uint256 got) {
        MockERC20 out = MockERC20(x.hops[x.hops.length - 1].tokenOut);
        uint256 b = out.balanceOf(user);
        uint256 deadline = block.timestamp;
        vm.prank(user);
        try router.swapExactIn(x, amountIn, minOut, user, deadline) {
            got = out.balanceOf(user) - b;
        } catch (bytes memory e) {
            code = OTHER_REVERT;
            if (e.length == 36 && bytes4(e) == BlazePhoenixRouter.RouterE.selector) {
                assembly { code := mload(add(e, 36)) }
            }
        }
    }

    /// @dev One cell: v[0] the door's figure (`exactOut` of `previewRouteExact`), v[1], v[2] the Router's answer (code, delivered) to
    ///      the route the door handed back, sent as it came with the door's figure as the floor.
    function _cell(uint256 seed) private returns (uint256[3] memory v) {
        (Route memory r, uint256 amountIn) = _draw(seed);
        Route memory back;
        (back, v[0]) = quoter.previewRouteExact(r, amountIn);
        if (v[0] != 0) (v[1], v[2]) = _order(back, amountIn, v[0]);
    }

    /// @dev `n`: [0] priced, [1] refused by the Router, [2] delivered under the door's figure.
    function _census(string memory tally) private returns (uint256[3] memory n, bytes32 pin) {
        for (uint256 i; i < 256; i++) {
            uint256 snap = vm.snapshotState();
            uint256[3] memory v = _cell(uint256(keccak256(abi.encode(tally, i))));
            vm.revertToState(snap);
            if (v[0] == 0) continue;
            n[0]++;
            if (v[1] != 0) { n[1]++; continue; }
            if (v[2] < v[0]) n[2]++;
            pin = keccak256(abi.encode(pin, i, v[0], v[2]));
        }
    }

    function test_R1_Census_TheExactDoorPricesOnlyWhatTheRouterSettles() public {
        (uint256[3] memory a, bytes32 pinA) = _census("R1-tally");
        (uint256[3] memory b, bytes32 pinB) = _census("R1c3-tally");
        emit log_named_bytes32("pin A", pinA);
        emit log_named_bytes32("pin B", pinB);
        emit log_named_uint("priced A", a[0]);
        emit log_named_uint("priced B", b[0]);
        assertEq(a[1] + b[1], 0, "R1: the Router refused a route the exact door priced");
        assertEq(a[2] + b[2], 0, "R1: the Router delivered under the exact door's figure");
        assertEq(a[0], 43, "R1: the door no longer prices the 43 draws the Router settles");
        assertEq(b[0], 50, "R1: the door no longer prices the 50 draws the Router settles");
        assertEq(pinA, PIN_A, "R1: a settled draw's figure or delivery moved (R1-tally)");
        assertEq(pinB, PIN_B, "R1: a settled draw's figure or delivery moved (R1c3-tally)");
    }

    function testFuzz_R1_APricedRouteSettlesForAtLeastTheExactDoorsFigure(uint256 seed) public {
        uint256[3] memory v = _cell(seed);
        if (v[0] == 0) return;
        assertEq(v[1], 0, "R1: the Router refused a route the exact door priced");
        assertGe(v[2], v[0], "R1: the Router delivered under the exact door's figure");
    }

    /// @dev The refusal is read on the leg AS THE ROUTER FUNDS IT, never on the bytes. This draw
    ///      (the counterexample the c3 fuzz found against "a funded leg of 0 out in the bytes
    ///      <=> RouterE(8)") hands back a first leg of 1 wei in, 0 out, on a hop that pays the
    ///      fee on its input: the Router funds that leg with mulDiv(1, order - fee, order) = 0,
    ///      skips it, and settles the other leg for the door's figure to the wei.
    function test_R1_ALegTheFeeLeavesUnfundedIsNoRefusalOfTheExactDoor() public {
        uint256[3] memory v = _cell(11138979371721963029354007683982791377786555);
        assertEq(v[0], 3254572331341866, "R1: the door's figure for the draw moved");
        assertEq(v[1], 0, "R1: the Router refused the draw");
        assertEq(v[2], v[0], "R1: the delivery is not the door's figure");
    }

    /// @dev THE SEAM OF THE ANSWER READ BACK (R1 M5). `_walkLeg` keeps the figure written beside
    ///      a leg only on the door's second walk of the bytes it has just written (`ask == 2`);
    ///      on every other walk the figure beside the leg is the CALLER's, and a claim is never
    ///      an answer. One hop into a bridge takes the fee off the output, so the order funds
    ///      the leg with exactly its written amount: the one funding where a walk that read the
    ///      bytes back would hand the caller's 2**128 - 1 on as the venue's.
    ///      The oracle is the Router, never the pair's formula: it settles the returned bytes at
    ///      the door's figure and delivers it to the wei.
    ///      Red with `ask == 2 &&` removed (mutant R1 M5): the door's figure is the claim less
    ///      the fee and the Router refuses the route.
    function test_R1_ACallersClaimIsNeverTheAnswerReadBack() public {
        hub.addBridge(address(T[1]));
        uint256 a = 1e18;
        uint256 claim = type(uint128).max;
        MockV2Pair p = P[0][0];
        T[0].mint(address(p), 1e24);
        T[1].mint(address(p), 1e24);
        p.setReserves(1e24, 1e24);
        Route memory r;
        r.hops = new Hop[](1);
        Hop memory hop = r.hops[0];
        (hop.tokenIn, hop.tokenOut, hop.amountIn) = (address(T[0]), address(T[1]), a);
        hop.legs = new Leg[](1);
        Leg memory leg = hop.legs[0];
        (leg.pool, leg.kind, leg.fee) = (address(p), BPC.KIND_V2, 30);
        leg.zeroForOne = address(T[0]) < address(T[1]);
        (leg.amountIn, leg.expectedOut) = (a, claim);
        T[0].mint(user, a);

        (Route memory back, uint256 e) = quoter.previewRouteExact(r, a);
        assertEq(back.hops[0].legs[0].amountIn, a, "R1: the leg is not funded with its written amount");
        assertGt(e, 0, "R1: the door priced nothing on a pair that pays");
        (uint256 code, uint256 got) = _order(back, a, e);
        assertEq(code, 0, "R1: the Router refused a route the exact door priced");
        assertEq(got, e, "R1: the delivery is not the door's figure");
        // Second witness, the curve's own: a balanced pair pays under its input.
        assertLt(e, a, "R1: a balanced pair pays under its input, the door's figure does not");
    }
}

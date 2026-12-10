// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// =============================================================================
//  U1, the gas door CASE BY CASE (U5): gas_new <= gas_ref in every member of the family,
//  never in the sum.
//
//  IDENTITY. For every pool p, every kind byte k, both directions, every amount a and every
//  read budget r: gas(new door on (p, k, z, a, r)) <= gas(reference door on the same case),
//  where the reference is `CoreRefU1.sol` (src/BlazePhoenixCore.sol at bbcb02c, renamed).
//
//  THE METER. One function, `gasOf`, measures both sides: the same bytes of calldata sent to
//  the new frame or to the reference frame by the same STATICCALL, from a fresh call frame
//  (same memory), with the pool, the tokens and both frames cooled first. Nothing differs
//  between the two measurements but the address called.
//
//  THE FAMILY. Eleven pools, no list of kinds (all 256 kind bytes): a V3 book, a V2 pair, a
//  Solidly pair, an Algebra pool, a codeless address, a V3 book whose reads burn gas, a V3 pool
//  whose slot0 price is ZERO (not initialised: the walk stops at its one slot0 read, where
//  the fix saves no call), a V3 book that answers slot0 short, a V3 book whose fee() is 0, one
//  whose fee() is 0xFFFFFF, and one whose tick is past the price bounds.
//
//  DOOR. This file holds the legQuoteImpact door. The walk door (v3PaysOnBudget) is measured
//  by the same meter and RISES at this tip (+16 to +42 gas in 724 of 924 cases): that red
//  test stays on its own branch until the door closes.
//
//  LIMIT. Mock pools: what a carried read is worth on a live pool is larger (a real fee() or
//  slot0() costs more than a mock's). The order here is the claim, not the size.
// =============================================================================

import {Test, console2} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC, Leg} from "../../src/BlazePhoenixCore.sol";
import {NewFrame, RefFrame, FacedPool} from "./ReadOncePerEpoch.t.sol";
import {MockERC20} from "../mocks/MockERC20.sol";
import {MockV3TickPool} from "../mocks/MockV3TickPool.sol";
import {MockV2Pair} from "../mocks/MockV2Pair.sol";
import {MockSolidlyPair} from "../mocks/MockSolidlyPair.sol";
import {MockAlgebraPool} from "../mocks/MockAlgebraPool.sol";

contract U1PerCaseGas is Test {
    NewFrame neu;
    RefFrame old;
    MockERC20 A;
    MockERC20 B;
    address[11] pools;
    uint256 up;
    uint256 down;
    uint256 same;
    int256 worst;
    int256 best;

    function _v3(uint24 fee, bool book) internal returns (MockV3TickPool p) {
        p = new MockV3TickPool(address(A), address(B), fee, 60);
        if (!book) return p;
        p.initialize(1);
        p.addPosition(0, 60, 1e21);
        p.addPosition(-887220, 887220, 1e17);
    }

    function setUp() public {
        neu = new NewFrame();
        old = new RefFrame();
        A = new MockERC20("AAA", "AAA");
        B = new MockERC20("BBB", "BBB");
        pools[0] = address(_v3(3000, true));
        MockV2Pair v2 = new MockV2Pair(address(A), address(B));
        v2.setReserves(1e21, 2e21);
        pools[1] = address(v2);
        MockSolidlyPair so = new MockSolidlyPair(address(A), address(B), false);
        so.setReserves(1e21, 2e21);
        pools[2] = address(so);
        MockAlgebraPool al = new MockAlgebraPool(address(A), address(B), 500);
        al.setState(uint160(1 << 96), 1e21);
        pools[3] = address(al);
        pools[4] = address(0xC0DE1E55);
        MockV3TickPool hungry = _v3(3000, true);
        hungry.burnOnRead(60_000);
        pools[5] = address(hungry);
        pools[6] = address(_v3(3000, false)); // slot0 price 0
        pools[7] = address(new FacedPool(pools[0], 0, true));
        pools[8] = address(_v3(0, true));
        pools[9] = address(_v3(0xFFFFFF, true));
        MockV3TickPool liar = _v3(3000, true);
        liar.lieAboutTheTick(887273);
        pools[10] = address(liar);
        for (uint256 i; i < 11; ++i) {
            if (i == 4) continue;
            A.mint(pools[i], 1e22);
            B.mint(pools[i], 1e22);
        }
    }

    /// @dev The one meter. External, so each measurement starts from an empty memory.
    function gasOf(address frame, address pool, bytes calldata cd) external returns (uint256 g) {
        vm.cool(pool);
        vm.cool(address(A));
        vm.cool(address(B));
        vm.cool(address(neu));
        vm.cool(address(old));
        bytes memory d = cd;
        assembly {
            let g0 := gas()
            pop(staticcall(gas(), frame, add(d, 0x20), mload(d), 0, 0))
            g := sub(g0, gas())
        }
    }

    function _case(uint256 p, bytes memory cd, string memory door, uint256 x, uint256 y, uint256 z) internal {
        uint256 gO = this.gasOf(address(old), pools[p], cd);
        uint256 gN = this.gasOf(address(neu), pools[p], cd);
        int256 d = int256(gN) - int256(gO);
        if (up + down + same == 0 || d > worst) worst = d;
        if (up + down + same == 0 || d < best) best = d;
        if (d > 0) {
            if (up < 6) { console2.log(door, "RISES pool,x", p, x); console2.log("   y,z,new,ref", y, z, gN); console2.log("   ref", gO); }
            ++up;
        } else if (d < 0) ++down;
        else ++same;
    }

    function _report(string memory door, uint256 p) internal {
        console2.log(door, "pool, cases", p, up + down + same);
        console2.log("   down, same, up", down, same, up);
        console2.log("   worst (new-ref), best:");
        console2.logInt(worst);
        console2.logInt(best);
    }

    function _lqi(uint256 p) internal {
        (address t0, address t1) = address(A) < address(B) ? (address(A), address(B)) : (address(B), address(A));
        uint256[3] memory amts = [uint256(0), 1e18, 1e24];
        for (uint256 k; k < 256; ++k) for (uint256 z; z < 2; ++z) for (uint256 a; a < 3; ++a) {
            Leg memory l;
            l.pool = pools[p];
            l.kind = uint8(k);
            l.fee = 3000;
            l.tickSpacing = 60;
            l.zeroForOne = z == 0;
            _case(p, abi.encodeWithSelector(NewFrame.lqi.selector, l, z == 0 ? t0 : t1, z == 0 ? t1 : t0, amts[a]), "lqi", k, z, a);
        }
        _report("lqi", p);
        assertEq(up, 0, "U5 per case: legQuoteImpact costs more than the reference in some case");
    }

    function test_U5_Lqi_P00_V3Book() public { _lqi(0); }
    function test_U5_Lqi_P01_V2Pair() public { _lqi(1); }
    function test_U5_Lqi_P02_Solidly() public { _lqi(2); }
    function test_U5_Lqi_P03_Algebra() public { _lqi(3); }
    function test_U5_Lqi_P04_Codeless() public { _lqi(4); }
    function test_U5_Lqi_P05_HungryBook() public { _lqi(5); }
    function test_U5_Lqi_P06_PriceZero() public { _lqi(6); }
    function test_U5_Lqi_P07_ShortSlot0() public { _lqi(7); }
    function test_U5_Lqi_P08_FeeZero() public { _lqi(8); }
    function test_U5_Lqi_P09_TopFee() public { _lqi(9); }
    function test_U5_Lqi_P10_TickPastTheBounds() public { _lqi(10); }
}

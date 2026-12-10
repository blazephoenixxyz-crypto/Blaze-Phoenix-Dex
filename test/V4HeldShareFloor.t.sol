// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixCore as BPC} from "src/BlazePhoenixCore.sol";
import {MockV4TickManager} from "./mocks/MockV4TickManager.sol";

/// THE FLOOR OF A SINGLETON BOOK'S VOTE (`Core.v4HeldVote`, "only ever lowers `d`, never to zero").
/// For every book that declares an output side (vOut > 0), every depth d >= 1 and both ranking
/// gates (`bar` = max, the sixteen-stretch held; `bar` = 0, the deep one):
///
///     1 <= share <= d            share = max(1, floor(d * held / vOut)) while held < vOut
///
/// The median reads a zero vote as "no row" (`Math._depthWeightedMedian`, `massa == 0`), so a live
/// book whose held output rounds to nothing must still count once. No fix rides with this file: the
/// floor was already in the tree and had no mutant of its own (measured 2026-12-10 on 2e80248:
/// no entry of mutants.py names the line). Red with the registered mutant [floor-1], green without.
contract V4HeldShareFloorTest is Test {
    MockV4TickManager mgr;
    address constant T0 = address(0x1000);
    address constant T1 = address(0x2000);
    int24 constant TS = 1;

    function setUp() public {
        mgr = new MockV4TickManager();
    }

    /// A book priced at tick 0 with one position over [lo, lo + 4): token1 is held over [lo, 0).
    function _book(uint24 fee, int24 lo, uint128 liq) internal returns (bytes32 pid) {
        pid = BPC.computeV4PoolId(T0, T1, fee, TS, address(0));
        mgr.initialize(pid, mgr.sqrtAt(0), 0, fee);
        mgr.addPosition(pid, lo, lo + 4, TS, liq);
    }

    function _share(bytes32 pid, uint256 d, uint256 bar) internal view returns (uint256) {
        return BPC.v4HeldShare(address(mgr), pid, TS, true, d, bar);
    }

    /// The price sits on the lower edge of the only position: the book holds no token1 at all
    /// (held = 0 exactly), and it still declares a virtual side. Its vote is 1 at every depth.
    function test_HeldShare_ABookHoldingNothingVotesOne() public {
        bytes32 z = _book(100, 0, 4e18);
        (uint160 sp, uint128 liq, , , ) = BPC.v4SqrtAndLiq(address(mgr), z);
        assertGt(BPC.mulDiv(liq, sp, BPC.Q96), 0, "fixture: the book declares an output side");
        uint256[5] memory ds = [uint256(1), 2, 4e18, 1e30, type(uint128).max];
        for (uint256 i; i < ds.length; ++i) {
            assertEq(_share(z, ds[i], type(uint256).max), 1, "held 0: the vote is 1 (sixteen stretches)");
            assertEq(_share(z, ds[i], 0), 1, "held 0: the vote is 1 (deep)");
        }
    }

    /// Dust below the price: d * held < vOut rounds the scaled depth to 0, and the vote is 1. The
    /// same book at a depth the scale resolves votes strictly between 1 and d, so the floor is not
    /// what the function answers everywhere.
    function test_HeldShare_DustRoundsToOneAndRealDepthIsScaled() public {
        bytes32 b = _book(110, -2, 4e18);
        assertEq(_share(b, 2, type(uint256).max), 1, "dust: floor(2 * held / vOut) = 0 votes 1");
        assertEq(_share(b, 2, 0), 1, "dust, deep: votes 1");
        uint256 s = _share(b, 4e18, type(uint256).max);
        assertGt(s, 1, "control: a depth the scale resolves is above the floor");
        assertLt(s, 4e18, "control: and under the declared depth");
    }

    /// Blind over the family: any depth, any liquidity, the price anywhere in the position
    /// (`below` ticks of token1 under it, 0 = none), both gates. Failure = a vote of 0 or above d.
    function testFuzz_HeldShare_NeverZeroNeverAboveDepth(uint256 d, uint8 below, uint128 liq, bool deep) public {
        d = bound(d, 1, type(uint128).max);
        liq = uint128(bound(liq, 1, 1e30));
        bytes32 pid = _book(120, -int24(uint24(bound(below, 0, 3))), liq);
        uint256 s = _share(pid, d, deep ? 0 : type(uint256).max);
        assertGe(s, 1, "a live book never votes zero");
        assertLe(s, d, "the scale only ever lowers the depth");
    }
}

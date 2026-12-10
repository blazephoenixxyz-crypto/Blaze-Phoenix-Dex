// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {BlazePhoenixCore as BPC} from "../BlazePhoenixCore.sol";
import {InfinityAdapterBase, IInfinityVault, ILockCallback, IInfinityCLPoolManager} from "./InfinityAdapterBase.sol";

/// @title  BlazePhoenixAdapterInfinityCL — Gate adapter for one PancakeSwap Infinity CL pool manager.
/// @notice InfinityAdapterBase on the CL manager: custody, identity, hooks rule and quote are the
///         base's. Here: the swap, exact-in to the price limit, and the depth.
///         A fill short of the input is no quote (`quoteCall` reverts QuoteSwapFailed): the exec
///         could not settle it.
///         QUOTE: `quote` answers out = 0 (a CL swap is priced only by running it: `quoteCall`).
///         DEPTH: Core's depthFromL18 of the pool's liquidity at its current price (the
///         registry's own V4 arm); none while the Vault has a locker.
contract BlazePhoenixAdapterInfinityCL is InfinityAdapterBase {
    /// src/pool-cl/libraries/TickMath.sol:27,29; CLPool.sol:212-214 wants the limit strictly
    /// between the bound and the current price.
    uint160 internal constant MIN_SQRT_RATIO = 4295128739;
    uint160 internal constant MAX_SQRT_RATIO = 1461446703485210103287273052203988822378723970342;

    IInfinityCLPoolManager public immutable CL_MANAGER;

    constructor(address gate, address clManager, address[3] memory refHooks)
        InfinityAdapterBase(gate, clManager, refHooks)
    {
        CL_MANAGER = IInfinityCLPoolManager(clManager);
    }

    function _manager() internal view override returns (address) {
        return address(CL_MANAGER);
    }

    function _swap(IInfinityCLPoolManager.PoolKey memory key, bool z, uint256 amtIn, bool quoting)
        internal override returns (int256)
    {
        IInfinityCLPoolManager.SwapParams memory p =
            IInfinityCLPoolManager.SwapParams(z, -int256(amtIn), z ? MIN_SQRT_RATIO + 1 : MAX_SQRT_RATIO - 1);
        if (quoting) {
            try CL_MANAGER.swap(key, p, "") returns (int256 d) {
                (uint256 used, uint256 out) = _amounts(d, z);
                if (used != amtIn) revert QuoteSwapFailed(""); // a fill the exec could not settle
                revert QuoteOut(out);
            } catch (bytes memory r) {
                revert QuoteSwapFailed(r);
            }
        }
        return CL_MANAGER.swap(key, p, "");
    }

    /// No depth while the Vault has a locker: inside a lock a swap moves the pool's price and
    /// liquidity before its deltas are settled (Vault.lock checks them only when the callback
    /// returns), so a read mid-lock may be a flash loan's. Balancer V3's isUnlocked, in the
    /// Infinity Vault's words (IVault.getLocker).
    function quote(address, bytes32 aux0, bytes32, bool, uint256)
        external view returns (uint256 out, uint256 depth18)
    {
        (address a, address b) = _pairOf(msg.sender, true);
        if (VAULT.getLocker() != address(0)) return (0, 0);
        (uint160 sp, , , ) = CL_MANAGER.getSlot0(aux0);
        (out, depth18) = (0, BPC.depthFromL18(CL_MANAGER.getLiquidity(aux0), sp, BPC.decimalsOf(a), BPC.decimalsOf(b)));
    }
}

// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {BlazePhoenixCore as BPC} from "../BlazePhoenixCore.sol";
import {InfinityAdapterBase, IInfinityCLPoolManager} from "./InfinityAdapterBase.sol";

/// PancakeSwap Infinity Bin pool manager (infinity-core src/pool-bin/interfaces/IBinPoolManager.sol;
/// poolIdToPoolKey and vault from src/interfaces/IPoolManager.sol). The PoolKey is the one of
/// src/types/PoolKey.sol, the same for both managers (declared with the CL manager's interface);
/// the BalanceDelta is packed as the CL manager's.
interface IInfinityBinPoolManager {
    function swap(IInfinityCLPoolManager.PoolKey memory key, bool swapForY, int128 amountSpecified, bytes calldata hookData)
        external returns (int256 delta);
    function poolIdToPoolKey(bytes32 id) external view returns (
        address currency0, address currency1, address hooks, address poolManager, uint24 fee, bytes32 parameters
    );
    function getSlot0(bytes32 id) external view returns (uint24 activeId, uint24 protocolFee, uint24 lpFee);
    function getBin(bytes32 id, uint24 binId)
        external view returns (uint128 binReserveX, uint128 binReserveY, uint256 binLiquidity, uint256 totalShares);
    function vault() external view returns (address);
}

/// @title  BlazePhoenixAdapterInfinityBin — Gate adapter for one PancakeSwap Infinity Bin pool manager.
/// @notice InfinityAdapterBase on the Bin manager of the same Vault: custody, identity, hooks rule
///         and quote are the base's (the hooks bitmap has the CL manager's offsets:
///         infinity-core src/pool-bin/interfaces/IBinHooks.sol:17,20,21). ERC-20 pairs only.
///         SWAP: no price limit; swapForY = zeroForOne (currency0 is the Bin's X). The venue takes
///         the input as an int128: an amtIn above its range is refused (AdapterE(9)), never
///         truncated. A Bin exact-in spends the whole input or reverts BinPool__OutOfLiquidity
///         (infinity-core BinPool.sol:188-199), so no fill can be partial.
///         DEPTH: the shorter side of the active bin's reserves (getBin at getSlot0's activeId),
///         through ExtAdapterBase._depth18; none while the Vault has a locker.
///         venuePool = the Vault; aux0 = PoolId; aux1 unused.
contract BlazePhoenixAdapterInfinityBin is InfinityAdapterBase {
    IInfinityBinPoolManager public immutable BIN_MANAGER;

    constructor(address gate, address binManager, address[3] memory refHooks)
        InfinityAdapterBase(gate, binManager, refHooks)
    {
        BIN_MANAGER = IInfinityBinPoolManager(binManager);
    }

    function _manager() internal view override returns (address) {
        return address(BIN_MANAGER);
    }

    function _swap(IInfinityCLPoolManager.PoolKey memory key, bool z, uint256 amtIn, bool quoting)
        internal override returns (int256)
    {
        if (amtIn > uint128(type(int128).max)) revert AdapterE(9);
        int128 spec = -int128(int256(amtIn));
        if (quoting) {
            try BIN_MANAGER.swap(key, z, spec, "") returns (int256 d) {
                (, uint256 out) = _amounts(d, z);
                revert QuoteOut(out);
            } catch (bytes memory r) {
                revert QuoteSwapFailed(r);
            }
        }
        return BIN_MANAGER.swap(key, z, spec, "");
    }

    /// No depth while the Vault has a locker (a read mid-lock may be a flash loan's: see the CL
    /// adapter). Otherwise the bin the price sits in: the one bin a swap of any size starts in.
    function quote(address, bytes32 aux0, bytes32, bool, uint256)
        external view returns (uint256 out, uint256 depth18)
    {
        (address a, address b) = _pairOf(msg.sender, true);
        if (VAULT.getLocker() != address(0)) return (0, 0);
        (uint24 active, , ) = BIN_MANAGER.getSlot0(aux0);
        (uint128 rx, uint128 ry, , ) = BIN_MANAGER.getBin(aux0, active);
        (out, depth18) = (0, _depth18(a, rx, b, ry));
    }
}

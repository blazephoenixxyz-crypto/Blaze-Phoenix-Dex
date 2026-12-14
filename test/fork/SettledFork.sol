// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

import {Vm} from "forge-std/Vm.sol";

/// @notice Forks Base a fixed number of blocks behind the head the endpoint reports, instead of at
///         "latest".
/// @dev    Base produces a block every 200 ms and the public endpoint (foundry.toml `base`) answers
///         from several backends. A fork at "latest" reads state by the head's block hash, and a
///         backend that is a few blocks behind answers `-32001 block not found: hash 0x...`. That
///         turned the fork lane red from 10 December 2026 (run 48558274710: every failing hash was a
///         Base head block that is canonical when looked up later). Forking `BASE_SETTLE_BLOCKS`
///         behind the reported head keeps these suites live (about a minute old) while every
///         backend already holds the block. Pinned-block suites are unaffected and do not use this.
library SettledFork {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @dev 300 blocks = 60 s at Base's 200 ms block time.
    uint256 internal constant BASE_SETTLE_BLOCKS = 300;

    /// @notice Creates and selects a Base fork at `baseHead() - BASE_SETTLE_BLOCKS`.
    function base() internal returns (uint256 forkId) {
        forkId = VM.createSelectFork("base", baseHead() - BASE_SETTLE_BLOCKS);
    }

    /// @notice The head block number the `base` endpoint reports (`eth_blockNumber`).
    /// @dev    `vm.rpc` returns the hex quantity of the result as raw big-endian bytes.
    function baseHead() internal returns (uint256 head) {
        bytes memory raw = VM.rpc("base", "eth_blockNumber", "[]");
        require(raw.length > 0 && raw.length <= 32, "SettledFork: bad eth_blockNumber");
        for (uint256 i; i < raw.length; ++i) {
            head = (head << 8) | uint8(raw[i]);
        }
        require(head > BASE_SETTLE_BLOCKS, "SettledFork: head below the settle margin");
    }
}

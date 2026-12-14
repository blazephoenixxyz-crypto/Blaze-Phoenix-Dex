// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// Minimal probe: isolates whether the archive RPC (the ALCHEMY_KEY secret)
// actually works, separate from the router integration or any stale pool
// assumptions in the other fork tests. If this passes, the RPC is good and any
// other fork failure is a test/pool problem; if this fails, the ALCHEMY_KEY
// secret (name or value) is the problem.

import {Test} from "forge-std/Test.sol";
import {SettledFork} from "./SettledFork.sol";

interface IERC20Supply {
    function totalSupply() external view returns (uint256);
}

contract RpcProbeTest is Test {
    // WETH on Ethereum mainnet.
    address constant ETH_WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    // WETH on Base.
    address constant BASE_WETH = 0x4200000000000000000000000000000000000006;

    function test_MainnetForkAndReadWETH() public {
        // Sem DRPC_KEY nao ha fork: SALTAR, nao falhar (ver a nota nos outros ficheiros de fork).
        // Aqui o fork e feito dentro do proprio teste, nao num setUp, logo a guarda vai em cada um.
        if (bytes(vm.envOr("DRPC_KEY", string(""))).length == 0) { vm.skip(true); return; }
        vm.createSelectFork("mainnet");
        assertGt(block.number, 18_000_000, "mainnet fork is not recent");
        assertGt(IERC20Supply(ETH_WETH).totalSupply(), 0, "mainnet WETH totalSupply is zero");
    }

    function test_BaseForkAndReadWETH() public {
        // Sem DRPC_KEY nao ha fork: SALTAR, nao falhar (ver a nota nos outros ficheiros de fork).
        // Aqui o fork e feito dentro do proprio teste, nao num setUp, logo a guarda vai em cada um.
        if (bytes(vm.envOr("DRPC_KEY", string(""))).length == 0) { vm.skip(true); return; }
        SettledFork.base();
        assertGt(block.number, 10_000_000, "base fork is not recent");
        assertGt(IERC20Supply(BASE_WETH).totalSupply(), 0, "base WETH totalSupply is zero");
    }

    /// @notice The Base fork sits behind the head the endpoint reports, and close to it. Red when
    ///         SettledFork forks at the head again (margin 0, or `createSelectFork("base")`): the
    ///         fork block is then at or past the head read before it. Red when the margin grows
    ///         past two minutes of Base blocks: the suites would stop being live.
    function test_BaseForkSitsJustBehindTheReportedHead() public {
        if (bytes(vm.envOr("DRPC_KEY", string(""))).length == 0) { vm.skip(true); return; }
        uint256 head = SettledFork.baseHead();
        assertGt(head, 10_000_000, "eth_blockNumber decoded to a stale or garbled head");
        SettledFork.base();
        assertLt(block.number, head, "base fork is not behind the reported head");
        // A later head read can only come from a backend at most a few hundred blocks behind.
        assertGe(block.number + 600, head, "base fork is more than two minutes behind the head");
    }
}

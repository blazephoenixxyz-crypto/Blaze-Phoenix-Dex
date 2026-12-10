#!/usr/bin/env python3
"""Writes test/fork/SwapTop10Matrix.t.sol: one `test_` per cell and per edge case, so a red
names its case. Run from the repo root: python3 -I test/fork/swapmatrix/gen_swap_top10_matrix.py

Sources (2026-12-09, 10:58 UTC): the top-10 DEXes per chain by 30-day volume from
https://api.llama.fi/overview/dexs/<chain> (category Dexs); pools by TVL from
https://yields.llama.fi/pools; every address below was read on chain at the pinned block
(factory.getPool/getPair/poolByPair, then pool.factory() and pool.token0()) and is asserted
again on the fork by `_assertIdentity`.
"""
import os

SIZES = ["Dust", "Small", "Med", "P1", "P5", "Cap"]

# chain: (Name, rpc slug, block, v4 manager, weth, dollar, extra wiring lines, cells, edges)
# cell: (Dex, pool or None, factory or None, tA, symA, tB, symB, v4fee, ref-cell-index or None)
B_W, B_U, B_CB, B_AE = ("0x4200000000000000000000000000000000000006", "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913",
                        "0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf", "0x940181a94A35A4569E4529A3CDfB74e38FD98631")
E_W, E_U, E_B = ("0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2", "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48",
                 "0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599")
O_W, O_U, O_V = ("0x4200000000000000000000000000000000000006", "0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85",
                 "0x9560e827aF36c94D2Ac33a39bCE1Fe78631088Db")
A_W, A_U, A_B = ("0x82aF49447D8a07e3bd95BD0d56f35241523fBab1", "0xaf88d065e77c8cC2239327C5EDb3A432268e5831",
                 "0x2f2a2543B76A4166549F7aaB2e75Bef0aefC5B0f")
R_W, R_U = ("0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73", "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168")

UNIV3 = "0x1F98431c8aD98523631AE4a59f267346ea31F984"
CHAINS = [
    ("Base", "base", "68_100_000", "0x498581fF718922c3f8e6A244956aF099B2652b2b", B_W, B_U, [
        f"hub.addFactory(0x33128a8fC17869897dcE68Ed026d694621f6FDfD, KIND_V3, MODE_CREATE2_V3, UNIV3_INIT, _v3Fees(), _v3Sp());",
        f"hub.addFactory(0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865, KIND_V3, MODE_CALL_V3, bytes32(0), _pckFees(), _pckSp());",
        f"hub.addFactory(0x5e7BB104d84c7CB9B682AaC2F3d509f5F406809A, KIND_V3, MODE_CALL_V3CL, bytes32(0), _n24(), _clSp());",
        f"hub.addFactory(0x420DD381b31aEf6683db6B902084cB0FFECe40Da, KIND_SOLIDLY, MODE_CALL_SOLIDLY, bytes32(0), _n24(), _nSp());",
        f"hub.addFactory(0x8909Dc15e40173Ff4699343b6eB8132c65e18eC6, KIND_V2, MODE_CALL_GENERIC, bytes32(0), _n24(), _nSp());",
        f"hub.addV4(address(0), {B_U}, 3000, 60, address(0));",
    ], [
        ("UniV3_500", "0xd0b53D9277642d899DF5C87A3966A349A798F224", "0x33128a8fC17869897dcE68Ed026d694621f6FDfD", B_W, "Weth", B_U, "Usdc", 0, None),
        ("UniV3_500", "0x7AeA2E8A3843516afa07293a10Ac8E49906dabD1", "0x33128a8fC17869897dcE68Ed026d694621f6FDfD", B_W, "Weth", B_CB, "Cbbtc", 0, None),
        ("PancakeV3_100", "0x72AB388E2E2F6FaceF59E3C3FA2C4E29011c2D38", "0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865", B_W, "Weth", B_U, "Usdc", 0, None),
        ("PancakeV3_100", "0xC211e1f853A898Bd1302385CCdE55f33a8C4B3f3", "0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865", B_W, "Weth", B_CB, "Cbbtc", 0, None),
        ("AeroSlipstream_Cl100", "0xb2cc224c1c9feE385f8ad6a55b4d94E92359DC59", "0x5e7BB104d84c7CB9B682AaC2F3d509f5F406809A", B_W, "Weth", B_U, "Usdc", 0, None),
        ("AeroBasic_Volatile", "0xcDAC0d6c6C59727a65F871236188350531885C43", "0x420DD381b31aEf6683db6B902084cB0FFECe40Da", B_W, "Weth", B_U, "Usdc", 0, None),
        ("AeroBasic_Volatile", "0x6cDcb1C4A4D1C3C6d054b27AC5B77e89eAFb971d", "0x420DD381b31aEf6683db6B902084cB0FFECe40Da", B_U, "Usdc", B_AE, "Aero", 0, None),
        ("UniV2", "0x88A43bbDF9D098eEC7bCEda4e2494615dfD9bB9C", "0x8909Dc15e40173Ff4699343b6eB8132c65e18eC6", B_W, "Weth", B_U, "Usdc", 0, None),
        ("UniV4_500", None, None, B_W, "Eth", B_U, "Usdc", 500, 0),
        ("UniV4_3000", None, None, B_W, "Eth", B_U, "Usdc", 3000, 0),
    ], {"twohop": (1, 4, "cells[1].tB", "cells[1].tA", "cells[4].tB", "CbbtcWethUsdc_UniV3ThenAeroSlipstream"),
        "split": (0, 4, "WethUsdc_UniV3AndAeroSlipstream")}),
    ("Ethereum", "ethereum", "26_590_000", "0x000000000004444c5dc75cB358380D2e3dE08A90", E_W, E_U, [
        f"hub.addFactory({UNIV3}, KIND_V3, MODE_CREATE2_V3, UNIV3_INIT, _v3Fees(), _v3Sp());",
        f"hub.addV4(address(0), {E_U}, 3000, 60, address(0));",
    ], [
        ("UniV3_500", "0x88e6A0c2dDD26FEEb64F039a2c41296FcB3f5640", UNIV3, E_W, "Weth", E_U, "Usdc", 0, None),
        ("UniV3_3000", "0xCBCdF9626bC03E24f779434178A73a0B4bad62eD", UNIV3, E_W, "Weth", E_B, "Wbtc", 0, None),
        ("UniV4_500", None, None, E_W, "Eth", E_U, "Usdc", 500, 0),
        ("UniV4_3000", None, None, E_W, "Eth", E_U, "Usdc", 3000, 0),
    ], {"twohop": (1, 2, "cells[1].tB", "cells[1].tA", "cells[2].tB", "WbtcWethUsdc_UniV3ThenUniV4"),
        "split": (0, 2, "WethUsdc_UniV3AndUniV4")}),
    ("Optimism", "optimism", "160_600_000", "0x9a13F98Cb987694C9F086b1F5eB990EeA8264Ec3", O_W, O_U, [
        f"hub.addFactory({UNIV3}, KIND_V3, MODE_CREATE2_V3, UNIV3_INIT, _v3Fees(), _v3Sp());",
        f"hub.addFactory(0xCc0bDDB707055e04e497aB22a59c2aF4391cd12F, KIND_V3, MODE_CALL_V3CL, bytes32(0), _n24(), _clSp());",
        f"hub.addFactory(0xF1046053aa5682b4F9a81b5481394DA16BE5FF5a, KIND_SOLIDLY, MODE_CALL_SOLIDLY, bytes32(0), _n24(), _nSp());",
        f"hub.addFactory(0x9c6522117e2ed1fE5bdb72bb0eD5E3f2bdE7DBe0, KIND_V3, MODE_CALL_V3, bytes32(0), _v3Fees(), _v3Sp());",
    ], [
        ("UniV3_500", "0x1fb3cf6e48F1E7B10213E7b6d87D4c073C7Fdb7b", UNIV3, O_W, "Weth", O_U, "Usdc", 0, None),
        ("VelodromeV3_Cl100", "0x478946BcD4a5a22b316470F5486fAfb928C0bA25", "0xCc0bDDB707055e04e497aB22a59c2aF4391cd12F", O_W, "Weth", O_U, "Usdc", 0, None),
        ("VelodromeV2_Volatile", "0xF4F2657AE744354bAcA871E56775e5083F7276Ab", "0xF1046053aa5682b4F9a81b5481394DA16BE5FF5a", O_W, "Weth", O_U, "Usdc", 0, None),
        ("VelodromeV2_Volatile", "0xa0A215dE234276CAc1b844fD58901351a50fec8A", "0xF1046053aa5682b4F9a81b5481394DA16BE5FF5a", O_U, "Usdc", O_V, "Velo", 0, None),
        ("SushiV3_500", "0x146EDa2f1D35efb5eEf5703aCeC701c68E1503d8", "0x9c6522117e2ed1fE5bdb72bb0eD5E3f2bdE7DBe0", O_W, "Weth", O_U, "Usdc", 0, None),
        ("UniV4_500", None, None, O_W, "Eth", O_U, "Usdc", 500, 0),
    ], {"twohop": (3, 0, "cells[3].tB", "cells[3].tA", "cells[0].tA", "VeloUsdcWeth_VelodromeV2ThenUniV3"),
        "split": (0, 1, "WethUsdc_UniV3AndVelodromeV3")}),
    ("Arbitrum", "arbitrum", "531_700_000", "0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32", A_W, A_U, [
        f"hub.addFactory({UNIV3}, KIND_V3, MODE_CREATE2_V3, UNIV3_INIT, _v3Fees(), _v3Sp());",
        f"hub.addFactory(0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865, KIND_V3, MODE_CALL_V3, bytes32(0), _pckFees(), _pckSp());",
        "{ uint24[] memory af = new uint24[](1); int24[] memory asp = new int24[](1); asp[0] = 1;",
        "  hub.addFactory(0x1a3c9B1d2F0529D97f2afC5136Cc23e58f1FD35B, KIND_ALGEBRA, MODE_CALL_V3, bytes32(0), af, asp); }",
    ], [
        ("UniV3_500", "0xC6962004f452bE9203591991D15f6b388e09E8D0", UNIV3, A_W, "Weth", A_U, "Usdc", 0, None),
        ("UniV3_500", "0x2f5e87C9312fa29aed5c179E456625D79015299c", UNIV3, A_W, "Weth", A_B, "Wbtc", 0, None),
        ("PancakeV3_100", "0x7fCDC35463E3770c2fB992716Cd070B63540b947", "0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865", A_W, "Weth", A_U, "Usdc", 0, None),
        ("CamelotV3_Algebra", "0xB1026b8e7276e7AC75410F1fcbbe21796e8f7526", "0x1a3c9B1d2F0529D97f2afC5136Cc23e58f1FD35B", A_W, "Weth", A_U, "Usdc", 0, None),
        ("UniV4_500", None, None, A_W, "Eth", A_U, "Usdc", 500, 0),
    ], {"twohop": (1, 3, "cells[1].tB", "cells[1].tA", "cells[3].tB", "WbtcWethUsdc_UniV3ThenCamelotV3"),
        "split": (0, 2, "WethUsdc_UniV3AndPancakeV3")}),
    ("Robinhood", "robinhood", "133_800_000", "0x8366a39CC670B4001A1121B8F6A443A643e40951", R_W, R_U, [
        f"hub.addFactory(0x1f7d7550B1b028f7571E69A784071F0205FD2EfA, KIND_V3, MODE_CALL_V3, bytes32(0), _v3Fees(), _v3Sp());",
        f"hub.addV4(address(0), {R_U}, 100, 1, address(0));",
    ], [
        ("UniV3_100", "0x52e65B17fB6E5BA00Ed806f37Afcd2DaA50271Ca", "0x1f7d7550B1b028f7571E69A784071F0205FD2EfA", R_W, "Weth", R_U, "Usdg", 0, None),
        ("UniV3_500", "0x69BfaF19C9f377BB306a89aEd9F6B07e2c1a8d9a", "0x1f7d7550B1b028f7571E69A784071F0205FD2EfA", R_W, "Weth", R_U, "Usdg", 0, None),
        ("UniV3_3000", "0xa9188730Fe85Be88ad499D7d52B099e800fB0334", "0x1f7d7550B1b028f7571E69A784071F0205FD2EfA", R_W, "Weth", R_U, "Usdg", 0, None),
        ("UniV4_100", None, None, R_W, "Eth", R_U, "Usdg", 100, 0),
        ("UniV4_500", None, None, R_W, "Eth", R_U, "Usdg", 500, 0),
    ], {"twohop": None, "split": (0, 1, "WethUsdg_UniV3Fee100AndFee500")}),
]

# One fumo per family on Base (the only local run): the cell index per family.
SMOKE = {"V3": 0, "PancakeV3": 2, "CL": 4, "Solidly": 5, "V2": 7, "V4": 8}

def cell_name(c):
    return f"{c[0]}_{c[4]}{c[6]}"

def main():
    o = []
    w = o.append
    w("// SPDX-License-Identifier: MIT")
    w("// GENERATED by test/fork/swapmatrix/gen_swap_top10_matrix.py - edit the generator, not this file.")
    w("pragma solidity 0.8.36;")
    w("")
    w('import {SwapTop10MatrixBase} from "./SwapTop10MatrixBase.sol";')
    w("")
    w("/// The swap matrix of the router against the top-10 DEXes of every chain it serves (bench and")
    w("/// assertions in SwapTop10MatrixBase.sol). Per chain: a fixture (pinned block, wiring, cells), a")
    w("/// `Sizes` contract (one test per pool x direction x size), an `Edges` contract (one test per edge")
    w("/// case) and a `Mega` contract (the whole chain in one test that lists every red cell).")
    w("/// CI: the `fork-swap-matrix` job, one shard per chain. Local: only `SwapMatrixBaseSmoke`.")
    for (name, slug, blk, mgr, weth, usd, wire, cells, extra) in CHAINS:
        w("")
        w(f"abstract contract {name}SwapFixture is SwapTop10MatrixBase {{")
        w(f'    function _chain() internal pure override returns (string memory) {{ return "{slug}"; }}')
        w(f"    function _pinBlock() internal pure override returns (uint256) {{ return {blk}; }}")
        w(f"    function _weth() internal pure override returns (address) {{ return {weth}; }}")
        w(f"    function _dollar() internal pure override returns (address) {{ return {usd}; }}")
        w("    function _wire() internal override {")
        w(f"        _core({mgr});")
        w(f"        hub.addBridge({weth}); hub.addBridge({usd});")
        # _v4Wire first: a native V4 row (addV4 with address(0)) needs the Router's WETH (Hub:978).
        w(f"        _v4Wire({mgr}, {weth}, {usd});")
        for l in wire:
            w(f"        {l}")
        w("    }")
        w("    function _cells() internal override {")
        for c in cells:
            dex, pool, fac, ta, sa, tb, sb, fee, ref = c
            pool_s = pool or "address(0)"
            fac_s = fac or "address(0)"
            ref_s = "address(0)" if ref is None else cells[ref][1]
            w(f'        cells.push(Cell("{cell_name(c)}", {pool_s}, {fac_s}, {ta}, {tb}, {fee}, {ref_s}));')
        w("    }")
        w("}")
        # Sizes
        w("")
        w(f"contract SwapMatrix{name}Sizes is {name}SwapFixture {{")
        for i, c in enumerate(cells):
            for d, (x, y) in enumerate(((c[4], c[6]), (c[6], c[4]))):
                for s, sn in enumerate(SIZES):
                    w(f"    function test_{name}_{c[0]}_{x}To{y}_{sn}() public {{ _cell({i}, {'true' if d == 0 else 'false'}, {s}); }}")
        w("}")
        # Edges
        w("")
        w(f"contract SwapMatrix{name}Edges is {name}SwapFixture {{")
        for i, c in enumerate(cells):
            n = cell_name(c)
            w(f"    function test_{name}_{n}_MinOutAtDryRun_Settles() public {{ _edgeMinOutExact({i}); }}")
            w(f"    function test_{name}_{n}_MinOutPlusOneWei_RefusesNoBalance() public {{ _edgeMinOutPlusOne({i}); }}")
            w(f"    function test_{name}_{n}_DeadlinePast_Refuses_DeadlineNow_Settles() public {{ _edgeDeadline({i}); }}")
            if c[3] == weth:
                w(f"    function test_{name}_{n}_NativeEthIn_FillEqualsDryRun() public {{ _edgeNativeIn({i}); }}")
        w(f"    function test_{name}_{cell_name(cells[0])}_ZeroMinOut_Refuses() public {{ _edgeZeroMinOut(0); }}")
        w(f"    function test_{name}_{cell_name(cells[0])}_ThreeHops_RefusedMaxHops() public {{ _threeHopRefused(0); }}")
        if extra["twohop"]:
            i, j, a, mid, b, label = extra["twohop"]
            w(f"    function test_{name}_TwoHop_{label}() public {{ _twoHop({i}, {j}, {a}, {mid}, {b}); }}")
        i, j, label = extra["split"]
        w(f"    function test_{name}_Split_{label}() public {{ _split({i}, {j}); }}")
        w(f"    function test_{name}_{cell_name(cells[0])}_Permit2Door_SettlesAndPaysTheFee() public {{ _edgePermit2(0); }}")
        w(f"    function test_{name}_{cell_name(cells[0])}_BestDoor_SettlesAndPaysTheFee() public {{ _edgeBest(0); }}")
        w("}")
        # Mega
        w("")
        w(f"contract SwapMatrix{name}Mega is {name}SwapFixture {{")
        w(f"    function test_{name}_Mega_AllCells_ListsEveryRed() public {{ _mega(); }}")
        w("}")
    # Local smoke: Base, one Small A->B cell per family plus the two refusals.
    base = CHAINS[0]
    w("")
    w("/// The only local run (the owner's rule of 2026-12-09: heavy runs go to CI): one small cell per")
    w("/// family on Base, plus the minOut+1 wei and deadline refusals on the V3 pool.")
    w("contract SwapMatrixBaseSmoke is BaseSwapFixture {")
    for fam, i in SMOKE.items():
        c = base[7][i]
        w(f"    function test_Smoke_Base_{fam}_{cell_name(c)}_Small() public {{ _cell({i}, true, 1); }}")
    w("    function test_Smoke_Base_V3_MinOutPlusOneWei_RefusesNoBalance() public { _edgeMinOutPlusOne(0); }")
    w("    function test_Smoke_Base_V3_DeadlinePast_Refuses() public { _edgeDeadline(0); }")
    w("}")
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    with open(os.path.join(root, "SwapTop10Matrix.t.sol"), "w") as f:
        f.write("\n".join(o) + "\n")

if __name__ == "__main__":
    main()

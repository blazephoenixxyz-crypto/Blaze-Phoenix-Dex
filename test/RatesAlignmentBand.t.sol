// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.36;

// PROVA: no gate de min-split, o `rates[]` NAO e compactado nem permutado junto
// com `cands[]`, logo `argmax(rates)` indexa a pool ERRADA.

import {Test} from "forge-std/Test.sol";
import {BlazePhoenixHub} from "../src/BlazePhoenixHub.sol";
import {BlazePhoenixSolver} from "../src/BlazePhoenixSolver.sol";
import {BlazePhoenixCore as BPC, RoutePlan, Leg} from "../src/BlazePhoenixCore.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockV2Pair} from "./mocks/MockV2Pair.sol";
import {Origin} from "./mocks/MockOriginFactory.sol";

contract RatesAlignmentBandTest is Test {
    BlazePhoenixHub hub;
    BlazePhoenixSolver solver;
    MockERC20 tA;
    MockERC20 tB;
    MockV2Pair R; // rejeitada pela banda, mas com o psi mais alto -> cands[0]
    MockV2Pair D; // mais funda, preco justo 1.00
    MockV2Pair Bp; // menos funda, MELHOR preco 1.005

    uint256 constant ORDER = 1_000e18;

    function setUp() public {
        hub = new BlazePhoenixHub(address(this));
        hub.initialize(address(this), address(0xBEEF));
        solver = new BlazePhoenixSolver(address(hub), address(0));
        hub.setRoles(address(this), address(solver), address(this));
        tA = new MockERC20("A", "A");
        tB = new MockERC20("B", "B");

        // preco 3.0 -> fora da banda; psi maximo para ficar em cands[0]
        R  = _pool(100_000e18, 300_000e18, 20_000_000e18, 16);
        D  = _pool(1_000_000e18, 1_000_000e18, 1_000_000e18, 4);
        // MED (2026-10-28): a banda e a de nao-arbitragem (BlazePhoenixMath, THE BAND), que
        // guarda uma pool de 0.3% ate cerca de 0.9% acima de uma base de 0.3%. Com o preco 1.04
        // usado ate entao (dentro dos +-5% de entao) Bp saia pela banda e o teste lia a banda,
        // nao o gate; a 1.005 fica dentro e continua a ser a melhor perna unica.
        Bp = _pool(900_000e18, 904_500e18, 900_000e18, 4);
    }

    function _pool(uint256 resIn, uint256 resOut, uint256 depthRegistada, uint256 swaps)
        private returns (MockV2Pair p)
    {
        p = new MockV2Pair(address(tA), address(tB));
        // rizki-3107: the swap door seats only a pool a wired factory derives. All three are
        // listed, so all three vote, as before the fix (none was listed, so none was muted);
        // R still leaves by the band, which is what this test measures.
        Origin.wire(hub, address(p), address(tA), address(tB), BPC.KIND_V2, 30);
        tA.mint(address(p), resIn);
        tB.mint(address(p), resOut);
        if (address(tA) < address(tB)) p.setReserves(uint112(resIn), uint112(resOut));
        else p.setReserves(uint112(resOut), uint112(resIn));
        for (uint256 i; i < swaps; i++) {
            hub.recordSwap(address(p), BPC.KIND_V2, 30, address(0),
                address(tA), address(tB), 1e18, 1e18, depthRegistada);
        }
    }

    function _v2out(uint256 x, uint256 rIn, uint256 rOut) private pure returns (uint256) {
        return (997 * x * rOut) / (1000 * rIn + 997 * x);
    }

    /// History (2026-12-10): red from 09ef02e to 201742b ("pre-condicao: R fora da banda"). R
    /// is an attested pair priced above the base, a measured row, and it stays whatever the base
    /// is (`BlazePhoenixMath._measuredAbove`). The alignment this test reads needs a cands[0] the
    /// band drops, so R is now a pair the contract only models: it states a stable curve by
    /// Camelot's name (one reader, `BPC.statesStableCurve`), with the same reserves, psi and
    /// quote. The measured row is the twin below.
    /// Mutant MV-6a (the pair's curve is not read): R stays and a leg sits on it.
    function test_ArgmaxRatesIndexaAPoolErrada() public {
        vm.mockCall(address(R), abi.encodeWithSelector(0x9e548b7f), abi.encode(uint256(1)));
        RoutePlan memory p = solver.findBestRoutePlan(address(tA), address(tB), ORDER);
        assertEq(p.best.hops.length, 1, "pre-condicao: rota directa");
        Leg[] memory legs = p.best.hops[0].legs;

        for (uint256 i; i < legs.length; i++) {
            emit log_named_address("perna", legs[i].pool);
            emit log_named_uint("  in ", legs[i].amountIn);
            emit log_named_uint("  out", legs[i].expectedOut);
            assertTrue(legs[i].pool != address(R), "pre-condicao: R fora da banda");
        }

        uint256 soD = _v2out(ORDER, 1_000_000e18, 1_000_000e18);
        uint256 soB = _v2out(ORDER, 900_000e18, 904_500e18);
        emit log_named_uint("totalOut da rota escolhida", p.best.totalOut);
        emit log_named_uint("perna unica em D (cands[0], mais funda)", soD);
        emit log_named_uint("perna unica em Bp (melhor taxa)", soB);

        // O duplo fallback promete: a rota devolvida nunca fica abaixo da melhor
        // perna unica entre {mais funda, melhor taxa marginal}.
        assertGe(p.best.totalOut, soB, "o gate devia ter avaliado a perna unica em Bp");
    }

    /// The measured twin: the same three pairs, and R states no other curve. Its quote is the
    /// formula it pays on, so it stays above the base with the highest psi, and the plan sends
    /// the order where it is paid most: every leg is promised what its pair's reserves pay, and
    /// the plan more than the best single leg on D or on Bp.
    /// Mutant MV-1 (the union with the measured rows is gone): no leg on R.
    function test_AMeasuredPairAboveTheBaseStaysAndThePlanPaysMoreThanEitherHonestLeg() public {
        RoutePlan memory p = solver.findBestRoutePlan(address(tA), address(tB), ORDER);
        assertEq(p.best.hops.length, 1, "the route is not direct");
        Leg[] memory legs = p.best.hops[0].legs;

        bool onR;
        uint256 paid;
        uint256 spent;
        for (uint256 i; i < legs.length; i++) {
            address pool = legs[i].pool;
            uint256 pays = pool == address(R) ? _v2out(legs[i].amountIn, 100_000e18, 300_000e18)
                : pool == address(D) ? _v2out(legs[i].amountIn, 1_000_000e18, 1_000_000e18)
                : _v2out(legs[i].amountIn, 900_000e18, 904_500e18);
            assertTrue(pool == address(R) || pool == address(D) || pool == address(Bp), "a leg on none of the three");
            assertEq(legs[i].expectedOut, pays, "a leg is promised other than what its reserves pay");
            onR = onR || pool == address(R);
            paid += pays;
            spent += legs[i].amountIn;
        }
        assertTrue(onR, "a measured pair above the base was dropped");
        assertEq(spent, ORDER, "the legs do not spend the order");
        assertEq(p.best.totalOut, paid, "the plan promises other than what its legs pay");
        uint256 soD = _v2out(ORDER, 1_000_000e18, 1_000_000e18);
        uint256 soB = _v2out(ORDER, 900_000e18, 904_500e18);
        assertGt(paid, soD > soB ? soD : soB, "the order is paid no more than the best honest leg alone");
    }
}

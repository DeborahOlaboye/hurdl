// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";

import {HurdlHook} from "../src/HurdlHook.sol";
import {HurdlLens} from "../src/periphery/HurdlLens.sol";

/// @notice Step 1 of 4. Deploys a demo Hurdl vault on Unichain Sepolia: two test tokens, the hook at a mined
/// address, its pool opened near 3,000 tUSD per tETH, a third-party full-range LP, swap and
/// liquidity routers for the demo, and a lens. Writes every address to deployments/<chain>.json.
///
///   forge script script/DeployHurdl.s.sol --rpc-url unichain_sepolia --broadcast --private-key $PK
///
/// The sentinel is left unset. DeployCallback.s.sol assigns the Reactive callback contract.
contract DeployHurdl is Script {
    using PoolIdLibrary for PoolKey;

    /// Foundry routes `new X{salt: s}` in broadcasts through this deterministic deployer, so
    /// the hook address has to be mined against it.
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    address internal constant UNICHAIN_SEPOLIA_POOL_MANAGER = 0x00B036B58a818B1BC34d502D3fE730Db729e62AC;

    uint24 internal constant FEE = 3000;
    int24 internal constant SPACING = 60;
    /// ln(3000) / ln(1.0001) is about 80,067; aligned to the tick spacing.
    int24 internal constant TICK_AT_3000 = 80_040;
    uint256 internal constant EXTERNAL_LIQUIDITY = 2e21;

    struct Deployed {
        address tETH;
        address tUSD;
        HurdlHook hook;
        HurdlLens lens;
        PoolSwapTest swapRouter;
        PoolModifyLiquidityTest liquidityRouter;
        PoolKey key;
        int24 startTick;
    }

    function run() external returns (Deployed memory d) {
        IPoolManager pm = IPoolManager(vm.envOr("POOL_MANAGER", UNICHAIN_SEPOLIA_POOL_MANAGER));
        (, address deployer,) = vm.readCallers();

        vm.startBroadcast();
        MockERC20 eth = new MockERC20("Hurdl Test Ether", "tETH", 18);
        MockERC20 usd = new MockERC20("Hurdl Test USD", "tUSD", 18);
        eth.mint(deployer, 1e30);
        usd.mint(deployer, 1e33);
        d.swapRouter = new PoolSwapTest(pm);
        d.liquidityRouter = new PoolModifyLiquidityTest(pm);
        d.lens = new HurdlLens();
        vm.stopBroadcast();

        d.tETH = address(eth);
        d.tUSD = address(usd);
        bool ethIsToken0 = address(eth) < address(usd);
        (Currency c0, Currency c1) = ethIsToken0
            ? (Currency.wrap(address(eth)), Currency.wrap(address(usd)))
            : (Currency.wrap(address(usd)), Currency.wrap(address(eth)));
        // Price is token1 per token0, so the tick's sign follows which token sorts first.
        d.startTick = ethIsToken0 ? TICK_AT_3000 : -TICK_AT_3000;

        HurdlHook.InitParams memory p = HurdlHook.InitParams({
            poolManager: pm,
            currency0: c0,
            currency1: c1,
            fee: FEE,
            tickSpacing: SPACING,
            initialTickLower: d.startTick - 1200,
            initialTickUpper: d.startTick + 1200,
            owner: deployer,
            timelockDelay: 15 minutes,
            name: "Hurdl tETH/tUSD Vault",
            symbol: "hrdl-tETH-tUSD",
            config: HurdlHook.Config({
                manager: deployer,
                sentinel: address(0),
                depositGate: address(0),
                performanceFeeBps: 2000,
                rebalanceCostToleranceBps: 2,
                minWidth: 600,
                maxCenterDeviation: 300,
                maxSpotDeviation: 200,
                minRebalanceInterval: 10 minutes,
                twapWindow: 5 minutes,
                freezeDuration: 1 hours
            })
        });

        uint160 flags = uint160(Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG);
        (address expected, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, flags, type(HurdlHook).creationCode, abi.encode(p));

        vm.startBroadcast();
        d.hook = new HurdlHook{salt: salt}(p);
        require(address(d.hook) == expected, "mined address mismatch");

        d.key = PoolKey(c0, c1, FEE, SPACING, IHooks(address(d.hook)));
        pm.initialize(d.key, TickMath.getSqrtPriceAtTick(d.startTick));

        eth.approve(address(d.swapRouter), type(uint256).max);
        usd.approve(address(d.swapRouter), type(uint256).max);
        eth.approve(address(d.liquidityRouter), type(uint256).max);
        usd.approve(address(d.liquidityRouter), type(uint256).max);
        eth.approve(address(d.hook), type(uint256).max);
        usd.approve(address(d.hook), type(uint256).max);

        // Depth that is not the vault's, so re-ratio swaps and demo trades have a market.
        d.liquidityRouter.modifyLiquidity(
            d.key,
            ModifyLiquidityParams({
                tickLower: TickMath.minUsableTick(SPACING),
                tickUpper: TickMath.maxUsableTick(SPACING),
                liquidityDelta: int256(EXTERNAL_LIQUIDITY),
                salt: 0
            }),
            ""
        );
        vm.stopBroadcast();

        _write(d, pm);
        console2.log("HurdlHook  ", address(d.hook));
        console2.log("poolId     ");
        console2.logBytes32(PoolId.unwrap(d.key.toId()));
    }

    function _write(Deployed memory d, IPoolManager pm) internal {
        string memory o = "deployment";
        vm.serializeUint(o, "chainId", block.chainid);
        vm.serializeAddress(o, "poolManager", address(pm));
        vm.serializeAddress(o, "tETH", d.tETH);
        vm.serializeAddress(o, "tUSD", d.tUSD);
        vm.serializeAddress(o, "currency0", Currency.unwrap(d.key.currency0));
        vm.serializeAddress(o, "currency1", Currency.unwrap(d.key.currency1));
        vm.serializeAddress(o, "hook", address(d.hook));
        vm.serializeAddress(o, "lens", address(d.lens));
        vm.serializeAddress(o, "swapRouter", address(d.swapRouter));
        vm.serializeAddress(o, "liquidityRouter", address(d.liquidityRouter));
        vm.serializeInt(o, "startTick", d.startTick);
        vm.serializeUint(o, "deployBlock", block.number);
        // Filled in by DeployReactive and DeployCallback, which can only replace existing keys.
        vm.serializeAddress(o, "reactive", address(0));
        vm.serializeAddress(o, "callback", address(0));
        string memory json = vm.serializeBytes32(o, "poolId", PoolId.unwrap(d.key.toId()));
        vm.writeJson(json, _path());
    }

    function _path() internal view returns (string memory) {
        return string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json");
    }
}

import { createPublicClient, defineChain, http, parseAbi, type Address } from "viem";

/** Live deployment, mirrored from contracts/deployments/1301.json. */
export const ADDR = {
  hook: "0x8d1Eb642C42054e9C11c5b44341392Cac077d080",
  lens: "0xbB303Db4a44D3026D6230021653183793BB6b128",
  callback: "0x27DCc575Db7D8dD22A87581d8133379FdFd4dAce",
  reactive: "0xd4C5eAd9af3a95c4DC2630A792690759168395C0",
  swapRouter: "0x9d3dC17781dfd0a4230dD98BE0360D1c8903b451",
  /** currency0 */
  tETH: "0x8768fa525eFf602B4cc1a907C3078243Da7b445c",
  /** currency1 */
  tUSD: "0xe545B35Bc0182F00563fEA9C4B0EBddc17791c7A",
} as const satisfies Record<string, Address>;

export const TICK_SPACING = 60;
export const EXPLORER = "https://sepolia.uniscan.xyz";
export const LASNA_EXPLORER = "https://lasna.reactscan.net";
export const LOG_INDEX = process.env.NEXT_PUBLIC_LOG_INDEX ?? "https://unichain-sepolia.blockscout.com/api/v2";
export const RPC_URL = process.env.NEXT_PUBLIC_RPC_URL ?? "https://sepolia.unichain.org";

export const unichainSepolia = defineChain({
  id: 1301,
  name: "Unichain Sepolia",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [RPC_URL] } },
  blockExplorers: { default: { name: "Uniscan", url: EXPLORER } },
  contracts: { multicall3: { address: "0xcA11bde05977b3631167028862bE2a173976CA11" } },
  testnet: true,
});

const lasna = defineChain({
  id: 5318007,
  name: "Reactive Lasna",
  nativeCurrency: { name: "lREACT", symbol: "lREACT", decimals: 18 },
  rpcUrls: { default: { http: ["https://lasna-rpc.rnk.dev/"] } },
});

export const client = createPublicClient({ chain: unichainSepolia, transport: http(RPC_URL) });
export const lasnaClient = createPublicClient({ chain: lasna, transport: http() });

const CONFIG =
  "struct Config { address manager; address sentinel; address depositGate; uint16 performanceFeeBps; uint16 rebalanceCostToleranceBps; uint24 minWidth; uint24 maxCenterDeviation; uint24 maxSpotDeviation; uint32 minRebalanceInterval; uint32 twapWindow; uint32 freezeDuration; }";

export const hookAbi = parseAbi([
  CONFIG,
  "struct RebalanceParams { int24 tickLower; int24 tickUpper; int256 swapAmountSpecified; bool zeroForOne; uint160 sqrtPriceLimitX96; }",
  "function config() view returns (Config)",
  "function pendingConfig() view returns (Config, uint64 eta)",
  "function owner() view returns (address)",
  "function timelockDelay() view returns (uint32)",
  "function balanceOf(address) view returns (uint256)",
  "function deposit(uint256 amount0Max, uint256 amount1Max, uint256 minShares, address to) returns (uint256 shares, uint256 amount0, uint256 amount1)",
  "function withdraw(uint256 shares, uint256 amount0Min, uint256 amount1Min, address to) returns (uint256 amount0, uint256 amount1)",
  "function checkpoint() returns (bool ok)",
  "function rebalance(RebalanceParams params)",
  "function unfreezeManager()",
  "function proposeConfig(Config config_)",
  "function executeConfig()",
  "function cancelConfig()",
  "event Deposited(address indexed sender, address indexed to, uint256 shares, uint256 amount0, uint256 amount1)",
  "event Withdrawn(address indexed owner, address indexed to, uint256 shares, uint256 amount0, uint256 amount1, bool feeSettled)",
  "event Checkpointed(uint256 nav, uint256 hodl, uint256 alphaIndex, uint256 highWaterMark, uint256 feeShares)",
  "event FeeDeferred(int24 spotTick, int24 referenceTick)",
  "event Rebalanced(int24 oldTickLower, int24 oldTickUpper, int24 newTickLower, int24 newTickUpper, uint128 liquidity, uint256 cost, uint256 allowance)",
  "event DeRisked(address indexed sentinel, uint64 frozenUntil)",
  "event ManagerUnfrozen()",
  "event ConfigProposed(Config config, uint64 eta)",
  "event ConfigExecuted(Config config)",
  "event ConfigCancelled(address indexed by)",
  "error ReferenceUnavailable()",
  "error SpotDeviatesFromReference(int24 spotTick, int24 referenceTick)",
  "error NotManager()",
  "error NotSentinel()",
  "error ManagerIsFrozen(uint64 until)",
  "error RangeTooNarrow(uint256 width, uint256 minWidth)",
  "error RebalanceTooSoon(uint64 nextAllowed)",
  "error RangeOffCenter(int24 center, int24 referenceTick)",
  "error RebalanceTooCostly(uint256 cost, uint256 allowance)",
  "error InvalidRange()",
  "error InvalidConfig()",
  "error InsufficientIdle()",
  "error Slippage()",
  "error ZeroShares()",
  "error NothingToDeposit()",
  "error GateRejected(address account)",
  "error NoPendingConfig()",
  "error TimelockActive(uint64 eta)",
  "error OwnableUnauthorizedAccount(address account)",
  "error ERC20InsufficientBalance(address sender, uint256 balance, uint256 needed)",
]);

export const lensAbi = parseAbi([
  "struct Snapshot { bool referenceOk; int24 referenceTick; int24 spotTick; int24 tickLower; int24 tickUpper; uint128 liquidity; uint256 holdings0; uint256 holdings1; uint256 basket0; uint256 basket1; uint256 nav; uint256 hodl; uint256 alphaIndex; uint256 highWaterMark; uint256 feeBudget; uint256 totalSupply; uint64 lastRebalance; uint64 frozenUntil; }",
  "function snapshot(address hook) view returns (Snapshot)",
  "function previewDeposit(address hook, uint256 amount0Max, uint256 amount1Max) view returns (uint256 shares, uint256 amount0, uint256 amount1)",
]);

export const callbackAbi = parseAbi([
  "function owner() view returns (address)",
  "function minDeviationTicks() view returns (uint256)",
  "function ownerDeRisk()",
]);

export const reactiveAbi = parseAbi([
  "function cronTopic() view returns (uint256)",
  "function checkpointsRequested() view returns (uint256)",
  "function deRisksRequested() view returns (uint256)",
  "function moveThresholdTicks() view returns (uint24)",
  "function windowBlocks() view returns (uint64)",
]);

export const tokenAbi = parseAbi([
  "function balanceOf(address) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function approve(address spender, uint256 amount) returns (bool)",
  "function mint(address to, uint256 value)",
]);

export const swapRouterAbi = parseAbi([
  "struct PoolKey { address currency0; address currency1; uint24 fee; int24 tickSpacing; address hooks; }",
  "struct SwapParams { bool zeroForOne; int256 amountSpecified; uint160 sqrtPriceLimitX96; }",
  "struct TestSettings { bool takeClaims; bool settleUsingBurn; }",
  "function swap(PoolKey key, SwapParams params, TestSettings testSettings, bytes hookData) payable returns (int256)",
]);

export const POOL_KEY = { currency0: ADDR.tETH, currency1: ADDR.tUSD, fee: 3000, tickSpacing: TICK_SPACING, hooks: ADDR.hook } as const;

export const CRON_NAMES: Record<string, string> = {
  "0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70": "Cron100 · about every 2 min",
  "0xe20b31294d84c3661ddc8f423abb9c70310d0cf172aa2714ead78029b325e3f4": "Cron1000 · about every 17 min",
  "0xd214e1d84db704ed42d37f538ea9bf71e44ba28bc1cc088b2f5deca654677a56": "Cron10000 · about every 3 h",
};

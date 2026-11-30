// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "@reactive/src/base/AbstractReactive.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";

/// @title HurdlReactive
/// @notice Runs on Reactive Network and automates a Hurdl vault on Unichain.
///
/// Two subscriptions drive two callbacks:
///   1. A CRON tick requests a `checkpoint`, which collects swap fees and settles the
///      performance fee on a fixed cadence instead of only when someone deposits or exits.
///   2. Every Swap the PoolManager emits for the vault's pool feeds a move detector. When the
///      price travels more than `moveThresholdTicks` within `windowBlocks`, it requests a
///      `deRisk`. The callback contract on Unichain re-checks the move on-chain before acting.
///
/// The detector runs here, off the vault's chain, so the hook pays nothing on every swap for
/// a signal it rarely needs.
contract HurdlReactive is AbstractReactive {
    /// @notice Source of Reactive Network's CRON events.
    address internal constant CRON_SOURCE = 0x0000000000000000000000000000000000fffFfF;
    /// @notice topic0 of v4 PoolManager's
    /// Swap(PoolId indexed, address indexed, int128, int128, uint160, uint128, int24, uint24).
    uint256 public constant SWAP_TOPIC = uint256(keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)"));
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000;

    address public immutable owner;
    uint256 public immutable originChainId;
    address public immutable poolManager;
    uint24 public immutable moveThresholdTicks;
    uint64 public immutable windowBlocks;
    uint64 public immutable cooldownBlocks;

    /// @notice topic0 of the CRON cadence being followed. Cron bills on every tick, so the owner
    /// can slow it down when funds are short.
    uint256 public cronTopic;
    address public callback;
    bytes32 public poolId;

    /// @notice Tick range seen in the current window and the one before it. Origin blocks are
    /// cut into windows of `windowBlocks`, so together they cover at least one full window.
    uint256 public window;
    int24 public curMin;
    int24 public curMax;
    int24 public prevMin;
    int24 public prevMax;
    /// @notice The price in force since the last swap, however long ago that was.
    int24 public lastTick;
    uint256 public lastTriggerBlock;

    uint256 public checkpointsRequested;
    uint256 public deRisksRequested;

    event Configured(address callback, bytes32 poolId, int24 startTick);
    event CronChanged(uint256 cronTopic);
    event CheckpointRequested(uint256 cronNumber);
    event DeRiskRequested(int24 fromTick, int24 toTick, uint256 moveTicks, uint256 originBlock);

    error OnlyOwner();
    error AlreadyConfigured();
    error InvalidWindow();

    /// @param originChainId_ Chain the vault lives on (Unichain Sepolia: 1301).
    /// @param poolManager_ v4 PoolManager on that chain.
    /// @param cronTopic_ topic0 of the CRON cadence to follow, e.g. Cron1000 (~17 minutes).
    constructor(
        uint256 originChainId_,
        address poolManager_,
        uint256 cronTopic_,
        uint24 moveThresholdTicks_,
        uint64 windowBlocks_,
        uint64 cooldownBlocks_
    ) payable {
        if (windowBlocks_ == 0) revert InvalidWindow();
        owner = msg.sender;
        originChainId = originChainId_;
        poolManager = poolManager_;
        cronTopic = cronTopic_;
        moveThresholdTicks = moveThresholdTicks_;
        windowBlocks = windowBlocks_;
        cooldownBlocks = cooldownBlocks_;
        SYSTEM.subscribe(block.chainid, CRON_SOURCE, cronTopic_, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    /// @notice Point the contract at the callback contract and the vault's pool, once.
    /// @dev Separate from the constructor because the callback contract on Unichain is deployed
    /// after this one: it needs this contract's address to authenticate callbacks.
    /// @param startTick The pool's tick now, so even the first swap has a price to be measured
    /// against.
    function configure(address callback_, bytes32 poolId_, int24 startTick) external {
        if (msg.sender != owner) revert OnlyOwner();
        if (callback != address(0)) revert AlreadyConfigured();
        callback = callback_;
        poolId = poolId_;
        _resetRange(startTick);
        SYSTEM.subscribe(originChainId, poolManager, SWAP_TOPIC, uint256(poolId_), REACTIVE_IGNORE, REACTIVE_IGNORE);
        emit Configured(callback_, poolId_, startTick);
    }

    /// @notice Follow a different CRON cadence.
    function setCron(uint256 cronTopic_) external {
        if (msg.sender != owner) revert OnlyOwner();
        SYSTEM.unsubscribe(block.chainid, CRON_SOURCE, cronTopic, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(block.chainid, CRON_SOURCE, cronTopic_, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        cronTopic = cronTopic_;
        emit CronChanged(cronTopic_);
    }

    /// @notice Take back unspent funds, for example when moving to a new version.
    function withdraw(uint256 amount) external {
        if (msg.sender != owner) revert OnlyOwner();
        _pay(payable(owner), amount);
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log) external onlySystem {
        if (callback == address(0)) return;

        if (log.contractAddress == CRON_SOURCE && log.topic0 == cronTopic) {
            checkpointsRequested++;
            _request(abi.encodeWithSignature("checkpoint(address)", address(0)));
            emit CheckpointRequested(log.data.length >= 32 ? abi.decode(log.data, (uint256)) : 0);
            return;
        }

        if (
            log.chainId == originChainId && log.contractAddress == poolManager && log.topic0 == SWAP_TOPIC
                && bytes32(log.topic1) == poolId
        ) {
            (,,,, int24 tick,) = abi.decode(log.data, (int128, int128, uint160, uint128, int24, uint24));
            _onSwap(tick, log.blockNumber);
        }
    }

    /// @dev Measures each swap against the highest and lowest tick of the current and previous
    /// windows. A window opens at the last known price, not at the price of its first swap: a
    /// quiet spell must not let a crash made by one swap become its own baseline.
    function _onSwap(int24 tick, uint256 blockNumber) internal {
        uint256 w = blockNumber / windowBlocks;
        if (w > window) {
            // After a gap of more than one window, the last price is all the previous one saw.
            (prevMin, prevMax) = w == window + 1 ? (curMin, curMax) : (lastTick, lastTick);
            (curMin, curMax) = (lastTick, lastTick);
            window = w;
        }

        int24 low = prevMin < curMin ? prevMin : curMin;
        int24 high = prevMax > curMax ? prevMax : curMax;
        int256 drop = int256(high) - int256(tick);
        int256 rise = int256(tick) - int256(low);
        (int24 from, uint256 move) = drop >= rise ? (high, _positive(drop)) : (low, _positive(rise));

        if (tick < curMin) curMin = tick;
        if (tick > curMax) curMax = tick;
        lastTick = tick;

        if (move < moveThresholdTicks) return;
        if (lastTriggerBlock != 0 && blockNumber < lastTriggerBlock + cooldownBlocks) return;

        lastTriggerBlock = blockNumber;
        deRisksRequested++;
        _request(abi.encodeWithSignature("deRisk(address,int24,int24,uint256)", address(0), from, tick, move));
        emit DeRiskRequested(from, tick, move, blockNumber);
        _resetRange(tick);
    }

    function _resetRange(int24 tick) internal {
        (curMin, curMax, prevMin, prevMax, lastTick) = (tick, tick, tick, tick, tick);
    }

    function _positive(int256 x) internal pure returns (uint256) {
        return x > 0 ? uint256(x) : 0;
    }

    /// @dev The first argument of every payload is a placeholder. Reactive Network overwrites
    /// it with this contract's address, which the callback contract checks.
    function _request(bytes memory payload) internal {
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: originChainId,
                recipient: callback,
                gasLimit: CALLBACK_GAS_LIMIT,
                payload: payload
            })
        );
    }
}

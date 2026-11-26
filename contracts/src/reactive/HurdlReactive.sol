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
    uint256 public immutable cronTopic;
    uint24 public immutable moveThresholdTicks;
    uint64 public immutable windowBlocks;
    uint64 public immutable cooldownBlocks;

    address public callback;
    bytes32 public poolId;

    bool public anchored;
    int24 public anchorTick;
    uint256 public anchorBlock;
    uint256 public lastTriggerBlock;

    uint256 public checkpointsRequested;
    uint256 public deRisksRequested;

    event Configured(address callback, bytes32 poolId);
    event CheckpointRequested(uint256 cronNumber);
    event DeRiskRequested(int24 fromTick, int24 toTick, uint256 moveTicks, uint256 originBlock);

    error OnlyOwner();
    error AlreadyConfigured();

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
    function configure(address callback_, bytes32 poolId_) external {
        if (msg.sender != owner) revert OnlyOwner();
        if (callback != address(0)) revert AlreadyConfigured();
        callback = callback_;
        poolId = poolId_;
        SYSTEM.subscribe(originChainId, poolManager, SWAP_TOPIC, uint256(poolId_), REACTIVE_IGNORE, REACTIVE_IGNORE);
        emit Configured(callback_, poolId_);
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

    /// @dev Measures each swap's tick against an anchor that resets once per window. A move
    /// past the threshold inside the window requests one de-risk, then waits out the cooldown.
    function _onSwap(int24 tick, uint256 blockNumber) internal {
        if (!anchored || blockNumber > anchorBlock + windowBlocks) {
            anchored = true;
            anchorTick = tick;
            anchorBlock = blockNumber;
            return;
        }

        int256 d = int256(tick) - int256(anchorTick);
        uint256 move = uint256(d >= 0 ? d : -d);
        if (move < moveThresholdTicks) return;
        if (lastTriggerBlock != 0 && blockNumber < lastTriggerBlock + cooldownBlocks) return;

        lastTriggerBlock = blockNumber;
        deRisksRequested++;
        _request(abi.encodeWithSignature("deRisk(address,int24,int24,uint256)", address(0), anchorTick, tick, move));
        emit DeRiskRequested(anchorTick, tick, move, blockNumber);

        anchorTick = tick;
        anchorBlock = blockNumber;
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

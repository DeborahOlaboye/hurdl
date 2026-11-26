// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {IHurdlHook} from "../interfaces/IHurdlHook.sol";

/// @title HurdlCallback
/// @notice Receives Reactive Network callbacks on Unichain and relays them to a Hurdl vault.
/// It is the vault's sentinel.
///
/// A de-risk request is a signal, not an order. Before pulling liquidity this contract checks
/// on-chain that spot is still far from the vault's reference price. A stale or faulty signal
/// is therefore skipped, and even an obeyed one can only make the vault passive: the sentinel
/// role has no power to move funds anywhere.
///
/// Every relay is wrapped in try/catch. Reactive bills failed callbacks too, so a call the hook
/// rejects should cost gas once, not keep failing.
contract HurdlCallback is AbstractCallback {
    /// @notice Gas a relay must have before calling the hook. A checkpoint costs about 200k and
    /// a de-risk about 280k. Without this floor, a callback sent with too little gas would run
    /// the hook out of gas inside the try, land in the catch, and report success while doing
    /// nothing. Gas estimators converge on exactly that limit.
    uint256 public constant MIN_CHECKPOINT_GAS = 300_000;
    uint256 public constant MIN_DERISK_GAS = 400_000;

    IHurdlHook public immutable hook;
    address public immutable owner;
    uint256 public minDeviationTicks;

    event CheckpointRelayed(bool referenceOk);
    event CheckpointFailed();
    event DeRiskRelayed(int24 fromTick, int24 toTick, uint256 signalMoveTicks, uint256 onchainDeviationTicks);
    event DeRiskSkipped(int24 fromTick, int24 toTick, uint256 signalMoveTicks, uint256 onchainDeviationTicks);
    event DeRiskFailed();
    event MinDeviationUpdated(uint256 minDeviationTicks);

    error OnlyOwner();
    error InsufficientGas(uint256 available, uint256 required);

    /// @param callbackProxy Reactive's callback proxy on this chain.
    /// @param reactiveContract The HurdlReactive contract allowed to send callbacks.
    constructor(IPayable callbackProxy, address reactiveContract, IHurdlHook hook_, uint256 minDeviationTicks_)
        payable
        AbstractCallback(callbackProxy, reactiveContract)
    {
        hook = hook_;
        owner = msg.sender;
        minDeviationTicks = minDeviationTicks_;
    }

    function checkpoint(address sender) external onlyServiceProvider onlyCallbackSender(sender) {
        if (gasleft() < MIN_CHECKPOINT_GAS) revert InsufficientGas(gasleft(), MIN_CHECKPOINT_GAS);
        try hook.checkpoint() returns (bool ok) {
            emit CheckpointRelayed(ok);
        } catch {
            emit CheckpointFailed();
        }
    }

    function deRisk(address sender, int24 fromTick, int24 toTick, uint256 moveTicks)
        external
        onlyServiceProvider
        onlyCallbackSender(sender)
    {
        (bool ok, uint256 deviation) = hook.spotTwapDeviation();
        if (!ok || deviation < minDeviationTicks) {
            emit DeRiskSkipped(fromTick, toTick, moveTicks, deviation);
            return;
        }
        if (gasleft() < MIN_DERISK_GAS) revert InsufficientGas(gasleft(), MIN_DERISK_GAS);
        try hook.deRisk() {
            emit DeRiskRelayed(fromTick, toTick, moveTicks, deviation);
        } catch {
            emit DeRiskFailed();
        }
    }

    /// @notice Manual fallback, for when callbacks are delayed.
    function ownerDeRisk() external {
        if (msg.sender != owner) revert OnlyOwner();
        hook.deRisk();
    }

    function setMinDeviation(uint256 minDeviationTicks_) external {
        if (msg.sender != owner) revert OnlyOwner();
        minDeviationTicks = minDeviationTicks_;
        emit MinDeviationUpdated(minDeviationTicks_);
    }

    /// @notice Pay any debt owed to the callback proxy out of this contract's balance.
    function coverDebt() external {
        _coverDebt();
    }
}

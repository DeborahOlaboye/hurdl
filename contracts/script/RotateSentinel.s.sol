// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {HurdlHook} from "../src/HurdlHook.sol";

/// @notice Makes the recorded callback contract the vault's sentinel through the timelock.
/// Every other setting is carried over unchanged.
///
///   forge script script/RotateSentinel.s.sol --sig "propose()" --rpc-url unichain_sepolia --broadcast ...
///   forge script script/RotateSentinel.s.sol --sig "execute()" --rpc-url unichain_sepolia --broadcast ...
contract RotateSentinel is Script {
    function propose() external {
        (HurdlHook hook, address callback) = _load();
        HurdlHook.Config memory c = hook.config();
        require(c.sentinel != callback, "already the sentinel");
        c.sentinel = callback;
        vm.startBroadcast();
        hook.proposeConfig(c);
        vm.stopBroadcast();
    }

    /// @dev Refuses to run if the queued change is anything other than the recorded callback.
    function execute() external {
        (HurdlHook hook, address callback) = _load();
        (HurdlHook.Config memory pending,) = hook.pendingConfig();
        HurdlHook.Config memory c = hook.config();
        c.sentinel = callback;
        require(keccak256(abi.encode(pending)) == keccak256(abi.encode(c)), "unexpected pending config");
        vm.startBroadcast();
        hook.executeConfig();
        vm.stopBroadcast();
        console2.log("sentinel", hook.config().sentinel);
    }

    function _load() internal view returns (HurdlHook hook, address callback) {
        string memory json =
            vm.readFile(string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json"));
        hook = HurdlHook(vm.parseJsonAddress(json, ".hook"));
        callback = vm.parseJsonAddress(json, ".callback");
    }
}

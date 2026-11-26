// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script} from "forge-std/Script.sol";
import {HurdlReactive} from "../src/reactive/HurdlReactive.sol";

/// @notice Step 4 of 4. Points the reactive contract at the callback contract and subscribes it
/// to the vault pool's swaps. Run against Lasna.
///
///   forge script script/ConfigureReactive.s.sol --rpc-url lasna --broadcast --private-key $PK
contract ConfigureReactive is Script {
    function run() external {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/deployments/1301.json"));
        HurdlReactive rc = HurdlReactive(payable(vm.parseJsonAddress(json, ".reactive")));
        address callback = vm.parseJsonAddress(json, ".callback");
        bytes32 poolId = vm.parseJsonBytes32(json, ".poolId");

        vm.startBroadcast();
        rc.configure(callback, poolId);
        vm.stopBroadcast();
    }
}

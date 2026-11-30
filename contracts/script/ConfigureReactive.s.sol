// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script} from "forge-std/Script.sol";
import {HurdlReactive} from "../src/reactive/HurdlReactive.sol";

/// @notice Step 4 of 4. Points the reactive contract at the callback contract and subscribes it
/// to the vault pool's swaps. Run against Lasna.
///
/// START_TICK is the pool's current tick, read from Unichain by the caller because this script
/// runs against Lasna. It is required: a wrong baseline would misfire on the first swap.
///
///   START_TICK=80040 forge script script/ConfigureReactive.s.sol --rpc-url lasna --broadcast --private-key $PK
contract ConfigureReactive is Script {
    function run() external {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/deployments/1301.json"));
        HurdlReactive rc = HurdlReactive(payable(vm.parseJsonAddress(json, ".reactive")));
        address callback = vm.parseJsonAddress(json, ".callback");
        bytes32 poolId = vm.parseJsonBytes32(json, ".poolId");

        int24 startTick = int24(vm.envInt("START_TICK"));

        vm.startBroadcast();
        rc.configure(callback, poolId, startTick);
        vm.stopBroadcast();
    }
}

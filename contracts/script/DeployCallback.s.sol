// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {HurdlCallback} from "../src/reactive/HurdlCallback.sol";
import {IHurdlHook} from "../src/interfaces/IHurdlHook.sol";

interface ISentinelInit {
    function initSentinel(address sentinel) external;
}

/// @notice Step 3 of 4. Deploys the callback contract on Unichain Sepolia, funds it to pay for
/// callbacks, and makes it the vault's sentinel.
///
///   forge script script/DeployCallback.s.sol --rpc-url unichain_sepolia --broadcast --private-key $PK
contract DeployCallback is Script {
    address internal constant UNICHAIN_SEPOLIA_CALLBACK_PROXY = 0x775c9B990ADe401060B78D0e98684eEf8d2466C1;

    function run() external returns (HurdlCallback cb) {
        string memory path = string.concat(vm.projectRoot(), "/deployments/", vm.toString(block.chainid), ".json");
        string memory json = vm.readFile(path);
        address hook = vm.parseJsonAddress(json, ".hook");
        address reactive = vm.parseJsonAddress(json, ".reactive");

        address proxy = vm.envOr("CALLBACK_PROXY", UNICHAIN_SEPOLIA_CALLBACK_PROXY);
        uint256 minDeviation = vm.envOr("MIN_DEVIATION_TICKS", uint256(100));
        uint256 funding = vm.envOr("CALLBACK_FUNDING", uint256(0.002 ether));

        vm.startBroadcast();
        cb = new HurdlCallback{value: funding}(IPayable(payable(proxy)), reactive, IHurdlHook(hook), minDeviation);
        ISentinelInit(hook).initSentinel(address(cb));
        vm.stopBroadcast();

        vm.writeJson(string.concat('"', vm.toString(address(cb)), '"'), path, ".callback");
        console2.log("HurdlCallback", address(cb));
    }
}

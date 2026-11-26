// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {HurdlReactive} from "../src/reactive/HurdlReactive.sol";

/// @notice Step 2 of 4. Deploys the reactive contract on Reactive Lasna and funds it in lREACT.
///
///   forge script script/DeployReactive.s.sol --rpc-url lasna --broadcast --private-key $PK
///
/// Reads the Unichain deployment record for the PoolManager address.
contract DeployReactive is Script {
    uint256 internal constant UNICHAIN_SEPOLIA = 1301;
    /// Cron1000: every 1,000 Reactive blocks, about 17 minutes. Billed on every tick.
    uint256 internal constant CRON1000 = 0xe20b31294d84c3661ddc8f423abb9c70310d0cf172aa2714ead78029b325e3f4;

    function run() external returns (HurdlReactive rc) {
        string memory json = vm.readFile(_unichainRecord());
        address pm = vm.parseJsonAddress(json, ".poolManager");

        uint256 cronTopic = vm.envOr("CRON_TOPIC", CRON1000);
        uint24 threshold = uint24(vm.envOr("MOVE_THRESHOLD_TICKS", uint256(150)));
        uint64 window = uint64(vm.envOr("MOVE_WINDOW_BLOCKS", uint256(120)));
        uint64 cooldown = uint64(vm.envOr("COOLDOWN_BLOCKS", uint256(600)));
        uint256 funding = vm.envOr("REACTIVE_FUNDING", uint256(1 ether));

        vm.startBroadcast();
        rc = new HurdlReactive{value: funding}(UNICHAIN_SEPOLIA, pm, cronTopic, threshold, window, cooldown);
        vm.stopBroadcast();

        vm.writeJson(string.concat('"', vm.toString(address(rc)), '"'), _unichainRecord(), ".reactive");
        console2.log("HurdlReactive", address(rc));
    }

    function _unichainRecord() internal view returns (string memory) {
        return string.concat(vm.projectRoot(), "/deployments/", vm.toString(UNICHAIN_SEPOLIA), ".json");
    }
}

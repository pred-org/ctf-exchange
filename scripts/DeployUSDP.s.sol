// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import { Script } from "forge-std/Script.sol";
import { USDP } from "../src/USDP.sol";

/// @title DeployUSDP
/// @notice Script to deploy the USDP token contract
/// @author Polymarket
contract DeployUSDP is Script {
    /// @notice Deploys the USDP contract
    /// @param owner - The owner address for the USDP token
    function deployUSDP(address owner) public returns (address usdp) {
        vm.startBroadcast();

        USDP token = new USDP(owner);

        vm.stopBroadcast();

        usdp = address(token);
    }

    /// @notice Deploys the USDP contract with the deployer as owner
    function deployUSDP() public returns (address usdp) {
        return deployUSDP(msg.sender);
    }
}

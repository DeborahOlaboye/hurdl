// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IDepositGate} from "../interfaces/IDepositGate.sol";

/// @notice Deposit gate for a whitelisted vault, such as a strategy open only to KYC'd LPs.
/// The owner adds and removes accounts; removal stops new deposits and share transfers to
/// that account but never blocks its withdrawal.
contract AllowlistGate is IDepositGate, Ownable2Step {
    mapping(address account => bool) public allowed;

    event AllowlistUpdated(address indexed account, bool allowed);

    constructor(address owner_) Ownable(owner_) {}

    function setAllowed(address[] calldata accounts, bool isAllowed_) external onlyOwner {
        for (uint256 i = 0; i < accounts.length; i++) {
            allowed[accounts[i]] = isAllowed_;
            emit AllowlistUpdated(accounts[i], isAllowed_);
        }
    }

    function isAllowed(address account) external view returns (bool) {
        return allowed[account];
    }
}

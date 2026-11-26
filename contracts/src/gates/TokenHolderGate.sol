// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IDepositGate} from "../interfaces/IDepositGate.sol";

interface IBalanceOf {
    function balanceOf(address account) external view returns (uint256);
}

/// @notice Deposit gate that admits holders of a token: an ERC-20 above a minimum balance, or
/// any ERC-721 such as a membership pass or a soulbound credential.
contract TokenHolderGate is IDepositGate {
    IBalanceOf public immutable token;
    uint256 public immutable minBalance;

    constructor(address token_, uint256 minBalance_) {
        token = IBalanceOf(token_);
        minBalance = minBalance_ == 0 ? 1 : minBalance_;
    }

    function isAllowed(address account) external view returns (bool) {
        return token.balanceOf(account) >= minBalance;
    }
}

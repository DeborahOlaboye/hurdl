// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Decides who may deposit into a Hurdl vault and who may receive its shares.
/// @dev Consulted on deposits and share transfers only. Withdrawals never ask the gate, so a
/// gate that breaks, or revokes someone, cannot trap funds.
interface IDepositGate {
    function isAllowed(address account) external view returns (bool);
}

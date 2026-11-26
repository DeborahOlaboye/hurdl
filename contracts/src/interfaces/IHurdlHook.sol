// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The slice of HurdlHook that automation calls into.
/// @dev Kept free of v4-core imports on purpose. The Reactive Network callback contract
/// compiles with Solidity 0.8.29+, and v4-core's PoolManager pins 0.8.26, so anything the
/// callback imports must not pull PoolManager into its compilation unit.
interface IHurdlHook {
    /// @notice Collect swap fees and settle the performance fee. Permissionless.
    /// @return ok False when the reference price is not yet available; fees are still collected.
    function checkpoint() external returns (bool ok);

    /// @notice Pull all liquidity into idle balances and freeze the manager. Sentinel only.
    function deRisk() external;

    /// @notice Distance in ticks between the spot price and the reference price.
    function spotTwapDeviation() external view returns (bool ok, uint256 deviationTicks);
}

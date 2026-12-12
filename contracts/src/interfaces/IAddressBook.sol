// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IAddressBook
/// @notice Registry of module addresses. Admin (Safe) is the owner.
interface IAddressBook {
    error ModuleNotSet(bytes32 key);
    error ZeroAddress();

    event ModuleSet(bytes32 indexed key, address indexed previous, address indexed current);

    /// @notice Admin address (Admin Safe).
    function admin() external view returns (address);

    /// @notice Returns the module address. Reverts with ModuleNotSet if unset.
    function getModule(bytes32 key) external view returns (address);

    /// @notice Sets a module address. Admin only.
    function setModule(bytes32 key, address module) external;
}

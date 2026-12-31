// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {IExecutionControl} from "./IExecutionControl.sol";

/// @title IAddressBook
/// @notice Registry of module addresses. Admin (Safe) is the owner.
interface IAddressBook is IExecutionControl {
    error ModuleNotSet(bytes32 key);
    error ZeroAddress();
    error AlreadyRegistered(bytes32 key);
    error StaleModule(bytes32 key, address expected, address actual);
    error IncompatibleModule(address module);
    error ModuleHasHistory(address module);

    event ModuleSet(bytes32 indexed key, address indexed previous, address indexed current);

    /// @notice Admin address (Admin Safe).
    function admin() external view returns (address);

    /// @notice Returns the module address. Reverts with ModuleNotSet if unset.
    function getModule(bytes32 key) external view returns (address);

    /// @notice Replaces a reference registry without changing its backing store.
    function replaceReferenceRegistry(address expected, address next) external;

    /// @notice Compare-and-swap of an empty issuance pair in a single transaction.
    function replaceIssuanceModules(
        address expectedRegistry,
        address expectedManager,
        address registry,
        address manager
    ) external;

    /// @notice Initial registration only. Replacement requires an explicit migration path.
    function setModule(bytes32 key, address module) external;
}

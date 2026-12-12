// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

/// @title Roles
/// @notice Role identifiers stored in RoleRegistry. VVB is not a global role:
///         it is an accreditation per (tokenId, standardId).
library Roles {
    bytes32 internal constant PROPONENT = keccak256("CarbonCore.Role.PROPONENT");
    bytes32 internal constant EXPERT = keccak256("CarbonCore.Role.EXPERT");
    bytes32 internal constant BUYER = keccak256("CarbonCore.Role.BUYER");
}

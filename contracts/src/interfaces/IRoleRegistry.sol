// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IRoleRegistry
/// @notice Role applications and VVB accreditation. All decisions are made by Admin.
///         Lifecycle: APPLIED -> APPROVED | REJECTED; APPROVED -> REVOKED.
interface IRoleRegistry {
    enum RoleStatus {
        NONE,
        APPLIED,
        APPROVED,
        REJECTED,
        REVOKED
    }

    error UnknownRole(bytes32 role);
    error UnknownStandard(uint256 standardId);
    error InvalidRoleStatus(uint256 tokenId, bytes32 role, RoleStatus current);
    error InvalidAccreditationStatus(uint256 tokenId, uint256 standardId, RoleStatus current);

    event RoleStatusChanged(uint256 indexed tokenId, bytes32 indexed role, RoleStatus from, RoleStatus to);
    event AccreditationStatusChanged(
        uint256 indexed tokenId, uint256 indexed standardId, RoleStatus from, RoleStatus to
    );

    function applyForRole(uint256 tokenId, bytes32 role, bytes32 applicationHash) external;

    function approveRole(uint256 tokenId, bytes32 role) external;

    function rejectRole(uint256 tokenId, bytes32 role, bytes32 reasonHash) external;

    function revokeRole(uint256 tokenId, bytes32 role, bytes32 reasonHash) external;

    function applyForAccreditation(uint256 tokenId, uint256 standardId, bytes32 applicationHash) external;

    function approveAccreditation(uint256 tokenId, uint256 standardId) external;

    function rejectAccreditation(uint256 tokenId, uint256 standardId, bytes32 reasonHash) external;

    function revokeAccreditation(uint256 tokenId, uint256 standardId, bytes32 reasonHash) external;

    function roleStatus(uint256 tokenId, bytes32 role) external view returns (RoleStatus);

    function accreditationStatus(uint256 tokenId, uint256 standardId) external view returns (RoleStatus);

    /// @notice True if the role is APPROVED.
    function hasRole(uint256 tokenId, bytes32 role) external view returns (bool);

    /// @notice True if the VVB accreditation for the standard is APPROVED.
    function isAccreditedVvb(uint256 tokenId, uint256 standardId) external view returns (bool);
}

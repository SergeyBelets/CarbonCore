// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IStandardsRegistry
/// @notice Open, Admin-managed registry of standards. A standard is a set of required
///         document types plus methodologies; VVBs are accredited per standard in RoleRegistry.
interface IStandardsRegistry {
    error ZeroId();
    error UnknownStandard(uint256 standardId);
    error InactiveDocumentType(uint256 documentTypeId);

    event StandardSet(uint256 indexed standardId, bool active, string name, uint256[] requiredDocumentTypes);
    event MethodologySet(uint256 indexed standardId, uint256 indexed methodologyId, bool active, string name);

    function setStandard(
        uint256 standardId,
        bool active,
        string calldata name,
        uint256[] calldata requiredDocumentTypes
    ) external;

    function setMethodology(uint256 standardId, uint256 methodologyId, bool active, string calldata name) external;

    function standardExists(uint256 standardId) external view returns (bool);

    function isActiveStandard(uint256 standardId) external view returns (bool);

    function isActiveMethodology(uint256 standardId, uint256 methodologyId) external view returns (bool);

    /// @notice Document types required for a VVB request (ONBOARDED -> VVB_REQUESTED).
    function requiredDocumentTypes(uint256 standardId) external view returns (uint256[] memory);
}

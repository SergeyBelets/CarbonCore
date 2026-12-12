// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IReferenceRegistry
/// @notice Admin-managed reference data: document types, accepted stablecoins, treasury.
interface IReferenceRegistry {
    error ZeroId();
    error ZeroAddress();
    error InactiveDocumentType(uint256 documentTypeId);
    error TreasuryNotSet();

    event DocumentTypeSet(uint256 indexed documentTypeId, bool active, string name);
    event OnboardingDocumentTypesSet(uint256[] documentTypeIds);
    event StablecoinSet(address indexed token, bool accepted);
    event TreasurySet(address indexed previous, address indexed current);

    function setDocumentType(uint256 documentTypeId, bool active, string calldata name) external;

    /// @notice Base document set required to submit a territory (DRAFT -> SUBMITTED).
    function setOnboardingDocumentTypes(uint256[] calldata documentTypeIds) external;

    function setStablecoin(address token, bool accepted) external;

    function setTreasury(address treasury) external;

    function isDocumentType(uint256 documentTypeId) external view returns (bool);

    function onboardingDocumentTypes() external view returns (uint256[] memory);

    function isAcceptedStablecoin(address token) external view returns (bool);

    function treasury() external view returns (address);
}

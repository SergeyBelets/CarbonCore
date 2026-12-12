// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";

/// @title ReferenceRegistry
/// @notice Admin-managed reference data: document types, onboarding document set,
///         accepted stablecoins, treasury address.
contract ReferenceRegistry is IReferenceRegistry, ModuleBase {
    /// @custom:storage-location erc7201:carboncore.storage.ReferenceRegistry
    struct ReferenceRegistryStorage {
        mapping(uint256 documentTypeId => bool active) documentTypes;
        uint256[] onboardingDocumentTypes;
        mapping(address token => bool accepted) stablecoins;
        address treasury;
        uint64 issuanceLeadTime;
        bool issuanceLeadTimeSet;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.ReferenceRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0xee0786f0923758792be901e43e4ddcf43a9d8f59985e5ed9247e70066c3ffd00;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    /// @inheritdoc IReferenceRegistry
    function setDocumentType(uint256 documentTypeId, bool active, string calldata name) external onlyAdmin {
        if (documentTypeId == 0) revert ZeroId();
        _storage().documentTypes[documentTypeId] = active;
        emit DocumentTypeSet(documentTypeId, active, name);
    }

    /// @inheritdoc IReferenceRegistry
    function setOnboardingDocumentTypes(uint256[] calldata documentTypeIds) external onlyAdmin {
        ReferenceRegistryStorage storage $ = _storage();
        for (uint256 i; i < documentTypeIds.length; ++i) {
            if (!$.documentTypes[documentTypeIds[i]]) revert InactiveDocumentType(documentTypeIds[i]);
        }
        $.onboardingDocumentTypes = documentTypeIds;
        emit OnboardingDocumentTypesSet(documentTypeIds);
    }

    /// @inheritdoc IReferenceRegistry
    function setStablecoin(address token, bool accepted) external onlyAdmin {
        if (token == address(0)) revert ZeroAddress();
        _storage().stablecoins[token] = accepted;
        emit StablecoinSet(token, accepted);
    }

    /// @inheritdoc IReferenceRegistry
    function setTreasury(address treasury_) external onlyAdmin {
        if (treasury_ == address(0)) revert ZeroAddress();
        ReferenceRegistryStorage storage $ = _storage();
        address previous = $.treasury;
        $.treasury = treasury_;
        emit TreasurySet(previous, treasury_);
    }

    /// @inheritdoc IReferenceRegistry
    function setIssuanceLeadTime(uint64 leadTime) external onlyAdmin {
        ReferenceRegistryStorage storage $ = _storage();
        $.issuanceLeadTime = leadTime;
        $.issuanceLeadTimeSet = true;
        emit IssuanceLeadTimeSet(leadTime);
    }

    /// @inheritdoc IReferenceRegistry
    function issuanceLeadTime() external view returns (uint64) {
        ReferenceRegistryStorage storage $ = _storage();
        if (!$.issuanceLeadTimeSet) revert IssuanceLeadTimeNotSet();
        return $.issuanceLeadTime;
    }

    /// @inheritdoc IReferenceRegistry
    function isDocumentType(uint256 documentTypeId) external view returns (bool) {
        return _storage().documentTypes[documentTypeId];
    }

    /// @inheritdoc IReferenceRegistry
    function onboardingDocumentTypes() external view returns (uint256[] memory) {
        return _storage().onboardingDocumentTypes;
    }

    /// @inheritdoc IReferenceRegistry
    function isAcceptedStablecoin(address token) external view returns (bool) {
        return _storage().stablecoins[token];
    }

    /// @inheritdoc IReferenceRegistry
    function treasury() external view returns (address treasury_) {
        treasury_ = _storage().treasury;
        if (treasury_ == address(0)) revert TreasuryNotSet();
    }

    function _storage() private pure returns (ReferenceRegistryStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

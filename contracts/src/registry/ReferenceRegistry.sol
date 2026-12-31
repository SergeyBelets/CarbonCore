// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ReferenceStore} from "./ReferenceStore.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";

/// @title ReferenceRegistry
/// @notice Admin-managed reference data: document types, onboarding document set,
///         accepted stablecoins, treasury address.
contract ReferenceRegistry is IReferenceRegistry, ModuleBase {
    ReferenceStore public immutable store;

    /// @param existing A fresh deployment passes zero. A replacement must reuse the current store.
    constructor(IAddressBook book, address forwarder, ReferenceStore existing) ModuleBase(book, forwarder) {
        store = address(existing) == address(0) ? new ReferenceStore(book) : existing;
        if (address(store.addressBook()) != address(book)) revert UnauthorizedModule(address(store));
    }

    /// @inheritdoc IReferenceRegistry
    function setDocumentType(uint256 documentTypeId, bool active, string calldata name) external whenOpen onlyAdmin {
        store.setDocumentType(documentTypeId, active);
        emit DocumentTypeSet(documentTypeId, active, name);
    }

    /// @inheritdoc IReferenceRegistry
    function setOnboardingDocumentTypes(uint256[] calldata documentTypeIds) external whenOpen onlyAdmin {
        store.setOnboardingDocumentTypes(documentTypeIds);
        emit OnboardingDocumentTypesSet(documentTypeIds);
    }

    /// @inheritdoc IReferenceRegistry
    function setStablecoin(address token, bool accepted) external whenOpen onlyAdmin {
        store.setStablecoin(token, accepted);
        emit StablecoinSet(token, accepted);
    }

    /// @inheritdoc IReferenceRegistry
    function setTreasury(address treasury_) external whenOpen onlyAdmin {
        address previous = store.setTreasury(treasury_);
        emit TreasurySet(previous, treasury_);
    }

    /// @inheritdoc IReferenceRegistry
    function setIssuanceLeadTime(uint64 leadTime) external whenOpen onlyAdmin {
        store.setIssuanceLeadTime(leadTime);
        emit IssuanceLeadTimeSet(leadTime);
    }

    /// @inheritdoc IReferenceRegistry
    function issuanceLeadTime() external view returns (uint64) {
        return store.issuanceLeadTime();
    }

    /// @inheritdoc IReferenceRegistry
    function isDocumentType(uint256 documentTypeId) external view returns (bool) {
        return store.documentTypes(documentTypeId);
    }

    /// @inheritdoc IReferenceRegistry
    function onboardingDocumentTypes() external view returns (uint256[] memory) {
        return store.onboardingDocumentTypes();
    }

    /// @inheritdoc IReferenceRegistry
    function isAcceptedStablecoin(address token) external view returns (bool) {
        return store.stablecoins(token);
    }

    /// @inheritdoc IReferenceRegistry
    function treasury() external view returns (address treasury_) {
        treasury_ = store.treasury();
        if (treasury_ == address(0)) revert TreasuryNotSet();
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IStandardsRegistry} from "../interfaces/IStandardsRegistry.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";

/// @title StandardsRegistry
/// @notice Open, Admin-managed registry of standards and their methodologies.
///         A standard = required document types + methodologies; VVBs are accredited
///         per standard in RoleRegistry.
contract StandardsRegistry is IStandardsRegistry, ModuleBase {
    struct Standard {
        bool exists;
        bool active;
        uint256[] requiredDocumentTypes;
        mapping(uint256 methodologyId => bool active) methodologies;
    }

    /// @custom:storage-location erc7201:carboncore.storage.StandardsRegistry
    struct StandardsRegistryStorage {
        mapping(uint256 standardId => Standard) standards;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.StandardsRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x52bc259bd1570a7a63c6465de9626035e0ed2a2728ab17a4dee7a03603964000;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    /// @inheritdoc IStandardsRegistry
    function setStandard(
        uint256 standardId,
        bool active,
        string calldata name,
        uint256[] calldata requiredDocumentTypes_
    ) external whenOpen onlyAdmin {
        if (standardId == 0) revert ZeroId();
        IReferenceRegistry refs = IReferenceRegistry(_module(ModuleKeys.REFERENCE_REGISTRY));
        for (uint256 i; i < requiredDocumentTypes_.length; ++i) {
            if (!refs.isDocumentType(requiredDocumentTypes_[i])) {
                revert InactiveDocumentType(requiredDocumentTypes_[i]);
            }
        }
        Standard storage s = _storage().standards[standardId];
        s.exists = true;
        s.active = active;
        s.requiredDocumentTypes = requiredDocumentTypes_;
        emit StandardSet(standardId, active, name, requiredDocumentTypes_);
    }

    /// @inheritdoc IStandardsRegistry
    function setMethodology(uint256 standardId, uint256 methodologyId, bool active, string calldata name)
        external
        whenOpen
        onlyAdmin
    {
        if (methodologyId == 0) revert ZeroId();
        Standard storage s = _existing(standardId);
        s.methodologies[methodologyId] = active;
        emit MethodologySet(standardId, methodologyId, active, name);
    }

    /// @inheritdoc IStandardsRegistry
    function standardExists(uint256 standardId) external view returns (bool) {
        return _storage().standards[standardId].exists;
    }

    /// @inheritdoc IStandardsRegistry
    function isActiveStandard(uint256 standardId) external view returns (bool) {
        return _storage().standards[standardId].active;
    }

    /// @inheritdoc IStandardsRegistry
    function isActiveMethodology(uint256 standardId, uint256 methodologyId) external view returns (bool) {
        return _storage().standards[standardId].methodologies[methodologyId];
    }

    /// @inheritdoc IStandardsRegistry
    function requiredDocumentTypes(uint256 standardId) external view returns (uint256[] memory) {
        return _existing(standardId).requiredDocumentTypes;
    }

    function _existing(uint256 standardId) private view returns (Standard storage s) {
        s = _storage().standards[standardId];
        if (!s.exists) revert UnknownStandard(standardId);
    }

    function _storage() private pure returns (StandardsRegistryStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

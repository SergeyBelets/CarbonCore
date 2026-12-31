// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";

/// @notice Durable reference data. Only the current registry can mutate it.
/// @dev A replacement keeps this exact store, including on rollback.
contract ReferenceStore {
    error InactiveRegistry(address caller);

    IAddressBook public immutable addressBook;
    mapping(uint256 id => bool active) public documentTypes;
    mapping(address token => bool accepted) public stablecoins;
    uint256[] private _onboarding;
    address public treasury;
    uint64 private _leadTime;
    bool private _leadTimeSet;

    constructor(IAddressBook book) {
        addressBook = book;
    }

    modifier onlyRegistry() {
        if (msg.sender != addressBook.getModule(ModuleKeys.REFERENCE_REGISTRY)) revert InactiveRegistry(msg.sender);
        _;
    }

    function setDocumentType(uint256 id, bool active) external onlyRegistry {
        if (id == 0) revert IReferenceRegistry.ZeroId();
        documentTypes[id] = active;
    }

    function setOnboardingDocumentTypes(uint256[] calldata ids) external onlyRegistry {
        for (uint256 i; i < ids.length; ++i) {
            if (!documentTypes[ids[i]]) revert IReferenceRegistry.InactiveDocumentType(ids[i]);
        }
        _onboarding = ids;
    }

    function onboardingDocumentTypes() external view returns (uint256[] memory) {
        return _onboarding;
    }

    function setStablecoin(address token, bool accepted) external onlyRegistry {
        if (token == address(0)) revert IReferenceRegistry.ZeroAddress();
        stablecoins[token] = accepted;
    }

    function setTreasury(address current) external onlyRegistry returns (address previous) {
        if (current == address(0)) revert IReferenceRegistry.ZeroAddress();
        previous = treasury;
        treasury = current;
    }

    function setIssuanceLeadTime(uint64 leadTime) external onlyRegistry {
        _leadTime = leadTime;
        _leadTimeSet = true;
    }

    function issuanceLeadTime() external view returns (uint64) {
        if (!_leadTimeSet) revert IReferenceRegistry.IssuanceLeadTimeNotSet();
        return _leadTime;
    }
}

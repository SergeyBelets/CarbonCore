// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ERC2771Context} from "@openzeppelin/contracts/metatx/ERC2771Context.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IParticipantNFT} from "../interfaces/IParticipantNFT.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";
import {IStandardsRegistry} from "../interfaces/IStandardsRegistry.sol";
import {IInvoiceManager} from "../interfaces/IInvoiceManager.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";

/// @title TerritoryRegistry
/// @notice Territory state machine, see docs/state-machine.md section 1.
/// @dev Storage follows ERC-7201 so that a proxy can be enabled later without a layout change.
///      EXPIRED is computed from validUntil and never stored.
contract TerritoryRegistry is ITerritoryRegistry, ERC2771Context {
    /// @custom:storage-location erc7201:carboncore.storage.TerritoryRegistry
    struct TerritoryRegistryStorage {
        uint256 territoryCount;
        mapping(uint256 territoryId => Territory) territories;
        mapping(uint256 territoryId => mapping(uint256 documentTypeId => bool)) documentTypes;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.TerritoryRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x9c34ba7940823803c4b60a65a216ffb7b1f2affb3b07b6aabf377a30b0bb6300;

    IAddressBook public immutable addressBook;

    error ReleasePaused();

    modifier whenOpen() {
        if (!addressBook.writesOpen()) revert ReleasePaused();
        _;
    }

    function _consumeOperation(uint256 profile) internal {
        addressBook.consumeOperation(_msgSender(), profile, _msgData());
    }

    constructor(IAddressBook addressBook_, address trustedForwarder) ERC2771Context(trustedForwarder) {
        addressBook = addressBook_;
    }

    // ------------------------------------------------------------------
    // Proponent
    // ------------------------------------------------------------------

    /// @inheritdoc ITerritoryRegistry
    function createTerritory(uint256 proponentTokenId, bytes32 geometryHash)
        external
        whenOpen
        returns (uint256 territoryId)
    {
        _requireTokenOwner(proponentTokenId);
        _consumeOperation(proponentTokenId);
        _requireRole(proponentTokenId, Roles.PROPONENT);
        if (geometryHash == bytes32(0)) revert EmptyHash();

        TerritoryRegistryStorage storage $ = _storage();
        territoryId = ++$.territoryCount;
        Territory storage t = $.territories[territoryId];
        t.proponentTokenId = proponentTokenId;
        t.geometryHash = geometryHash;
        t.status = TerritoryStatus.DRAFT;

        emit TerritoryCreated(territoryId, proponentTokenId, geometryHash);
        emit StatusChanged(territoryId, TerritoryStatus.NONE, TerritoryStatus.DRAFT);
    }

    /// @inheritdoc ITerritoryRegistry
    function updateGeometry(uint256 territoryId, bytes32 geometryHash) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        _requireStatus(territoryId, t, TerritoryStatus.DRAFT);
        if (geometryHash == bytes32(0)) revert EmptyHash();
        t.geometryHash = geometryHash;
        emit GeometryUpdated(territoryId, geometryHash);
    }

    /// @inheritdoc ITerritoryRegistry
    function addDocument(uint256 territoryId, uint256 documentTypeId, bytes32 documentHash, string calldata uri)
        external
        whenOpen
    {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        _consumeOperation(t.proponentTokenId);
        TerritoryStatus s = _status(t);
        if (
            s != TerritoryStatus.DRAFT && s != TerritoryStatus.ONBOARDED && s != TerritoryStatus.REVISION
                && s != TerritoryStatus.EXPIRED
        ) revert InvalidStatus(territoryId, s);
        if (documentHash == bytes32(0) || bytes(uri).length == 0) revert EmptyHash();
        if (!_referenceRegistry().isDocumentType(documentTypeId)) revert UnknownDocumentType(documentTypeId);

        bytes32 root = keccak256(abi.encode(t.documentsRoot, documentTypeId, documentHash, keccak256(bytes(uri))));
        t.documentsRoot = root;
        _storage().documentTypes[territoryId][documentTypeId] = true;
        emit DocumentAdded(territoryId, documentTypeId, documentHash, uri, root);
    }

    /// @inheritdoc ITerritoryRegistry
    function submit(uint256 territoryId) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        _requireStatus(territoryId, t, TerritoryStatus.DRAFT);
        _requireDocuments(territoryId, _referenceRegistry().onboardingDocumentTypes());
        _setStatus(territoryId, t, TerritoryStatus.SUBMITTED);
    }

    /// @inheritdoc ITerritoryRegistry
    function withdrawSubmission(uint256 territoryId) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        TerritoryStatus s = _status(t);
        if (s != TerritoryStatus.SUBMITTED && s != TerritoryStatus.INVOICED) revert InvalidStatus(territoryId, s);
        _setStatus(territoryId, t, TerritoryStatus.DRAFT);
        if (s == TerritoryStatus.INVOICED) {
            IInvoiceManager(addressBook.getModule(ModuleKeys.INVOICE_MANAGER)).cancelOnboardingInvoice(territoryId);
        }
    }

    /// @inheritdoc ITerritoryRegistry
    function requestValidation(uint256 territoryId, uint256 vvbTokenId, uint256 standardId) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        TerritoryStatus s = _status(t);
        if (s != TerritoryStatus.ONBOARDED && s != TerritoryStatus.EXPIRED) revert InvalidStatus(territoryId, s);
        if (t.standardPinned && t.standardId != standardId) {
            revert StandardMismatch(territoryId, t.standardId, standardId);
        }
        IStandardsRegistry standards = _standardsRegistry();
        if (!standards.isActiveStandard(standardId)) revert StandardNotActive(standardId);
        if (!_roleRegistry().isAccreditedVvb(vvbTokenId, standardId)) revert VvbNotAccredited(vvbTokenId, standardId);
        _requireDocuments(territoryId, standards.requiredDocumentTypes(standardId));

        t.standardId = standardId;
        t.vvbTokenId = vvbTokenId;
        _setStatus(territoryId, t, TerritoryStatus.VVB_REQUESTED);
        emit ValidationRequested(territoryId, vvbTokenId, standardId);
    }

    /// @inheritdoc ITerritoryRegistry
    function withdrawValidationRequest(uint256 territoryId) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        _requireStatus(territoryId, t, TerritoryStatus.VVB_REQUESTED);
        _returnToOnboarded(territoryId, t);
    }

    /// @inheritdoc ITerritoryRegistry
    function resubmitForValidation(uint256 territoryId) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        _requireStatus(territoryId, t, TerritoryStatus.REVISION);
        _setStatus(territoryId, t, TerritoryStatus.UNDER_VALIDATION);
    }

    /// @inheritdoc ITerritoryRegistry
    function reassignVvb(uint256 territoryId, uint256 vvbTokenId) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireProponent(territoryId, t);
        TerritoryStatus s = _status(t);
        if (s != TerritoryStatus.VVB_REQUESTED && s != TerritoryStatus.VALIDATED) revert InvalidStatus(territoryId, s);
        if (t.vvbTokenId != 0) revert VvbAlreadyAssigned(territoryId, t.vvbTokenId);
        if (!_roleRegistry().isAccreditedVvb(vvbTokenId, t.standardId)) {
            revert VvbNotAccredited(vvbTokenId, t.standardId);
        }
        t.vvbTokenId = vvbTokenId;
        emit VvbReassigned(territoryId, vvbTokenId);
    }

    // ------------------------------------------------------------------
    // VVB
    // ------------------------------------------------------------------

    /// @inheritdoc ITerritoryRegistry
    function declineValidation(uint256 territoryId, bytes32 reasonHash) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.VVB_REQUESTED);
        uint256 vvbTokenId = _requireVvb(territoryId, t);
        if (reasonHash == bytes32(0)) revert EmptyHash();
        emit ValidationDeclined(territoryId, vvbTokenId, reasonHash);
        _returnToOnboarded(territoryId, t);
    }

    /// @inheritdoc ITerritoryRegistry
    function acceptValidation(uint256 territoryId) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.VVB_REQUESTED);
        _requireVvb(territoryId, t);
        _setStatus(territoryId, t, TerritoryStatus.UNDER_VALIDATION);
    }

    /// @inheritdoc ITerritoryRegistry
    function requestRevision(uint256 territoryId, bytes32 commentHash) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.UNDER_VALIDATION);
        uint256 vvbTokenId = _requireVvb(territoryId, t);
        if (commentHash == bytes32(0)) revert EmptyHash();
        _setStatus(territoryId, t, TerritoryStatus.REVISION);
        emit RevisionRequested(territoryId, vvbTokenId, commentHash);
    }

    /// @inheritdoc ITerritoryRegistry
    function reject(uint256 territoryId, bytes32 reasonHash) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.UNDER_VALIDATION);
        uint256 vvbTokenId = _requireVvb(territoryId, t);
        if (reasonHash == bytes32(0)) revert EmptyHash();
        _setStatus(territoryId, t, TerritoryStatus.REJECTED);
        emit TerritoryRejected(territoryId, vvbTokenId, reasonHash);
    }

    /// @inheritdoc ITerritoryRegistry
    function validate(
        uint256 territoryId,
        uint256 methodologyId,
        Article6Mode article6Mode,
        uint64 validUntil,
        bool warningsReviewed,
        bytes32 reportHash
    ) external whenOpen {
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.UNDER_VALIDATION);
        uint256 vvbTokenId = _requireVvb(territoryId, t);
        if (reportHash == bytes32(0)) revert EmptyHash();
        if (validUntil <= block.timestamp) revert ValidUntilInPast(validUntil);
        if (!warningsReviewed) revert WarningsNotReviewed(territoryId);
        if (!_standardsRegistry().isActiveMethodology(t.standardId, methodologyId)) {
            revert MethodologyNotActive(t.standardId, methodologyId);
        }

        t.methodologyId = methodologyId;
        t.article6Mode = article6Mode;
        t.validFrom = uint64(block.timestamp);
        t.validUntil = validUntil;
        t.warningsReviewed = true;
        t.standardPinned = true;
        _setStatus(territoryId, t, TerritoryStatus.VALIDATED);
        emit TerritoryValidated(
            territoryId, vvbTokenId, t.standardId, methodologyId, article6Mode, validUntil, reportHash
        );
    }

    // ------------------------------------------------------------------
    // Anyone
    // ------------------------------------------------------------------

    /// @inheritdoc ITerritoryRegistry
    function applyVvbRevocation(uint256 territoryId) external whenOpen {
        Territory storage t = _territory(territoryId);
        TerritoryStatus s = _status(t);
        if (
            s != TerritoryStatus.VVB_REQUESTED && s != TerritoryStatus.UNDER_VALIDATION && s != TerritoryStatus.REVISION
                && s != TerritoryStatus.VALIDATED
        ) revert InvalidStatus(territoryId, s);
        uint256 vvbTokenId = t.vvbTokenId;
        if (vvbTokenId == 0) revert NoVvbAssigned(territoryId);
        if (_roleRegistry().isAccreditedVvb(vvbTokenId, t.standardId)) {
            revert VvbStillAccredited(territoryId, vvbTokenId);
        }

        t.vvbTokenId = 0;
        emit VvbRemoved(territoryId, vvbTokenId);
        if (s == TerritoryStatus.VALIDATED && t.issuedVintages > 0) return;
        if (s != TerritoryStatus.VVB_REQUESTED) _setStatus(territoryId, t, TerritoryStatus.VVB_REQUESTED);
    }

    // ------------------------------------------------------------------
    // Modules
    // ------------------------------------------------------------------

    /// @inheritdoc ITerritoryRegistry
    function onOnboardingInvoiceIssued(uint256 territoryId) external whenOpen {
        _requireModule(ModuleKeys.INVOICE_MANAGER);
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.SUBMITTED);
        _setStatus(territoryId, t, TerritoryStatus.INVOICED);
    }

    /// @inheritdoc ITerritoryRegistry
    function onOnboardingPaymentClaimed(uint256 territoryId) external whenOpen {
        _requireModule(ModuleKeys.INVOICE_MANAGER);
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.INVOICED);
        _setStatus(territoryId, t, TerritoryStatus.PAID);
    }

    /// @inheritdoc ITerritoryRegistry
    function onOnboardingConfirmed(uint256 territoryId) external whenOpen {
        _requireModule(ModuleKeys.INVOICE_MANAGER);
        Territory storage t = _territory(territoryId);
        TerritoryStatus s = _status(t);
        if (s != TerritoryStatus.INVOICED && s != TerritoryStatus.PAID) revert InvalidStatus(territoryId, s);
        _setStatus(territoryId, t, TerritoryStatus.ONBOARDED);
    }

    /// @inheritdoc ITerritoryRegistry
    function onOnboardingPaymentRejected(uint256 territoryId) external whenOpen {
        _requireModule(ModuleKeys.INVOICE_MANAGER);
        Territory storage t = _territory(territoryId);
        _requireStatus(territoryId, t, TerritoryStatus.PAID);
        _setStatus(territoryId, t, TerritoryStatus.INVOICED);
    }

    /// @inheritdoc ITerritoryRegistry
    function recordIssuance(uint256 territoryId) external whenOpen {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        Territory storage t = _territory(territoryId);
        if (!t.standardPinned) revert NotValidatedYet(territoryId);
        uint256 issued = ++t.issuedVintages;
        emit IssuanceRecorded(territoryId, issued);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc ITerritoryRegistry
    function statusOf(uint256 territoryId) external view returns (TerritoryStatus) {
        return _status(_territory(territoryId));
    }

    /// @inheritdoc ITerritoryRegistry
    function getTerritory(uint256 territoryId) external view returns (Territory memory territory) {
        Territory storage t = _territory(territoryId);
        territory = t;
        territory.status = _status(t);
    }

    /// @inheritdoc ITerritoryRegistry
    function ownerOfTerritory(uint256 territoryId) external view returns (address) {
        return _participantNft().ownerOf(_territory(territoryId).proponentTokenId);
    }

    /// @inheritdoc ITerritoryRegistry
    function hasDocumentType(uint256 territoryId, uint256 documentTypeId) external view returns (bool) {
        _territory(territoryId);
        return _storage().documentTypes[territoryId][documentTypeId];
    }

    /// @inheritdoc ITerritoryRegistry
    function territoryCount() external view returns (uint256) {
        return _storage().territoryCount;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    function _storage() private pure returns (TerritoryRegistryStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }

    function _territory(uint256 territoryId) private view returns (Territory storage t) {
        t = _storage().territories[territoryId];
        if (t.status == TerritoryStatus.NONE) revert TerritoryNotFound(territoryId);
    }

    function _status(Territory storage t) private view returns (TerritoryStatus) {
        if (t.status == TerritoryStatus.VALIDATED && block.timestamp > t.validUntil) return TerritoryStatus.EXPIRED;
        return t.status;
    }

    function _requireStatus(uint256 territoryId, Territory storage t, TerritoryStatus expected) private view {
        TerritoryStatus s = _status(t);
        if (s != expected) revert InvalidStatus(territoryId, s);
    }

    function _setStatus(uint256 territoryId, Territory storage t, TerritoryStatus to) private {
        TerritoryStatus from = _status(t);
        t.status = to;
        emit StatusChanged(territoryId, from, to);
    }

    function _returnToOnboarded(uint256 territoryId, Territory storage t) private {
        t.vvbTokenId = 0;
        if (!t.standardPinned) t.standardId = 0;
        _setStatus(territoryId, t, TerritoryStatus.ONBOARDED);
    }

    function _requireTokenOwner(uint256 tokenId) private view {
        address caller = _msgSender();
        if (_participantNft().ownerOf(tokenId) != caller) revert NotTokenOwner(tokenId, caller);
    }

    function _requireRole(uint256 tokenId, bytes32 role) private view {
        if (!_roleRegistry().hasRole(tokenId, role)) revert MissingRole(tokenId, role);
    }

    function _requireProponent(uint256, Territory storage t) private view {
        _requireTokenOwner(t.proponentTokenId);
        _requireRole(t.proponentTokenId, Roles.PROPONENT);
    }

    function _requireVvb(uint256 territoryId, Territory storage t) private view returns (uint256 vvbTokenId) {
        vvbTokenId = t.vvbTokenId;
        if (vvbTokenId == 0) revert NoVvbAssigned(territoryId);
        address caller = _msgSender();
        if (_participantNft().ownerOf(vvbTokenId) != caller) revert NotAssignedVvb(territoryId, vvbTokenId);
        if (!_roleRegistry().isAccreditedVvb(vvbTokenId, t.standardId)) {
            revert VvbNotAccredited(vvbTokenId, t.standardId);
        }
    }

    function _requireDocuments(uint256 territoryId, uint256[] memory documentTypeIds) private view {
        mapping(uint256 => bool) storage present = _storage().documentTypes[territoryId];
        for (uint256 i; i < documentTypeIds.length; ++i) {
            if (!present[documentTypeIds[i]]) revert MissingDocumentType(territoryId, documentTypeIds[i]);
        }
    }

    function _requireModule(bytes32 key) private view {
        if (msg.sender != addressBook.getModule(key)) revert UnauthorizedModule(msg.sender);
    }

    function _participantNft() private view returns (IParticipantNFT) {
        return IParticipantNFT(addressBook.getModule(ModuleKeys.PARTICIPANT_NFT));
    }

    function _roleRegistry() private view returns (IRoleRegistry) {
        return IRoleRegistry(addressBook.getModule(ModuleKeys.ROLE_REGISTRY));
    }

    function _referenceRegistry() private view returns (IReferenceRegistry) {
        return IReferenceRegistry(addressBook.getModule(ModuleKeys.REFERENCE_REGISTRY));
    }

    function _standardsRegistry() private view returns (IStandardsRegistry) {
        return IStandardsRegistry(addressBook.getModule(ModuleKeys.STANDARDS_REGISTRY));
    }
}

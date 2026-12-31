// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IRetirementRegistry} from "../interfaces/IRetirementRegistry.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";

/// Public commitments only. A designated source officer attests the off-chain facts.
/// Each VVB still has to exercise its own current accreditation. A dispute never rewrites a receipt.
abstract contract ReviewEvidence is IRetirementRegistry, ModuleBase {
    struct Affiliation {
        bytes32 organisationId;
        bytes32 recordHash;
        uint256 ownerVersion;
        uint64 sourceVersion;
        uint64 validUntil;
    }

    struct Basis {
        uint256 receipt;
        uint256 revision;
        uint256 reviewer;
        bytes32 beneficiaryId;
        bytes32 nameHash;
        uint64 validUntil;
    }

    struct Record {
        Basis basis;
        bytes32 identitySnapshot;
        bytes32 registry;
        address attestor;
        uint64 version;
        bool revoked;
    }

    struct Previous {
        uint256 profile;
        address actor;
        bytes32 organisationId;
    }

    address public identityOfficer;
    bytes32 public approvedRegistry;
    uint64 public registryVersion;
    mapping(uint256 profile => Affiliation) public affiliation;
    mapping(bytes32 sourceHash => Record) private _records;
    mapping(uint256 receipt => Previous) private _previous;

    error InvalidEvidence();
    event RegistryApproved(bytes32 indexed registry, uint64 indexed version, address indexed officer);
    event AffiliationSet(
        uint256 indexed profile, bytes32 indexed organisationId, bytes32 recordHash, uint64 validUntil
    );
    event ReviewSourceSet(
        bytes32 indexed sourceHash,
        uint256 indexed receipt,
        uint256 indexed revision,
        uint256 reviewer,
        bytes32 registry,
        uint64 version,
        uint64 validUntil
    );
    event ReviewSourceRevoked(bytes32 indexed sourceHash);

    function setIdentitySource(address officer, bytes32 registry) external onlyAdmin {
        if (officer == address(0) || officer == addressBook.admin() || registry == 0) revert InvalidEvidence();
        identityOfficer = officer;
        approvedRegistry = registry;
        if (!addressBook.writesOpen()) addressBook.refreshCheckpoint();
        emit RegistryApproved(registry, ++registryVersion, officer);
    }

    /// The external registry must use stable, opaque legal-entity identifiers across profile changes.
    function attestOrganisation(uint256 profile, bytes32 organisationId, bytes32 recordHash, uint64 validUntil)
        external
        whenOpen
    {
        _requireOfficer();
        if (
            organisationId == 0 || recordHash == 0 || validUntil <= block.timestamp
                || _participantNft().ownerOf(profile) == _msgSender()
        ) revert InvalidEvidence();
        affiliation[profile] = Affiliation(
            organisationId, recordHash, _participantNft().ownershipVersion(profile), registryVersion, validUntil
        );
        emit AffiliationSet(profile, organisationId, recordHash, validUntil);
    }

    function revokeAffiliation(uint256 profile) external {
        _requireOfficer();
        if (!addressBook.writesOpen()) addressBook.refreshCheckpoint();
        delete affiliation[profile];
        emit AffiliationSet(profile, 0, 0, 0);
    }

    /// No grouping by free-form profile data. Zero means no current attestation.
    function organisationOf(uint256 profile) public view returns (bytes32) {
        Affiliation storage a = affiliation[profile];
        if (
            a.sourceVersion != registryVersion || a.validUntil <= block.timestamp || a.organisationId == 0
                || a.ownerVersion != _participantNft().ownershipVersion(profile)
        ) return bytes32(0);
        return a.organisationId;
    }

    function reviewSource(bytes32 sourceHash) external view returns (Record memory) {
        return _records[sourceHash];
    }

    function revokeReviewSource(bytes32 sourceHash) external {
        _requireOfficer();
        if (_records[sourceHash].attestor == address(0)) revert InvalidEvidence();
        if (!addressBook.writesOpen()) addressBook.refreshCheckpoint();
        _records[sourceHash].revoked = true;
        emit ReviewSourceRevoked(sourceHash);
    }

    function _requireOfficer() private view {
        if (_msgSender() != identityOfficer || _msgSender() == addressBook.admin()) revert InvalidEvidence();
    }

    function _recordSource(bytes32 sourceHash, Basis calldata b, Retirement storage r, BeneficiaryReview storage entry)
        internal
    {
        _requireOfficer();
        if (
            sourceHash == 0 || _records[sourceHash].attestor != address(0) || b.beneficiaryId == 0 || b.nameHash == 0
                || b.validUntil <= block.timestamp || b.revision != entry.revision + 1 || r.token == address(0)
                || !addressBook.controlled()
        ) revert InvalidEvidence();
        bytes32 snapshot = _independence(b, r, entry);
        _records[sourceHash] = Record(b, snapshot, approvedRegistry, identityOfficer, registryVersion, false);
        emit ReviewSourceSet(
            sourceHash, b.receipt, b.revision, b.reviewer, approvedRegistry, registryVersion, b.validUntil
        );
    }

    function _independence(Basis memory b, Retirement storage r, BeneficiaryReview storage entry)
        private
        view
        returns (bytes32)
    {
        ITerritoryRegistry.Territory memory t =
            ITerritoryRegistry(_module(ModuleKeys.TERRITORY_REGISTRY)).getTerritory(r.territoryId);
        bool appeal = entry.status == NameStatus.DISPUTED;
        if (
            b.reviewer == 0 || (!appeal && b.reviewer != t.vvbTokenId)
                || !IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY)).isAccreditedVvb(b.reviewer, t.standardId)
        ) {
            revert ReviewNotAllowed();
        }
        address reviewer = _participantNft().ownerOf(b.reviewer);
        address holder = _participantNft().ownerOf(r.participantTokenId);
        address proponent = _participantNft().ownerOf(t.proponentTokenId);
        if (
            reviewer == r.holder || reviewer == holder || reviewer == proponent || reviewer == addressBook.admin()
                || reviewer == identityOfficer || identityOfficer == holder || identityOfficer == r.holder
                || identityOfficer == proponent || identityOfficer == addressBook.admin()
        ) revert ReviewNotAllowed();
        bytes32 buyer = organisationOf(r.participantTokenId);
        bytes32 project = organisationOf(t.proponentTokenId);
        bytes32 organisation = organisationOf(b.reviewer);
        if (
            buyer == 0 || project == 0 || organisation == 0 || organisation == buyer || organisation == project
                || organisation == b.beneficiaryId
        ) revert ReviewNotAllowed();
        if (appeal) {
            Previous storage previous = _previous[b.receipt];
            if (
                reviewer == entry.reviewer || reviewer == previous.actor || b.reviewer == previous.profile
                    || organisation == previous.organisationId || b.reviewer == t.vvbTokenId
            ) revert ReviewNotAllowed();
            bytes32 initial = organisationOf(t.vvbTokenId);
            if (initial == 0 || initial == organisation) revert ReviewNotAllowed();
        }
        return keccak256(
            abi.encode(
                affiliation[b.reviewer],
                affiliation[r.participantTokenId],
                affiliation[t.proponentTokenId],
                t.vvbTokenId,
                t.standardId,
                reviewer,
                holder,
                proponent
            )
        );
    }

    function _reviewer(
        uint256 id,
        Retirement storage r,
        BeneficiaryReview storage entry,
        bytes32 sourceHash,
        string memory name
    ) internal returns (uint256) {
        bool disputed = bytes(name).length == 0;
        address caller = _msgSender();
        if (disputed && addressBook.controlled()) {
            if (entry.status == NameStatus.DISPUTED) revert ReviewNotAllowed();
            if (caller == r.holder || caller == _participantNft().ownerOf(r.participantTokenId)) return 0;
        }
        if (!addressBook.controlled() || disputed) return _territoryReviewer(r);
        Record storage auth = _records[sourceHash];
        Basis memory basis = auth.basis;
        if (
            auth.attestor == address(0) || auth.revoked || auth.version != registryVersion
                || auth.attestor != identityOfficer || auth.registry != approvedRegistry
                || basis.validUntil <= block.timestamp || basis.receipt != id || basis.revision != entry.revision + 1
                || basis.nameHash != keccak256(bytes(name))
        ) {
            revert InvalidEvidence();
        }
        if (_participantNft().ownerOf(basis.reviewer) != caller) revert ReviewNotAllowed();
        if (_independence(basis, r, entry) != auth.identitySnapshot) revert InvalidEvidence();
        _previous[id] = Previous(basis.reviewer, caller, organisationOf(basis.reviewer));
        return basis.reviewer;
    }

    function _territoryReviewer(Retirement storage r) internal view virtual returns (uint256);
}

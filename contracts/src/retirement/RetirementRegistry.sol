// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IRetirementRegistry} from "../interfaces/IRetirementRegistry.sol";
import {IIssuanceManager} from "../interfaces/IIssuanceManager.sol";
import {IVintageToken} from "../interfaces/IVintageToken.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {ReviewEvidence} from "./ReviewEvidence.sol";
import {Roles} from "../libraries/Roles.sol";

/// @title RetirementRegistry
/// @notice Retirement: burns the caller's unlocked vintage tokens and records beneficiary, purpose,
///         amount, vintage and the corresponding-adjustment flag. An open shortfall blocks new retirements.
contract RetirementRegistry is ReviewEvidence {
    /// @custom:storage-location erc7201:carboncore.storage.RetirementRegistry
    struct RetirementRegistryStorage {
        uint256 retirementCount;
        mapping(uint256 retirementId => Retirement) retirements;
        mapping(uint256 vintageId => uint256 amount) retiredAmount;
        mapping(uint256 retirementId => BeneficiaryReview) reviews;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.RetirementRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x485d85fc3b9de7eb89ef96301e7e404be308fcd36a5997bd57baf50e78c6f700;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    /// @inheritdoc IRetirementRegistry
    function retire(
        uint256 participantTokenId,
        address token,
        uint256 amount,
        string calldata beneficiary,
        bytes32 purposeHash
    ) external whenOpen returns (uint256 retirementId) {
        _requireTokenOwner(participantTokenId);
        _consumeOperation(participantTokenId);
        if (!IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY)).hasRole(participantTokenId, Roles.BUYER)) {
            revert MissingRole(participantTokenId, Roles.BUYER);
        }
        uint256 vintageId = IIssuanceManager(_module(ModuleKeys.ISSUANCE_MANAGER)).vintageOfToken(token);
        if (vintageId == 0) revert NotVintageToken(token);
        if (amount == 0) revert ZeroAmount();
        if (bytes(beneficiary).length == 0) revert EmptyBeneficiary();
        if (purposeHash == bytes32(0)) revert EmptyHash();

        address holder = _msgSender();
        IVintageToken.Metadata memory m = IVintageToken(token).metadata();
        RetirementRegistryStorage storage $ = _storage();
        retirementId = ++$.retirementCount;
        $.retirements[retirementId] = Retirement({
            participantTokenId: participantTokenId,
            holder: holder,
            token: token,
            vintageId: vintageId,
            territoryId: m.territoryId,
            amount: amount,
            beneficiary: beneficiary,
            purposeHash: purposeHash,
            correspondingAdjustment: m.correspondingAdjustment,
            timestamp: uint64(block.timestamp)
        });
        $.retiredAmount[vintageId] += amount;

        IVintageToken(token).burnForRetirement(holder, amount);
        emit Retired(
            retirementId,
            vintageId,
            holder,
            participantTokenId,
            token,
            amount,
            beneficiary,
            purposeHash,
            m.correspondingAdjustment
        );
    }

    /// @inheritdoc IRetirementRegistry
    function getRetirement(uint256 retirementId) external view returns (Retirement memory r) {
        r = _storage().retirements[retirementId];
        if (r.token == address(0)) revert RetirementNotFound(retirementId);
    }

    /// @inheritdoc IRetirementRegistry
    function reviewBeneficiary(
        uint256 retirementId,
        uint256 expectedRevision,
        string calldata organisation,
        bytes32 sourceHash
    ) external whenOpen {
        bytes calldata name = bytes(organisation);
        if (name.length == 0 || name.length > 256 || name[0] == 0x20 || name[name.length - 1] == 0x20) {
            revert InvalidOrganisation();
        }
        for (uint256 i; i < name.length; ++i) {
            if (name[i] < 0x20 || name[i] == 0x7f) revert InvalidOrganisation();
        }
        _review(retirementId, expectedRevision, organisation, sourceHash);
    }

    /// @inheritdoc IRetirementRegistry
    function disputeBeneficiary(uint256 retirementId, uint256 expectedRevision, bytes32 sourceHash) external whenOpen {
        _review(retirementId, expectedRevision, "", sourceHash);
    }

    /// @inheritdoc IRetirementRegistry
    function beneficiaryReview(uint256 retirementId) external view returns (BeneficiaryReview memory) {
        RetirementRegistryStorage storage $ = _storage();
        if ($.retirements[retirementId].token == address(0)) revert RetirementNotFound(retirementId);
        return $.reviews[retirementId];
    }

    function approveReviewSource(bytes32 sourceHash, Basis calldata basis) external whenOpen {
        RetirementRegistryStorage storage $ = _storage();
        _recordSource(sourceHash, basis, $.retirements[basis.receipt], $.reviews[basis.receipt]);
    }

    function _review(uint256 id, uint256 expected, string memory organisation, bytes32 sourceHash) private {
        RetirementRegistryStorage storage $ = _storage();
        Retirement storage original = $.retirements[id];
        if (original.token == address(0)) revert RetirementNotFound(id);
        if (sourceHash == bytes32(0)) revert EmptyHash();
        BeneficiaryReview storage entry = $.reviews[id];
        if (entry.revision != expected) revert StaleReview(expected, entry.revision);
        uint256 reviewerId = _reviewer(id, original, entry, sourceHash, organisation);
        NameStatus status = NameStatus.DISPUTED;
        if (bytes(organisation).length != 0) {
            status = keccak256(bytes(organisation)) == keccak256(bytes(original.beneficiary))
                ? NameStatus.VERIFIED
                : NameStatus.CORRECTED;
        }
        entry.revision = expected + 1;
        entry.vvbTokenId = reviewerId;
        entry.reviewer = _msgSender();
        entry.sourceHash = sourceHash;
        entry.status = status;
        entry.organisation = organisation;
        emit BeneficiaryReviewed(id, expected + 1, reviewerId, _msgSender(), sourceHash, status, organisation);
    }

    function _territoryReviewer(Retirement storage r) internal view override returns (uint256) {
        ITerritoryRegistry.Territory memory t =
            ITerritoryRegistry(_module(ModuleKeys.TERRITORY_REGISTRY)).getTerritory(r.territoryId);
        address caller = _msgSender();
        if (
            t.vvbTokenId == 0 || caller == r.holder || _participantNft().ownerOf(r.participantTokenId) == caller
                || _participantNft().ownerOf(t.proponentTokenId) == caller
                || _participantNft().ownerOf(t.vvbTokenId) != caller
                || !IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY)).isAccreditedVvb(t.vvbTokenId, t.standardId)
        ) revert ReviewNotAllowed();
        return t.vvbTokenId;
    }

    /// @inheritdoc IRetirementRegistry
    function retirementCount() external view returns (uint256) {
        return _storage().retirementCount;
    }

    /// @inheritdoc IRetirementRegistry
    function retiredAmount(uint256 vintageId) external view returns (uint256) {
        return _storage().retiredAmount[vintageId];
    }

    function _storage() private pure returns (RetirementRegistryStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

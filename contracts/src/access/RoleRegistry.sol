// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {IStandardsRegistry} from "../interfaces/IStandardsRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";

/// @title RoleRegistry
/// @notice Role applications and VVB accreditation per (tokenId, standardId).
///         Lifecycle: APPLIED -> APPROVED | REJECTED (Admin); APPROVED -> REVOKED (Admin).
///         A new application is allowed from NONE, REJECTED or REVOKED.
contract RoleRegistry is IRoleRegistry, ModuleBase {
    /// @custom:storage-location erc7201:carboncore.storage.RoleRegistry
    struct RoleRegistryStorage {
        mapping(uint256 tokenId => mapping(bytes32 role => RoleStatus)) roles;
        mapping(uint256 tokenId => mapping(uint256 standardId => RoleStatus)) accreditations;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.RoleRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x4cc0c77988b8260fdfc99a7a8522e1043dc75949ba239ef7c0f9cb3a0913e900;

    event RoleApplied(uint256 indexed tokenId, bytes32 indexed role, bytes32 applicationHash);
    event AccreditationApplied(uint256 indexed tokenId, uint256 indexed standardId, bytes32 applicationHash);
    event RoleDecisionReason(uint256 indexed tokenId, bytes32 indexed role, bytes32 reasonHash);
    event AccreditationDecisionReason(uint256 indexed tokenId, uint256 indexed standardId, bytes32 reasonHash);

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    // ------------------------------------------------------------------
    // Roles
    // ------------------------------------------------------------------

    /// @inheritdoc IRoleRegistry
    function applyForRole(uint256 tokenId, bytes32 role, bytes32 applicationHash) external whenOpen {
        _requireTokenOwner(tokenId);
        if (role != Roles.PROPONENT && role != Roles.EXPERT && role != Roles.BUYER) revert UnknownRole(role);
        RoleStatus current = _storage().roles[tokenId][role];
        if (current == RoleStatus.APPLIED || current == RoleStatus.APPROVED) {
            revert InvalidRoleStatus(tokenId, role, current);
        }
        _setRole(tokenId, role, current, RoleStatus.APPLIED);
        emit RoleApplied(tokenId, role, applicationHash);
    }

    /// @inheritdoc IRoleRegistry
    function approveRole(uint256 tokenId, bytes32 role) external whenOpen onlyAdmin {
        _setRole(tokenId, role, _expectRole(tokenId, role, RoleStatus.APPLIED), RoleStatus.APPROVED);
    }

    /// @inheritdoc IRoleRegistry
    function rejectRole(uint256 tokenId, bytes32 role, bytes32 reasonHash) external whenOpen onlyAdmin {
        _setRole(tokenId, role, _expectRole(tokenId, role, RoleStatus.APPLIED), RoleStatus.REJECTED);
        emit RoleDecisionReason(tokenId, role, reasonHash);
    }

    /// @inheritdoc IRoleRegistry
    function revokeRole(uint256 tokenId, bytes32 role, bytes32 reasonHash) external whenOpen onlyAdmin {
        _setRole(tokenId, role, _expectRole(tokenId, role, RoleStatus.APPROVED), RoleStatus.REVOKED);
        emit RoleDecisionReason(tokenId, role, reasonHash);
    }

    // ------------------------------------------------------------------
    // VVB accreditation
    // ------------------------------------------------------------------

    /// @inheritdoc IRoleRegistry
    function applyForAccreditation(uint256 tokenId, uint256 standardId, bytes32 applicationHash) external whenOpen {
        _requireTokenOwner(tokenId);
        if (!IStandardsRegistry(_module(ModuleKeys.STANDARDS_REGISTRY)).isActiveStandard(standardId)) {
            revert UnknownStandard(standardId);
        }
        RoleStatus current = _storage().accreditations[tokenId][standardId];
        if (current == RoleStatus.APPLIED || current == RoleStatus.APPROVED) {
            revert InvalidAccreditationStatus(tokenId, standardId, current);
        }
        _setAccreditation(tokenId, standardId, current, RoleStatus.APPLIED);
        emit AccreditationApplied(tokenId, standardId, applicationHash);
    }

    /// @inheritdoc IRoleRegistry
    function approveAccreditation(uint256 tokenId, uint256 standardId) external whenOpen onlyAdmin {
        _setAccreditation(
            tokenId, standardId, _expectAccreditation(tokenId, standardId, RoleStatus.APPLIED), RoleStatus.APPROVED
        );
    }

    /// @inheritdoc IRoleRegistry
    function rejectAccreditation(uint256 tokenId, uint256 standardId, bytes32 reasonHash) external whenOpen onlyAdmin {
        _setAccreditation(
            tokenId, standardId, _expectAccreditation(tokenId, standardId, RoleStatus.APPLIED), RoleStatus.REJECTED
        );
        emit AccreditationDecisionReason(tokenId, standardId, reasonHash);
    }

    /// @inheritdoc IRoleRegistry
    function revokeAccreditation(uint256 tokenId, uint256 standardId, bytes32 reasonHash) external whenOpen onlyAdmin {
        _setAccreditation(
            tokenId, standardId, _expectAccreditation(tokenId, standardId, RoleStatus.APPROVED), RoleStatus.REVOKED
        );
        emit AccreditationDecisionReason(tokenId, standardId, reasonHash);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IRoleRegistry
    function roleStatus(uint256 tokenId, bytes32 role) external view returns (RoleStatus) {
        return _storage().roles[tokenId][role];
    }

    /// @inheritdoc IRoleRegistry
    function accreditationStatus(uint256 tokenId, uint256 standardId) external view returns (RoleStatus) {
        return _storage().accreditations[tokenId][standardId];
    }

    /// @inheritdoc IRoleRegistry
    function hasRole(uint256 tokenId, bytes32 role) external view returns (bool) {
        return _storage().roles[tokenId][role] == RoleStatus.APPROVED;
    }

    /// @inheritdoc IRoleRegistry
    function isAccreditedVvb(uint256 tokenId, uint256 standardId) external view returns (bool) {
        return _storage().accreditations[tokenId][standardId] == RoleStatus.APPROVED;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    function _expectRole(uint256 tokenId, bytes32 role, RoleStatus expected) private view returns (RoleStatus s) {
        s = _storage().roles[tokenId][role];
        if (s != expected) revert InvalidRoleStatus(tokenId, role, s);
    }

    function _expectAccreditation(uint256 tokenId, uint256 standardId, RoleStatus expected)
        private
        view
        returns (RoleStatus s)
    {
        s = _storage().accreditations[tokenId][standardId];
        if (s != expected) revert InvalidAccreditationStatus(tokenId, standardId, s);
    }

    function _setRole(uint256 tokenId, bytes32 role, RoleStatus from, RoleStatus to) private {
        _storage().roles[tokenId][role] = to;
        emit RoleStatusChanged(tokenId, role, from, to);
    }

    function _setAccreditation(uint256 tokenId, uint256 standardId, RoleStatus from, RoleStatus to) private {
        _storage().accreditations[tokenId][standardId] = to;
        emit AccreditationStatusChanged(tokenId, standardId, from, to);
    }

    function _storage() private pure returns (RoleRegistryStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

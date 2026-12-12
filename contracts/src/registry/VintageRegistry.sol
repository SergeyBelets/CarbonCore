// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IVintageRegistry} from "../interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";
import {VintagePeriod} from "../libraries/VintagePeriod.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";

/// @title VintageRegistry
/// @notice Vintage state machine, see docs/state-machine.md section 2. Ex-ante issuance:
///         — -> REPORT_SUBMITTED (forecast, Proponent) -> UNDER_VERIFICATION (VVB) <-> REVISION
///         UNDER_VERIFICATION -> REJECTED (VVB) -> REPORT_SUBMITTED (Proponent)
///         UNDER_VERIFICATION -> AUTHORIZED (VVB) [-> ART6_ATTESTED (Admin, 6.2/6.4)] -> ISSUED (IssuanceManager)
///         Ex-post, after the period ends:
///         ISSUED -> MONITORING_SUBMITTED (Proponent) <-> MONITORING_REVISION (VVB)
///         MONITORING_SUBMITTED -> VERIFIED | SHORTFALL (VVB); SHORTFALL -> VERIFIED (IssuanceManager, after reversal)
contract VintageRegistry is IVintageRegistry, ModuleBase {
    uint16 public constant BPS = 10_000;

    /// @custom:storage-location erc7201:carboncore.storage.VintageRegistry
    struct VintageRegistryStorage {
        uint256 vintageCount;
        mapping(uint256 vintageId => Vintage) vintages;
        mapping(uint256 territoryId => uint256[] vintageIds) territoryVintages;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.VintageRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x06529e6cdcf4f9b5feca5548fc3ba46189e61268fda317031bf1815710c5a600;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    // ------------------------------------------------------------------
    // Proponent
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function submitReport(uint256 territoryId, uint64 periodStart, bytes32 reportHash, string calldata uri)
        external
        returns (uint256 vintageId)
    {
        ITerritoryRegistry.Territory memory t = _validatedTerritory(territoryId);
        _requireProponent(territoryId, t);
        _requireReport(reportHash, uri);

        uint64 periodEnd = VintagePeriod.endOf(periodStart);
        if (periodStart < t.validFrom || periodEnd > t.validUntil) {
            revert PeriodOutsideValidity(periodStart, periodEnd, t.validFrom, t.validUntil);
        }
        if (periodStart <= block.timestamp) revert PeriodAlreadyStarted(periodStart);
        uint64 leadTime = IReferenceRegistry(_module(ModuleKeys.REFERENCE_REGISTRY)).issuanceLeadTime();
        if (periodStart - block.timestamp > leadTime) revert TooEarly(periodStart, periodStart - leadTime);

        VintageRegistryStorage storage $ = _storage();
        uint256[] storage ids = $.territoryVintages[territoryId];
        for (uint256 i; i < ids.length; ++i) {
            Vintage storage other = $.vintages[ids[i]];
            if (periodStart < other.periodEnd && other.periodStart < periodEnd) {
                revert PeriodOverlaps(territoryId, ids[i]);
            }
        }

        vintageId = ++$.vintageCount;
        Vintage storage v = $.vintages[vintageId];
        v.territoryId = territoryId;
        v.periodStart = periodStart;
        v.periodEnd = periodEnd;
        v.reportHash = reportHash;
        ids.push(vintageId);
        _setStatus(vintageId, v, VintageStatus.REPORT_SUBMITTED);
        emit ReportSubmitted(vintageId, territoryId, periodStart, periodEnd, reportHash, uri);
    }

    /// @inheritdoc IVintageRegistry
    function resubmitReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external {
        Vintage storage v = _vintage(vintageId);
        ITerritoryRegistry.Territory memory t = _territoryRegistry().getTerritory(v.territoryId);
        _requireProponent(v.territoryId, t);
        _requireReport(reportHash, uri);
        VintageStatus to;
        if (v.status == VintageStatus.REVISION) to = VintageStatus.UNDER_VERIFICATION;
        else if (v.status == VintageStatus.REJECTED) to = VintageStatus.REPORT_SUBMITTED;
        else revert InvalidVintageStatus(vintageId, v.status);
        if (to == VintageStatus.REPORT_SUBMITTED) v.vvbTokenId = 0;
        v.reportHash = reportHash;
        _setStatus(vintageId, v, to);
        emit ReportSubmitted(vintageId, v.territoryId, v.periodStart, v.periodEnd, reportHash, uri);
    }

    // ------------------------------------------------------------------
    // VVB
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function startVerification(uint256 vintageId) external {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.REPORT_SUBMITTED);
        uint256 vvbTokenId = _requireTerritoryVvb(vintageId, v);
        v.vvbTokenId = vvbTokenId;
        _setStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        emit VerificationStarted(vintageId, vvbTokenId);
    }

    /// @inheritdoc IVintageRegistry
    function requestRevision(uint256 vintageId, bytes32 commentHash) external {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        uint256 vvbTokenId = _requireVerifyingVvb(vintageId, v);
        if (commentHash == bytes32(0)) revert EmptyHash();
        _setStatus(vintageId, v, VintageStatus.REVISION);
        emit RevisionRequested(vintageId, vvbTokenId, commentHash);
    }

    /// @inheritdoc IVintageRegistry
    function reject(uint256 vintageId, bytes32 reasonHash) external {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        uint256 vvbTokenId = _requireVerifyingVvb(vintageId, v);
        if (reasonHash == bytes32(0)) revert EmptyHash();
        _setStatus(vintageId, v, VintageStatus.REJECTED);
        emit VintageRejected(vintageId, vvbTokenId, reasonHash);
    }

    /// @inheritdoc IVintageRegistry
    function authorize(uint256 vintageId, uint256 tonnes, uint16 bufferBps) external {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        uint256 vvbTokenId = _requireVerifyingVvb(vintageId, v);
        if (tonnes == 0) revert ZeroTonnes();
        if (bufferBps >= BPS) revert InvalidBuffer(bufferBps);

        ITerritoryRegistry.Territory memory t = _territoryRegistry().getTerritory(v.territoryId);
        v.tonnes = tonnes;
        v.bufferBps = bufferBps;
        v.standardId = t.standardId;
        v.methodologyId = t.methodologyId;
        v.article6Mode = t.article6Mode;
        _setStatus(vintageId, v, VintageStatus.AUTHORIZED);
        emit IssuanceAuthorized(vintageId, vvbTokenId, tonnes, bufferBps, t.article6Mode);
    }

    // ------------------------------------------------------------------
    // Admin
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function attestArticle6(uint256 vintageId, bytes32 loaHash, bool correspondingAdjustment) external onlyAdmin {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.AUTHORIZED);
        if (v.article6Mode == ITerritoryRegistry.Article6Mode.NONE) revert Article6NotApplicable(vintageId);
        if (loaHash == bytes32(0)) revert EmptyHash();
        v.loaHash = loaHash;
        v.correspondingAdjustment = correspondingAdjustment;
        _setStatus(vintageId, v, VintageStatus.ART6_ATTESTED);
        emit Article6Attested(vintageId, loaHash, correspondingAdjustment);
    }

    // ------------------------------------------------------------------
    // IssuanceManager
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function markIssued(uint256 vintageId, address token) external {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        Vintage storage v = _vintage(vintageId);
        if (token == address(0)) revert ZeroAddress();
        if (v.status == VintageStatus.AUTHORIZED) {
            if (v.article6Mode != ITerritoryRegistry.Article6Mode.NONE) revert Article6AttestationRequired(vintageId);
        } else if (v.status != VintageStatus.ART6_ATTESTED) {
            revert InvalidVintageStatus(vintageId, v.status);
        }
        v.token = token;
        _setStatus(vintageId, v, VintageStatus.ISSUED);
        emit VintageIssued(vintageId, token);
    }

    /// @inheritdoc IVintageRegistry
    function markShortfallSettled(uint256 vintageId) external {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.SHORTFALL);
        _setStatus(vintageId, v, VintageStatus.VERIFIED);
        emit ShortfallSettled(vintageId, v.shortfallTonnes);
    }

    // ------------------------------------------------------------------
    // Ex-post monitoring
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function submitMonitoringReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external {
        Vintage storage v = _vintage(vintageId);
        if (v.status != VintageStatus.ISSUED && v.status != VintageStatus.MONITORING_REVISION) {
            revert InvalidVintageStatus(vintageId, v.status);
        }
        _requireProponent(v.territoryId, _territoryRegistry().getTerritory(v.territoryId));
        _requireReport(reportHash, uri);
        if (block.timestamp < v.periodEnd) revert PeriodNotEnded(v.periodEnd);
        v.monitoringReportHash = reportHash;
        _setStatus(vintageId, v, VintageStatus.MONITORING_SUBMITTED);
        emit MonitoringReportSubmitted(vintageId, reportHash, uri);
    }

    /// @inheritdoc IVintageRegistry
    function requestMonitoringRevision(uint256 vintageId, bytes32 commentHash) external {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.MONITORING_SUBMITTED);
        uint256 vvbTokenId = _requireTerritoryVvb(vintageId, v);
        if (commentHash == bytes32(0)) revert EmptyHash();
        _setStatus(vintageId, v, VintageStatus.MONITORING_REVISION);
        emit MonitoringRevisionRequested(vintageId, vvbTokenId, commentHash);
    }

    /// @inheritdoc IVintageRegistry
    function verifyMonitoring(uint256 vintageId, uint256 actualTonnes) external {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.MONITORING_SUBMITTED);
        uint256 vvbTokenId = _requireTerritoryVvb(vintageId, v);
        uint256 shortfall = actualTonnes < v.tonnes ? v.tonnes - actualTonnes : 0;
        v.actualTonnes = actualTonnes;
        v.shortfallTonnes = shortfall;
        _setStatus(vintageId, v, shortfall == 0 ? VintageStatus.VERIFIED : VintageStatus.SHORTFALL);
        emit MonitoringVerified(vintageId, vvbTokenId, actualTonnes, shortfall);
    }

    // ------------------------------------------------------------------
    // Anyone
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function resetForNewVvb(uint256 vintageId) external {
        Vintage storage v = _vintage(vintageId);
        VintageStatus s = v.status;
        if (
            s != VintageStatus.UNDER_VERIFICATION && s != VintageStatus.REVISION && s != VintageStatus.AUTHORIZED
                && s != VintageStatus.ART6_ATTESTED
        ) revert InvalidVintageStatus(vintageId, s);
        uint256 previous = v.vvbTokenId;
        uint256 standardId = _territoryRegistry().getTerritory(v.territoryId).standardId;
        if (_roleRegistry().isAccreditedVvb(previous, standardId)) revert VvbStillAccredited(vintageId, previous);

        v.vvbTokenId = 0;
        v.tonnes = 0;
        v.bufferBps = 0;
        v.standardId = 0;
        v.methodologyId = 0;
        v.article6Mode = ITerritoryRegistry.Article6Mode.NONE;
        v.loaHash = bytes32(0);
        v.correspondingAdjustment = false;
        _setStatus(vintageId, v, VintageStatus.REPORT_SUBMITTED);
        emit VintageReset(vintageId, previous);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function getVintage(uint256 vintageId) external view returns (Vintage memory) {
        return _vintage(vintageId);
    }

    /// @inheritdoc IVintageRegistry
    function statusOf(uint256 vintageId) external view returns (VintageStatus) {
        return _vintage(vintageId).status;
    }

    /// @inheritdoc IVintageRegistry
    function isRetirable(uint256 vintageId) external view returns (bool) {
        return _vintage(vintageId).status == VintageStatus.VERIFIED;
    }

    /// @inheritdoc IVintageRegistry
    function vintagesOf(uint256 territoryId) external view returns (uint256[] memory) {
        return _storage().territoryVintages[territoryId];
    }

    /// @inheritdoc IVintageRegistry
    function vintageCount() external view returns (uint256) {
        return _storage().vintageCount;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    function _validatedTerritory(uint256 territoryId) private view returns (ITerritoryRegistry.Territory memory t) {
        t = _territoryRegistry().getTerritory(territoryId);
        if (
            !t.standardPinned
                || (t.status != ITerritoryRegistry.TerritoryStatus.VALIDATED
                    && t.status != ITerritoryRegistry.TerritoryStatus.EXPIRED)
        ) revert TerritoryNotValidated(territoryId);
    }

    function _requireProponent(uint256 territoryId, ITerritoryRegistry.Territory memory t) private view {
        address caller = _msgSender();
        if (_participantNft().ownerOf(t.proponentTokenId) != caller) revert NotProponent(territoryId, caller);
        if (!_roleRegistry().hasRole(t.proponentTokenId, Roles.PROPONENT)) {
            revert MissingRole(t.proponentTokenId, Roles.PROPONENT);
        }
    }

    function _requireReport(bytes32 reportHash, string calldata uri) private pure {
        if (reportHash == bytes32(0) || bytes(uri).length == 0) revert EmptyHash();
    }

    /// @dev Caller must hold the territory's current VVB NFT, accredited for the territory standard,
    ///      and the territory must be VALIDATED or EXPIRED.
    function _requireTerritoryVvb(uint256 vintageId, Vintage storage v) private view returns (uint256 vvbTokenId) {
        ITerritoryRegistry.Territory memory t = _validatedTerritory(v.territoryId);
        vvbTokenId = t.vvbTokenId;
        if (vvbTokenId == 0) revert NoVvbAssigned(v.territoryId);
        address caller = _msgSender();
        if (_participantNft().ownerOf(vvbTokenId) != caller) revert NotTerritoryVvb(vintageId, caller);
        if (!_roleRegistry().isAccreditedVvb(vvbTokenId, t.standardId)) {
            revert VvbNotAccredited(vvbTokenId, t.standardId);
        }
    }

    function _requireVerifyingVvb(uint256 vintageId, Vintage storage v) private view returns (uint256 vvbTokenId) {
        vvbTokenId = _requireTerritoryVvb(vintageId, v);
        if (v.vvbTokenId != vvbTokenId) revert VvbChanged(vintageId, v.vvbTokenId, vvbTokenId);
    }

    function _vintage(uint256 vintageId) private view returns (Vintage storage v) {
        v = _storage().vintages[vintageId];
        if (v.status == VintageStatus.NONE) revert VintageNotFound(vintageId);
    }

    function _requireStatus(uint256 vintageId, Vintage storage v, VintageStatus expected) private view {
        if (v.status != expected) revert InvalidVintageStatus(vintageId, v.status);
    }

    function _setStatus(uint256 vintageId, Vintage storage v, VintageStatus to) private {
        VintageStatus from = v.status;
        v.status = to;
        emit VintageStatusChanged(vintageId, from, to);
    }

    function _territoryRegistry() private view returns (ITerritoryRegistry) {
        return ITerritoryRegistry(_module(ModuleKeys.TERRITORY_REGISTRY));
    }

    function _roleRegistry() private view returns (IRoleRegistry) {
        return IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY));
    }

    function _storage() private pure returns (VintageRegistryStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

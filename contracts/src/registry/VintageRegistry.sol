// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IVintageRegistry} from "../interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";
import {VintagePeriod} from "../libraries/VintagePeriod.sol";
import {IRetirementRegistry} from "../interfaces/IRetirementRegistry.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title VintageRegistry
/// @notice Vintage state machine, see docs/state-machine.md section 2. Issuance on verified actual results:
///         — -> REPORT_SUBMITTED (actual data, Proponent) -> UNDER_VERIFICATION (VVB) <-> REVISION
///         UNDER_VERIFICATION -> REJECTED (VVB) -> REPORT_SUBMITTED (Proponent)
///         UNDER_VERIFICATION -> AUTHORIZED (VVB) [-> ART6_ATTESTED (Admin, 6.2/6.4)] -> ISSUED (IssuanceManager)
///         Final monitoring, after the period ends:
///         ISSUED -> MONITORING_SUBMITTED (Proponent) <-> MONITORING_REVISION (VVB)
///         MONITORING_SUBMITTED -> VERIFIED | SHORTFALL (VVB)
///         Any issued status -> SHORTFALL (VVB correction); SHORTFALL -> VERIFIED only when covered.
///         Covered: tokens in circulation + retired tokens <= volume confirmed by the VVB.
contract VintageRegistry is IVintageRegistry, ModuleBase {
    uint16 public constant BPS = 10_000;
    uint256 public constant TONNE = 1e18;

    /// @dev `validFrom` ties the record to one validation of the territory.
    struct CreditingStart {
        uint64 start;
        uint64 validFrom;
    }

    /// @custom:storage-location erc7201:carboncore.storage.VintageRegistry
    struct VintageRegistryStorage {
        uint256 vintageCount;
        mapping(uint256 vintageId => Vintage) vintages;
        mapping(uint256 territoryId => uint256[] vintageIds) territoryVintages;
        mapping(uint256 territoryId => CreditingStart) creditingStarts;
        bool hasCreditingStarts;
        mapping(uint256 vintageId => CoverageDecision) decisions;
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
        whenOpen
        returns (uint256 vintageId)
    {
        ITerritoryRegistry.Territory memory t = _validatedTerritory(territoryId);
        _requireProponent(territoryId, t);
        _consumeOperation(t.proponentTokenId);
        _requireReport(reportHash, uri);

        _requireActive(ModuleKeys.VINTAGE_REGISTRY);
        uint64 periodEnd = VintagePeriod.endOf(periodStart);
        uint64 creditingStart = _creditingStart(territoryId, t);
        if (periodStart < creditingStart || periodEnd > t.validUntil) {
            revert PeriodOutsideValidity(periodStart, periodEnd, creditingStart, t.validUntil);
        }
        if (periodStart >= block.timestamp) revert PeriodNotStarted(periodStart);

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
    function resubmitReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external whenOpen {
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
    function setCreditingStart(uint256 territoryId, uint64 creditingStart, bytes32 basisHash) external whenOpen {
        uint256 vvbTokenId = _requireTerritoryVvb(territoryId, 0);
        if (basisHash == bytes32(0)) revert EmptyHash();
        uint64 validFrom = _territoryRegistry().getTerritory(territoryId).validFrom;
        if (creditingStart == 0 || creditingStart >= validFrom) {
            revert InvalidCreditingStart(creditingStart, validFrom);
        }
        _requireActive(ModuleKeys.VINTAGE_REGISTRY);
        _storage().hasCreditingStarts = true;
        _storage().creditingStarts[territoryId] = CreditingStart({start: creditingStart, validFrom: validFrom});
        emit CreditingStartSet(territoryId, vvbTokenId, creditingStart, basisHash);
    }

    /// @inheritdoc IVintageRegistry
    function startVerification(uint256 vintageId) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.REPORT_SUBMITTED);
        uint256 vvbTokenId = _requireTerritoryVvb(v.territoryId, vintageId);
        _consumeOperation(vvbTokenId);
        v.vvbTokenId = vvbTokenId;
        _setStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        emit VerificationStarted(vintageId, vvbTokenId);
    }

    /// @inheritdoc IVintageRegistry
    function requestRevision(uint256 vintageId, bytes32 commentHash) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        uint256 vvbTokenId = _requireVerifyingVvb(vintageId, v);
        if (commentHash == bytes32(0)) revert EmptyHash();
        _setStatus(vintageId, v, VintageStatus.REVISION);
        emit RevisionRequested(vintageId, vvbTokenId, commentHash);
    }

    /// @inheritdoc IVintageRegistry
    function reject(uint256 vintageId, bytes32 reasonHash) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        uint256 vvbTokenId = _requireVerifyingVvb(vintageId, v);
        if (reasonHash == bytes32(0)) revert EmptyHash();
        _setStatus(vintageId, v, VintageStatus.REJECTED);
        emit VintageRejected(vintageId, vvbTokenId, reasonHash);
    }

    /// @inheritdoc IVintageRegistry
    function authorize(uint256 vintageId, uint256 tonnes, uint16 bufferBps, uint64 verifiedThrough) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.UNDER_VERIFICATION);
        uint256 vvbTokenId = _requireVerifyingVvb(vintageId, v);
        if (tonnes == 0) revert ZeroTonnes();
        if (bufferBps >= BPS) revert InvalidBuffer(bufferBps);
        uint64 latest = block.timestamp < v.periodEnd ? uint64(block.timestamp) : v.periodEnd;
        if (verifiedThrough <= v.periodStart || verifiedThrough > latest) {
            revert InvalidVerifiedThrough(verifiedThrough, v.periodStart, latest);
        }

        ITerritoryRegistry.Territory memory t = _territoryRegistry().getTerritory(v.territoryId);
        v.tonnes = tonnes;
        v.bufferBps = bufferBps;
        v.verifiedThrough = verifiedThrough;
        v.standardId = t.standardId;
        v.methodologyId = t.methodologyId;
        v.article6Mode = t.article6Mode;
        _setStatus(vintageId, v, VintageStatus.AUTHORIZED);
        emit IssuanceAuthorized(vintageId, vvbTokenId, tonnes, bufferBps, t.article6Mode, verifiedThrough);
    }

    // ------------------------------------------------------------------
    // Admin
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function attestArticle6(uint256 vintageId, bytes32 loaHash, bool correspondingAdjustment)
        external
        whenOpen
        onlyAdmin
    {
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
    function markIssued(uint256 vintageId, address token) external whenOpen {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        Vintage storage v = _vintage(vintageId);
        if (token == address(0)) revert ZeroAddress();
        if (v.status == VintageStatus.AUTHORIZED) {
            if (v.article6Mode != ITerritoryRegistry.Article6Mode.NONE) revert Article6AttestationRequired(vintageId);
        } else if (v.status != VintageStatus.ART6_ATTESTED) {
            revert InvalidVintageStatus(vintageId, v.status);
        }
        if (!_roleRegistry().isAccreditedVvb(v.vvbTokenId, v.standardId)) {
            revert VvbNotAccredited(v.vvbTokenId, v.standardId);
        }
        v.token = token;
        v.actualTonnes = v.tonnes;
        _applyDecision(vintageId, DecisionKind.ISSUANCE, v.vvbTokenId, v.reportHash);
        _setStatus(vintageId, v, VintageStatus.ISSUED);
        emit VintageIssued(vintageId, token);
    }

    /// @inheritdoc IVintageRegistry
    function markShortfallSettled(uint256 vintageId) external whenOpen {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.SHORTFALL);
        if (v.shortfallProcessed) revert ShortfallAlreadyProcessed(vintageId);
        v.shortfallProcessed = true;
        uint256 processed = v.shortfallTonnes;
        uint256 remaining = _shortfall(vintageId, v);
        if (remaining == 0) {
            v.shortfallTonnes = 0;
            _setStatus(vintageId, v, VintageStatus.VERIFIED);
            emit ShortfallSettled(vintageId, processed);
        } else {
            v.shortfallTonnes = remaining;
            emit ShortfallRemaining(vintageId, remaining);
        }
    }

    // ------------------------------------------------------------------
    // After issuance
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function submitMonitoringReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external whenOpen {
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
    function requestMonitoringRevision(uint256 vintageId, bytes32 commentHash) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.MONITORING_SUBMITTED);
        uint256 vvbTokenId = _requireTerritoryVvb(v.territoryId, vintageId);
        if (commentHash == bytes32(0)) revert EmptyHash();
        _setStatus(vintageId, v, VintageStatus.MONITORING_REVISION);
        emit MonitoringRevisionRequested(vintageId, vvbTokenId, commentHash);
    }

    /// @inheritdoc IVintageRegistry
    function verifyMonitoring(uint256 vintageId, uint256 actualTonnes) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.MONITORING_SUBMITTED);
        uint256 vvbTokenId = _requireTerritoryVvb(v.territoryId, vintageId);
        uint256 shortfall = _recordActual(vintageId, v, actualTonnes);
        _setStatus(vintageId, v, shortfall == 0 ? VintageStatus.VERIFIED : VintageStatus.SHORTFALL);
        _applyDecision(vintageId, DecisionKind.MONITORING, vvbTokenId, v.monitoringReportHash);
        emit MonitoringVerified(vintageId, vvbTokenId, actualTonnes, shortfall);
    }

    /// @inheritdoc IVintageRegistry
    function correctVolume(uint256 vintageId, uint256 actualTonnes, bytes32 reasonHash) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        if (v.token == address(0)) revert InvalidVintageStatus(vintageId, v.status);
        uint256 vvbTokenId = _requireTerritoryVvb(v.territoryId, vintageId);
        if (reasonHash == bytes32(0)) revert EmptyHash();
        uint256 shortfall = _recordActual(vintageId, v, actualTonnes);
        // A correction must never overwrite a submitted monitoring report.
        _applyDecision(vintageId, DecisionKind.CORRECTION, vvbTokenId, reasonHash);
        if (shortfall > 0) {
            if (v.status != VintageStatus.SHORTFALL) _setStatus(vintageId, v, VintageStatus.SHORTFALL);
        } else if (v.status == VintageStatus.SHORTFALL) {
            _setStatus(vintageId, v, VintageStatus.VERIFIED);
        }
        emit VolumeCorrected(vintageId, vvbTokenId, actualTonnes, shortfall, reasonHash);
    }

    // ------------------------------------------------------------------
    // Anyone
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageRegistry
    function confirmCoverage(uint256 vintageId) external whenOpen {
        Vintage storage v = _vintage(vintageId);
        _requireStatus(vintageId, v, VintageStatus.SHORTFALL);
        uint256 remaining = _shortfall(vintageId, v);
        if (remaining > 0) revert NotCovered(vintageId, remaining);
        uint256 processed = v.shortfallTonnes;
        v.shortfallTonnes = 0;
        _setStatus(vintageId, v, VintageStatus.VERIFIED);
        emit ShortfallSettled(vintageId, processed);
    }

    /// @inheritdoc IVintageRegistry
    function resetForNewVvb(uint256 vintageId) external whenOpen {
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
        v.verifiedThrough = 0;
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
        Vintage storage stored = _vintage(vintageId);
        Vintage memory snapshot = stored;
        // A later burn (including a territory reversal) can change the gap independently.
        // Keep the lock until confirmCoverage or settlement explicitly closes it.
        if (snapshot.status == VintageStatus.SHORTFALL) snapshot.shortfallTonnes = _shortfall(vintageId, stored);
        return snapshot;
    }

    /// @inheritdoc IVintageRegistry
    function coverageDecision(uint256 vintageId) external view returns (CoverageDecision memory) {
        _vintage(vintageId);
        return _storage().decisions[vintageId];
    }

    function _applyDecision(uint256 vintageId, DecisionKind kind, uint256 vvbTokenId, bytes32 basisHash) private {
        CoverageDecision storage decision = _storage().decisions[vintageId];
        decision.revision++;
        decision.blockNumber = block.number;
        decision.vvbTokenId = vvbTokenId;
        decision.basisHash = basisHash;
        decision.kind = kind;
    }

    /// @inheritdoc IVintageRegistry
    function statusOf(uint256 vintageId) external view returns (VintageStatus) {
        return _vintage(vintageId).status;
    }

    /// @inheritdoc IVintageRegistry
    function isRetirable(uint256 vintageId) external view returns (bool) {
        Vintage storage v = _vintage(vintageId);
        return v.token != address(0) && v.status != VintageStatus.SHORTFALL;
    }

    /// @inheritdoc IVintageRegistry
    function creditingStartOf(uint256 territoryId) external view returns (uint64) {
        return _creditingStart(territoryId, _territoryRegistry().getTerritory(territoryId));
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
    ///      `vintageId` is only used in the error (0 for territory-level actions).
    function _requireTerritoryVvb(uint256 territoryId, uint256 vintageId) private view returns (uint256 vvbTokenId) {
        ITerritoryRegistry.Territory memory t = _validatedTerritory(territoryId);
        vvbTokenId = t.vvbTokenId;
        if (vvbTokenId == 0) revert NoVvbAssigned(territoryId);
        address caller = _msgSender();
        if (_participantNft().ownerOf(vvbTokenId) != caller) revert NotTerritoryVvb(vintageId, caller);
        if (!_roleRegistry().isAccreditedVvb(vvbTokenId, t.standardId)) {
            revert VvbNotAccredited(vvbTokenId, t.standardId);
        }
    }

    function _requireVerifyingVvb(uint256 vintageId, Vintage storage v) private view returns (uint256 vvbTokenId) {
        vvbTokenId = _requireTerritoryVvb(v.territoryId, vintageId);
        if (v.vvbTokenId != vvbTokenId) revert VvbChanged(vintageId, v.vvbTokenId, vvbTokenId);
    }

    /// @notice An empty vintage list alone does not exclude prior VVB decisions.
    function hasHistory() external view returns (bool) {
        return _storage().vintageCount != 0 || _storage().hasCreditingStarts;
    }

    function _creditingStart(uint256 territoryId, ITerritoryRegistry.Territory memory t) private view returns (uint64) {
        CreditingStart storage c = _storage().creditingStarts[territoryId];
        return c.start != 0 && c.validFrom == t.validFrom ? c.start : t.validFrom;
    }

    function _recordActual(uint256 vintageId, Vintage storage v, uint256 actualTonnes)
        private
        returns (uint256 shortfall)
    {
        v.actualTonnes = actualTonnes;
        shortfall = _shortfall(vintageId, v);
        v.shortfallTonnes = shortfall;
        v.shortfallProcessed = false;
    }

    /// @dev Whole tonnes, rounded up, by which circulation plus retired tokens exceed the confirmed volume.
    function _shortfall(uint256 vintageId, Vintage storage v) private view returns (uint256) {
        uint256 liability = IERC20(v.token).totalSupply()
            + IRetirementRegistry(_module(ModuleKeys.RETIREMENT_REGISTRY)).retiredAmount(vintageId);
        // Compared in tonnes, so that a large `actualTonnes` cannot overflow.
        uint256 liabilityTonnes = Math.ceilDiv(liability, TONNE);
        return liabilityTonnes > v.actualTonnes ? liabilityTonnes - v.actualTonnes : 0;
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

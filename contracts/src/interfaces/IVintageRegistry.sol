// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {ITerritoryRegistry} from "./ITerritoryRegistry.sol";

/// @title IVintageRegistry
/// @notice Vintage state machine (docs/state-machine.md, section 2). Only actual results are issued:
///         the VVB confirms the tonnes achieved up to `verifiedThrough`, a moment that has already passed.
///         Issuance is possible during the period or after it; a forecast is never a basis for issuance.
///         One issuance per vintage: the part of the period after `verifiedThrough` is not issued.
///         After the period ends a final monitoring report confirms the whole period. The VVB can lower
///         the confirmed volume at any time after issuance; while tokens in circulation plus retired
///         tokens exceed it, the vintage stays in SHORTFALL and cannot be retired.
interface IVintageRegistry {
    enum VintageStatus {
        NONE,
        // before issuance
        REPORT_SUBMITTED,
        UNDER_VERIFICATION,
        REVISION,
        REJECTED,
        AUTHORIZED,
        ART6_ATTESTED,
        ISSUED,
        // after issuance
        MONITORING_SUBMITTED,
        MONITORING_REVISION,
        SHORTFALL,
        VERIFIED
    }

    /// @dev standardId, methodologyId and article6Mode are snapshotted from the territory at authorization.
    ///      New fields go to the end only: a deployed IssuanceManager decodes the leading fields.
    enum DecisionKind {
        NONE,
        ISSUANCE,
        MONITORING,
        CORRECTION
    }

    /// @dev The current VVB decision, separate from pending reports and the issuance metadata.
    struct CoverageDecision {
        uint256 revision;
        uint256 blockNumber;
        uint256 vvbTokenId;
        bytes32 basisHash;
        DecisionKind kind;
    }

    struct Vintage {
        uint256 territoryId;
        uint64 periodStart;
        uint64 periodEnd;
        VintageStatus status;
        bytes32 reportHash;
        uint256 vvbTokenId;
        uint256 tonnes;
        uint16 bufferBps;
        uint256 standardId;
        uint256 methodologyId;
        ITerritoryRegistry.Article6Mode article6Mode;
        bytes32 loaHash;
        bool correspondingAdjustment;
        address token;
        bytes32 monitoringReportHash;
        uint256 actualTonnes;
        uint256 shortfallTonnes;
        /// @dev Exclusive end (UTC) of the part of the period whose actual result the VVB confirmed.
        uint64 verifiedThrough;
        /// @dev True once the current shortfall has been through the reversal waterfall.
        bool shortfallProcessed;
    }

    error VintageNotFound(uint256 vintageId);
    error InvalidVintageStatus(uint256 vintageId, VintageStatus current);
    error TerritoryNotValidated(uint256 territoryId);
    error PeriodOutsideValidity(uint64 periodStart, uint64 periodEnd, uint64 validFrom, uint64 validUntil);
    error PeriodNotStarted(uint64 periodStart);
    error InvalidVerifiedThrough(uint64 verifiedThrough, uint64 periodStart, uint64 latest);
    error InvalidCreditingStart(uint64 creditingStart, uint64 validFrom);
    error ShortfallAlreadyProcessed(uint256 vintageId);
    error NotCovered(uint256 vintageId, uint256 shortfallTonnes);
    error PeriodNotEnded(uint64 periodEnd);
    error PeriodOverlaps(uint256 territoryId, uint256 existingVintageId);
    error EmptyHash();
    error NotProponent(uint256 territoryId, address caller);
    error MissingRole(uint256 tokenId, bytes32 role);
    error NotTerritoryVvb(uint256 vintageId, address caller);
    error NoVvbAssigned(uint256 territoryId);
    error VvbChanged(uint256 vintageId, uint256 verifyingVvbTokenId, uint256 currentVvbTokenId);
    error VvbNotAccredited(uint256 vvbTokenId, uint256 standardId);
    error VvbStillAccredited(uint256 vintageId, uint256 vvbTokenId);
    error ZeroTonnes();
    error InvalidBuffer(uint16 bufferBps);
    error Article6NotApplicable(uint256 vintageId);
    error Article6AttestationRequired(uint256 vintageId);
    error ZeroAddress();

    event VintageStatusChanged(uint256 indexed vintageId, VintageStatus indexed from, VintageStatus indexed to);
    event ReportSubmitted(
        uint256 indexed vintageId,
        uint256 indexed territoryId,
        uint64 periodStart,
        uint64 periodEnd,
        bytes32 reportHash,
        string uri
    );
    event VerificationStarted(uint256 indexed vintageId, uint256 indexed vvbTokenId);
    event RevisionRequested(uint256 indexed vintageId, uint256 indexed vvbTokenId, bytes32 commentHash);
    event VintageRejected(uint256 indexed vintageId, uint256 indexed vvbTokenId, bytes32 reasonHash);
    event IssuanceAuthorized(
        uint256 indexed vintageId,
        uint256 indexed vvbTokenId,
        uint256 tonnes,
        uint16 bufferBps,
        ITerritoryRegistry.Article6Mode article6Mode,
        uint64 verifiedThrough
    );
    event CreditingStartSet(
        uint256 indexed territoryId, uint256 indexed vvbTokenId, uint64 creditingStart, bytes32 basisHash
    );
    event Article6Attested(uint256 indexed vintageId, bytes32 loaHash, bool correspondingAdjustment);
    event VintageIssued(uint256 indexed vintageId, address indexed token);
    event VintageReset(uint256 indexed vintageId, uint256 indexed previousVvbTokenId);
    event MonitoringReportSubmitted(uint256 indexed vintageId, bytes32 reportHash, string uri);
    event MonitoringRevisionRequested(uint256 indexed vintageId, uint256 indexed vvbTokenId, bytes32 commentHash);
    event MonitoringVerified(
        uint256 indexed vintageId, uint256 indexed vvbTokenId, uint256 actualTonnes, uint256 shortfallTonnes
    );
    event ShortfallSettled(uint256 indexed vintageId, uint256 shortfallTonnes);
    /// @notice The reversal could not cover the shortfall; the vintage stays in SHORTFALL.
    event ShortfallRemaining(uint256 indexed vintageId, uint256 shortfallTonnes);
    event VolumeCorrected(
        uint256 indexed vintageId,
        uint256 indexed vvbTokenId,
        uint256 actualTonnes,
        uint256 shortfallTonnes,
        bytes32 reasonHash
    );

    // --- before issuance: Proponent ---
    /// @notice — -> REPORT_SUBMITTED (actual monitoring data). Period: starts on 1 January 00:00 UTC ->
    ///         calendar year, otherwise 365 days. It must have started, must lie inside
    ///         [creditingStartOf(territoryId), validUntil] and must not overlap other vintages of the territory.
    function submitReport(uint256 territoryId, uint64 periodStart, bytes32 reportHash, string calldata uri)
        external
        returns (uint256 vintageId);

    /// @notice REVISION -> UNDER_VERIFICATION, or REJECTED -> REPORT_SUBMITTED.
    function resubmitReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external;

    // --- before issuance: VVB of the territory ---
    /// @notice Records that results are creditable from a date before the validation of the territory.
    ///         Valid for the current validation only; `basisHash` = the VVB document that justifies it.
    function setCreditingStart(uint256 territoryId, uint64 creditingStart, bytes32 basisHash) external;

    function startVerification(uint256 vintageId) external;

    function requestRevision(uint256 vintageId, bytes32 commentHash) external;

    function reject(uint256 vintageId, bytes32 reasonHash) external;

    /// @notice UNDER_VERIFICATION -> AUTHORIZED. `tonnes` = actual whole tonnes achieved from the period start
    ///         to `verifiedThrough` (exclusive, not in the future, not after the period end); bufferBps < 10000.
    function authorize(uint256 vintageId, uint256 tonnes, uint16 bufferBps, uint64 verifiedThrough) external;

    // --- Admin (Article 6.2 / 6.4 only) ---
    function attestArticle6(uint256 vintageId, bytes32 loaHash, bool correspondingAdjustment) external;

    // --- IssuanceManager ---
    /// @notice AUTHORIZED (no Article 6) | ART6_ATTESTED -> ISSUED. The verifying VVB must still be accredited.
    function markIssued(uint256 vintageId, address token) external;

    /// @notice After the reversal waterfall: SHORTFALL -> VERIFIED if the vintage is covered, otherwise it stays
    ///         in SHORTFALL. Runs once per VVB decision, so nobody can repeat the burn.
    function markShortfallSettled(uint256 vintageId) external;

    // --- after issuance ---
    /// @notice Proponent: ISSUED | MONITORING_REVISION -> MONITORING_SUBMITTED, after the period has ended.
    function submitMonitoringReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external;

    /// @notice VVB: MONITORING_SUBMITTED -> MONITORING_REVISION.
    function requestMonitoringRevision(uint256 vintageId, bytes32 commentHash) external;

    /// @notice VVB: MONITORING_SUBMITTED -> VERIFIED (actual >= issued) | SHORTFALL (actual < issued).
    function verifyMonitoring(uint256 vintageId, uint256 actualTonnes) external;

    /// @notice VVB: records a new confirmed volume of an issued vintage. -> SHORTFALL if tokens in circulation
    ///         plus retired tokens exceed it; a covered SHORTFALL -> VERIFIED; otherwise the status is kept.
    function correctVolume(uint256 vintageId, uint256 actualTonnes, bytes32 reasonHash) external;

    // --- anyone ---
    /// @notice SHORTFALL -> VERIFIED once circulation plus retired tokens no longer exceed the confirmed volume.
    function confirmCoverage(uint256 vintageId) external;

    /// @notice Returns an unissued vintage (UNDER_VERIFICATION, REVISION, AUTHORIZED, ART6_ATTESTED)
    ///         to REPORT_SUBMITTED when its verifying VVB has lost accreditation.
    function resetForNewVvb(uint256 vintageId) external;

    // --- views ---
    function getVintage(uint256 vintageId) external view returns (Vintage memory);

    /// @notice Latest applied volume decision. No revision exists before issuance.
    function coverageDecision(uint256 vintageId) external view returns (CoverageDecision memory);

    function statusOf(uint256 vintageId) external view returns (VintageStatus);

    /// @notice Validity start, or the earlier date recorded by the VVB for the current validation.
    function creditingStartOf(uint256 territoryId) external view returns (uint64);

    /// @notice True for issued vintages that are not in SHORTFALL.
    function isRetirable(uint256 vintageId) external view returns (bool);

    function vintagesOf(uint256 territoryId) external view returns (uint256[] memory);

    function vintageCount() external view returns (uint256);
}

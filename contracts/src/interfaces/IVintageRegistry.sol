// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {ITerritoryRegistry} from "./ITerritoryRegistry.sol";

/// @title IVintageRegistry
/// @notice Vintage state machine (docs/state-machine.md, section 2). Vintages are issued ex-ante:
///         a forecast report is verified and issued before the period starts; after the period ends
///         an actual (ex-post) monitoring report is verified. A shortfall is reversed by IssuanceManager.
///         Retirement is allowed only for VERIFIED vintages.
interface IVintageRegistry {
    enum VintageStatus {
        NONE,
        // ex-ante
        REPORT_SUBMITTED,
        UNDER_VERIFICATION,
        REVISION,
        REJECTED,
        AUTHORIZED,
        ART6_ATTESTED,
        ISSUED,
        // ex-post
        MONITORING_SUBMITTED,
        MONITORING_REVISION,
        SHORTFALL,
        VERIFIED
    }

    /// @dev standardId, methodologyId and article6Mode are snapshotted from the territory at authorization.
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
    }

    error VintageNotFound(uint256 vintageId);
    error InvalidVintageStatus(uint256 vintageId, VintageStatus current);
    error TerritoryNotValidated(uint256 territoryId);
    error PeriodOutsideValidity(uint64 periodStart, uint64 periodEnd, uint64 validFrom, uint64 validUntil);
    error PeriodAlreadyStarted(uint64 periodStart);
    error TooEarly(uint64 periodStart, uint64 earliestSubmission);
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
        ITerritoryRegistry.Article6Mode article6Mode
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

    // --- ex-ante: Proponent ---
    /// @notice — -> REPORT_SUBMITTED (forecast). Period: starts on 1 January 00:00 UTC -> calendar year,
    ///         otherwise 365 days. It must lie inside [validFrom, validUntil], must not have started, the
    ///         submission must be no earlier than ReferenceRegistry.issuanceLeadTime() before its start,
    ///         and it must not overlap other vintages of the territory.
    function submitReport(uint256 territoryId, uint64 periodStart, bytes32 reportHash, string calldata uri)
        external
        returns (uint256 vintageId);

    /// @notice REVISION -> UNDER_VERIFICATION, or REJECTED -> REPORT_SUBMITTED.
    function resubmitReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external;

    // --- ex-ante: VVB of the territory ---
    function startVerification(uint256 vintageId) external;

    function requestRevision(uint256 vintageId, bytes32 commentHash) external;

    function reject(uint256 vintageId, bytes32 reasonHash) external;

    /// @notice UNDER_VERIFICATION -> AUTHORIZED. Whole tonnes; bufferBps < 10000.
    function authorize(uint256 vintageId, uint256 tonnes, uint16 bufferBps) external;

    // --- Admin (Article 6.2 / 6.4 only) ---
    function attestArticle6(uint256 vintageId, bytes32 loaHash, bool correspondingAdjustment) external;

    // --- IssuanceManager ---
    /// @notice AUTHORIZED (no Article 6) | ART6_ATTESTED -> ISSUED.
    function markIssued(uint256 vintageId, address token) external;

    /// @notice SHORTFALL -> VERIFIED once the shortfall has been reversed.
    function markShortfallSettled(uint256 vintageId) external;

    // --- ex-post ---
    /// @notice Proponent: ISSUED | MONITORING_REVISION -> MONITORING_SUBMITTED, after the period has ended.
    function submitMonitoringReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external;

    /// @notice VVB: MONITORING_SUBMITTED -> MONITORING_REVISION.
    function requestMonitoringRevision(uint256 vintageId, bytes32 commentHash) external;

    /// @notice VVB: MONITORING_SUBMITTED -> VERIFIED (actual >= issued) | SHORTFALL (actual < issued).
    function verifyMonitoring(uint256 vintageId, uint256 actualTonnes) external;

    // --- anyone ---
    /// @notice Returns an unissued vintage (UNDER_VERIFICATION, REVISION, AUTHORIZED, ART6_ATTESTED)
    ///         to REPORT_SUBMITTED when its verifying VVB has lost accreditation.
    function resetForNewVvb(uint256 vintageId) external;

    // --- views ---
    function getVintage(uint256 vintageId) external view returns (Vintage memory);

    function statusOf(uint256 vintageId) external view returns (VintageStatus);

    /// @notice True only for VERIFIED vintages.
    function isRetirable(uint256 vintageId) external view returns (bool);

    function vintagesOf(uint256 territoryId) external view returns (uint256[] memory);

    function vintageCount() external view returns (uint256);
}

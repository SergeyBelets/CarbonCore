// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {ITerritoryRegistry} from "./ITerritoryRegistry.sol";

/// @title IVintageRegistry
/// @notice Vintage state machine (docs/state-machine.md, section 2).
///         A vintage is a one-year (365 days) monitoring period of a validated territory.
interface IVintageRegistry {
    enum VintageStatus {
        NONE,
        REPORT_SUBMITTED,
        UNDER_VERIFICATION,
        REVISION,
        REJECTED,
        AUTHORIZED,
        ART6_ATTESTED,
        ISSUED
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
    }

    error VintageNotFound(uint256 vintageId);
    error InvalidVintageStatus(uint256 vintageId, VintageStatus current);
    error TerritoryNotValidated(uint256 territoryId);
    error PeriodOutsideValidity(uint64 periodStart, uint64 periodEnd, uint64 validFrom, uint64 validUntil);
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

    // Proponent
    /// @notice — -> REPORT_SUBMITTED. The period [periodStart, periodStart + 365 days) must lie inside
    ///         [validFrom, validUntil] of the territory, must have ended, and must not overlap other vintages.
    function submitReport(uint256 territoryId, uint64 periodStart, bytes32 reportHash, string calldata uri)
        external
        returns (uint256 vintageId);

    /// @notice REVISION -> UNDER_VERIFICATION, or REJECTED -> REPORT_SUBMITTED.
    function resubmitReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external;

    // VVB of the territory
    function startVerification(uint256 vintageId) external;

    function requestRevision(uint256 vintageId, bytes32 commentHash) external;

    function reject(uint256 vintageId, bytes32 reasonHash) external;

    /// @notice UNDER_VERIFICATION -> AUTHORIZED. Whole tonnes; bufferBps < 10000.
    function authorize(uint256 vintageId, uint256 tonnes, uint16 bufferBps) external;

    // Admin (Article 6.2 / 6.4 only)
    function attestArticle6(uint256 vintageId, bytes32 loaHash, bool correspondingAdjustment) external;

    // IssuanceManager
    /// @notice AUTHORIZED (no Article 6) | ART6_ATTESTED -> ISSUED.
    function markIssued(uint256 vintageId, address token) external;

    // Anyone
    /// @notice Returns an unissued vintage (UNDER_VERIFICATION, REVISION, AUTHORIZED, ART6_ATTESTED)
    ///         to REPORT_SUBMITTED when its verifying VVB has lost accreditation.
    function resetForNewVvb(uint256 vintageId) external;

    function getVintage(uint256 vintageId) external view returns (Vintage memory);

    function statusOf(uint256 vintageId) external view returns (VintageStatus);

    function vintagesOf(uint256 territoryId) external view returns (uint256[] memory);

    function vintageCount() external view returns (uint256);
}

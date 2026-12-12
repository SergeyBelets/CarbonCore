// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IVintageRegistry
/// @notice Vintage state machine (docs/state-machine.md, section 2).
///         A vintage is a one-year monitoring period of a VALIDATED territory.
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

    struct Vintage {
        uint256 territoryId;
        uint64 periodStart;
        uint64 periodEnd;
        VintageStatus status;
        bytes32 reportHash;
        uint256 authorizedTonnes;
        uint16 bufferBps;
        bytes32 loaHash;
        bool correspondingAdjustment;
        address token;
    }

    event VintageStatusChanged(uint256 indexed vintageId, VintageStatus indexed from, VintageStatus indexed to);
    event ReportSubmitted(
        uint256 indexed vintageId, uint256 indexed territoryId, uint64 periodStart, bytes32 reportHash
    );
    event IssuanceAuthorized(uint256 indexed vintageId, uint256 tonnes, uint16 bufferBps);
    event Article6Attested(uint256 indexed vintageId, bytes32 loaHash, bool correspondingAdjustment);

    // Proponent
    function submitReport(uint256 territoryId, uint64 periodStart, bytes32 reportHash, string calldata uri)
        external
        returns (uint256 vintageId);

    function resubmitReport(uint256 vintageId, bytes32 reportHash, string calldata uri) external;

    // VVB of the territory
    function startVerification(uint256 vintageId) external;

    function requestRevision(uint256 vintageId, bytes32 commentHash) external;

    function reject(uint256 vintageId, bytes32 reasonHash) external;

    function authorize(uint256 vintageId, uint256 tonnes, uint16 bufferBps) external;

    // Admin (Article 6.2 / 6.4 only)
    function attestArticle6(uint256 vintageId, bytes32 loaHash, bool correspondingAdjustment) external;

    // IssuanceManager
    function markIssued(uint256 vintageId, address token) external;

    /// @notice Returns unissued vintages of a territory to REPORT_SUBMITTED after a VVB change.
    function resetForNewVvb(uint256 vintageId) external;

    function getVintage(uint256 vintageId) external view returns (Vintage memory);

    function statusOf(uint256 vintageId) external view returns (VintageStatus);
}

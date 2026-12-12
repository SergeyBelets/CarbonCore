// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title ITerritoryRegistry
/// @notice Territory state machine (docs/state-machine.md, section 1).
///         There is no generic setStatus: every transition has its own function and event.
interface ITerritoryRegistry {
    /// @dev EXPIRED is never stored: statusOf() returns it for a stored VALIDATED
    ///      territory when block.timestamp > validUntil.
    enum TerritoryStatus {
        NONE,
        DRAFT,
        SUBMITTED,
        INVOICED,
        PAID,
        ONBOARDED,
        VVB_REQUESTED,
        UNDER_VALIDATION,
        REVISION,
        REJECTED,
        VALIDATED,
        EXPIRED
    }

    enum Article6Mode {
        NONE,
        ARTICLE_6_2,
        ARTICLE_6_4
    }

    struct Territory {
        uint256 proponentTokenId;
        TerritoryStatus status;
        bytes32 geometryHash;
        bytes32 documentsRoot;
        uint256 standardId;
        bool standardPinned;
        uint256 vvbTokenId;
        uint256 methodologyId;
        Article6Mode article6Mode;
        uint64 validFrom;
        uint64 validUntil;
        bool warningsReviewed;
        uint256 issuedVintages;
    }

    // --- errors ---
    error TerritoryNotFound(uint256 territoryId);
    error InvalidStatus(uint256 territoryId, TerritoryStatus current);
    error NotTokenOwner(uint256 tokenId, address caller);
    error MissingRole(uint256 tokenId, bytes32 role);
    error NotProponent(uint256 territoryId, uint256 tokenId);
    error NotAssignedVvb(uint256 territoryId, uint256 tokenId);
    error VvbNotAccredited(uint256 vvbTokenId, uint256 standardId);
    error VvbStillAccredited(uint256 territoryId, uint256 vvbTokenId);
    error VvbAlreadyAssigned(uint256 territoryId, uint256 vvbTokenId);
    error NoVvbAssigned(uint256 territoryId);
    error StandardNotActive(uint256 standardId);
    error StandardMismatch(uint256 territoryId, uint256 pinnedStandardId, uint256 requestedStandardId);
    error MethodologyNotActive(uint256 standardId, uint256 methodologyId);
    error UnknownDocumentType(uint256 documentTypeId);
    error MissingDocumentType(uint256 territoryId, uint256 documentTypeId);
    error EmptyHash();
    error ValidUntilInPast(uint64 validUntil);
    error WarningsNotReviewed(uint256 territoryId);
    error NotValidatedYet(uint256 territoryId);
    error UnauthorizedModule(address caller);

    // --- events ---
    event TerritoryCreated(uint256 indexed territoryId, uint256 indexed proponentTokenId, bytes32 geometryHash);
    event GeometryUpdated(uint256 indexed territoryId, bytes32 geometryHash);
    event DocumentAdded(
        uint256 indexed territoryId,
        uint256 indexed documentTypeId,
        bytes32 documentHash,
        string uri,
        bytes32 documentsRoot
    );
    event StatusChanged(uint256 indexed territoryId, TerritoryStatus indexed from, TerritoryStatus indexed to);
    event ValidationRequested(uint256 indexed territoryId, uint256 indexed vvbTokenId, uint256 indexed standardId);
    event ValidationDeclined(uint256 indexed territoryId, uint256 indexed vvbTokenId, bytes32 reasonHash);
    event RevisionRequested(uint256 indexed territoryId, uint256 indexed vvbTokenId, bytes32 commentHash);
    event TerritoryRejected(uint256 indexed territoryId, uint256 indexed vvbTokenId, bytes32 reasonHash);
    event TerritoryValidated(
        uint256 indexed territoryId,
        uint256 indexed vvbTokenId,
        uint256 indexed standardId,
        uint256 methodologyId,
        Article6Mode article6Mode,
        uint64 validUntil,
        bytes32 reportHash
    );
    event VvbRemoved(uint256 indexed territoryId, uint256 indexed vvbTokenId);
    event VvbReassigned(uint256 indexed territoryId, uint256 indexed vvbTokenId);
    event IssuanceRecorded(uint256 indexed territoryId, uint256 issuedVintages);

    // --- Proponent ---
    function createTerritory(uint256 proponentTokenId, bytes32 geometryHash) external returns (uint256 territoryId);

    /// @notice DRAFT only.
    function updateGeometry(uint256 territoryId, bytes32 geometryHash) external;

    /// @notice Allowed in DRAFT, ONBOARDED, REVISION, EXPIRED.
    function addDocument(uint256 territoryId, uint256 documentTypeId, bytes32 documentHash, string calldata uri)
        external;

    /// @notice DRAFT -> SUBMITTED. Requires geometry hash and the onboarding document set.
    function submit(uint256 territoryId) external;

    /// @notice SUBMITTED | INVOICED -> DRAFT. An open onboarding invoice is cancelled.
    function withdrawSubmission(uint256 territoryId) external;

    /// @notice ONBOARDED | EXPIRED -> VVB_REQUESTED.
    function requestValidation(uint256 territoryId, uint256 vvbTokenId, uint256 standardId) external;

    /// @notice VVB_REQUESTED -> ONBOARDED.
    function withdrawValidationRequest(uint256 territoryId) external;

    /// @notice REVISION -> UNDER_VALIDATION.
    function resubmitForValidation(uint256 territoryId) external;

    /// @notice Assigns a new VVB after the previous one lost accreditation
    ///         (VVB_REQUESTED or VALIDATED with no VVB assigned). Same standard only.
    function reassignVvb(uint256 territoryId, uint256 vvbTokenId) external;

    // --- VVB ---
    /// @notice VVB_REQUESTED -> ONBOARDED.
    function declineValidation(uint256 territoryId, bytes32 reasonHash) external;

    /// @notice VVB_REQUESTED -> UNDER_VALIDATION.
    function acceptValidation(uint256 territoryId) external;

    /// @notice UNDER_VALIDATION -> REVISION.
    function requestRevision(uint256 territoryId, bytes32 commentHash) external;

    /// @notice UNDER_VALIDATION -> REJECTED (final).
    function reject(uint256 territoryId, bytes32 reasonHash) external;

    /// @notice UNDER_VALIDATION -> VALIDATED. Pins the standard forever.
    function validate(
        uint256 territoryId,
        uint256 methodologyId,
        Article6Mode article6Mode,
        uint64 validUntil,
        bool warningsReviewed,
        bytes32 reportHash
    ) external;

    // --- anyone ---
    /// @notice Applies a VVB accreditation revocation to a territory.
    ///         VVB_REQUESTED | UNDER_VALIDATION | REVISION | VALIDATED without issuances -> VVB_REQUESTED.
    ///         VALIDATED with issuances: status kept, VVB removed.
    function applyVvbRevocation(uint256 territoryId) external;

    // --- modules ---
    /// @notice InvoiceManager: SUBMITTED -> INVOICED.
    function onOnboardingInvoiceIssued(uint256 territoryId) external;

    /// @notice InvoiceManager: INVOICED -> PAID (fiat payment claimed).
    function onOnboardingPaymentClaimed(uint256 territoryId) external;

    /// @notice InvoiceManager: INVOICED -> ONBOARDED (stablecoin) | PAID -> ONBOARDED (Admin confirmation).
    function onOnboardingConfirmed(uint256 territoryId) external;

    /// @notice InvoiceManager: PAID -> INVOICED (payment not received).
    function onOnboardingPaymentRejected(uint256 territoryId) external;

    /// @notice IssuanceManager: records an issued vintage. Territory must have been validated.
    function recordIssuance(uint256 territoryId) external;

    // --- views ---
    function statusOf(uint256 territoryId) external view returns (TerritoryStatus);

    function getTerritory(uint256 territoryId) external view returns (Territory memory);

    function ownerOfTerritory(uint256 territoryId) external view returns (address);

    function hasDocumentType(uint256 territoryId, uint256 documentTypeId) external view returns (bool);

    function territoryCount() external view returns (uint256);
}

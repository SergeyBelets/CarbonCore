// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IRetirementRegistry
/// @notice Burns vintage tokens and records the retirement. Certificates are generated off-chain from events.
///         VintageToken enforces the post-issuance shortfall lock. Retired entries are permanent.
interface IRetirementRegistry {
    struct Retirement {
        uint256 participantTokenId;
        address holder;
        address token;
        uint256 vintageId;
        uint256 territoryId;
        uint256 amount;
        string beneficiary;
        bytes32 purposeHash;
        bool correspondingAdjustment;
        uint64 timestamp;
    }

    enum NameStatus {
        DECLARED,
        VERIFIED,
        CORRECTED,
        DISPUTED
    }

    /// @dev An annotation to the original receipt. The source identifies the external record and version.
    struct BeneficiaryReview {
        uint256 revision;
        uint256 vvbTokenId;
        address reviewer;
        bytes32 sourceHash;
        NameStatus status;
        string organisation;
    }

    error ReviewNotAllowed();
    error StaleReview(uint256 expected, uint256 current);
    error InvalidOrganisation();
    error NotVintageToken(address token);
    error ZeroAmount();
    error EmptyBeneficiary();
    error EmptyHash();
    error MissingRole(uint256 tokenId, bytes32 role);
    error RetirementNotFound(uint256 retirementId);

    event BeneficiaryReviewed(
        uint256 indexed retirementId,
        uint256 indexed revision,
        uint256 indexed vvbTokenId,
        address reviewer,
        bytes32 sourceHash,
        NameStatus status,
        string organisation
    );

    event Retired(
        uint256 indexed retirementId,
        uint256 indexed vintageId,
        address indexed holder,
        uint256 participantTokenId,
        address token,
        uint256 amount,
        string beneficiary,
        bytes32 purposeHash,
        bool correspondingAdjustment
    );

    /// @notice Buyer (on behalf of participantTokenId) burns `amount` of its unlocked vintage tokens.
    /// @param beneficiary Organisation name shown on the certificate. Must not contain personal data.
    function retire(
        uint256 participantTokenId,
        address token,
        uint256 amount,
        string calldata beneficiary,
        bytes32 purposeHash
    ) external returns (uint256 retirementId);

    function getRetirement(uint256 retirementId) external view returns (Retirement memory);

    /// @notice Annotate a receipt with the organisation checked by its territory's independent, accredited VVB.
    /// @dev Use a commitment to the registry source and its version. Never publish personal data.
    function reviewBeneficiary(
        uint256 retirementId,
        uint256 expectedRevision,
        string calldata organisation,
        bytes32 sourceHash
    ) external;

    /// @notice Indicate that the identity is disputed without changing the historical declaration.
    function disputeBeneficiary(uint256 retirementId, uint256 expectedRevision, bytes32 sourceHash) external;

    /// @notice Latest annotation. Revision 0 denotes the original declaration, without verification.
    function beneficiaryReview(uint256 retirementId) external view returns (BeneficiaryReview memory);

    function retirementCount() external view returns (uint256);

    function retiredAmount(uint256 vintageId) external view returns (uint256);
}

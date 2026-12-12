// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IRetirementRegistry
/// @notice Burns vintage tokens and records the retirement. Certificates are generated off-chain from events.
///         Only VERIFIED vintages can be retired (enforced by VintageToken).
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

    error NotVintageToken(address token);
    error ZeroAmount();
    error EmptyBeneficiary();
    error EmptyHash();
    error MissingRole(uint256 tokenId, bytes32 role);
    error RetirementNotFound(uint256 retirementId);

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

    function retirementCount() external view returns (uint256);

    function retiredAmount(uint256 vintageId) external view returns (uint256);
}

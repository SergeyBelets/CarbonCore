// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IIssuanceManager
/// @notice Issuance of vintage tokens, shortfall settlement, VVB reversal and buffer release.
///         Reversal waterfall: locked buffers of the territory (the affected vintage first), then the
///         current owner's unlocked tokens of the territory, then the owner's tokens in OTC escrow.
interface IIssuanceManager {
    error NotProponent(uint256 territoryId, address caller);
    error MissingRole(uint256 tokenId, bytes32 role);
    error NotIssuable(uint256 vintageId);
    error NotTerritoryVvb(uint256 territoryId, address caller);
    error NoVvbAssigned(uint256 territoryId);
    error VvbNotAccredited(uint256 vvbTokenId, uint256 standardId);
    error NotShortfall(uint256 vintageId);
    error NotIssued(uint256 vintageId);
    error ValidityNotEnded(uint256 vintageId, uint64 validUntil);
    error NotVerified(uint256 vintageId);
    error ZeroTonnes();
    error EmptyHash();
    error NothingIssued(uint256 territoryId);

    event VintageIssued(
        uint256 indexed vintageId,
        uint256 indexed territoryId,
        address indexed token,
        address holder,
        uint256 netAmount,
        uint256 bufferAmount
    );
    /// @dev vintageId is 0 for a VVB reversal of the whole territory.
    event Reversal(
        uint256 indexed territoryId,
        uint256 indexed vintageId,
        uint256 amount,
        uint256 bufferBurned,
        uint256 ownerBurned,
        uint256 escrowBurned,
        uint256 unrecovered,
        bytes32 reasonHash
    );
    event BufferReleased(uint256 indexed vintageId, address indexed holder, uint256 amount);

    /// @notice Proponent: issues an AUTHORIZED (no Article 6) or ART6_ATTESTED vintage.
    function issue(uint256 vintageId) external returns (address token);

    /// @notice Anyone: reverses the shortfall of a SHORTFALL vintage and marks it settled (-> VERIFIED).
    function settleShortfall(uint256 vintageId) external;

    /// @notice Territory VVB: reverses `tonnes` across the territory's issued vintages.
    function reverse(uint256 territoryId, uint256 tonnes, bytes32 reasonHash) external;

    /// @notice Anyone: releases the locked buffer of a VERIFIED vintage once the validity term under
    ///         which it was issued has ended.
    function releaseBuffer(uint256 vintageId) external;

    function tokenOf(uint256 vintageId) external view returns (address);

    function vintageOfToken(address token) external view returns (uint256);

    function issuedVintagesOf(uint256 territoryId) external view returns (uint256[] memory);

    function validUntilAtIssue(uint256 vintageId) external view returns (uint64);

    function tokenImplementation() external view returns (address);
}

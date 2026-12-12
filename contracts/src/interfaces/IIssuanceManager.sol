// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IIssuanceManager
/// @notice Issuance, reversal and buffer release.
interface IIssuanceManager {
    event VintageIssued(
        uint256 indexed vintageId, uint256 indexed territoryId, address token, uint256 netAmount, uint256 bufferAmount
    );
    event Reversal(
        uint256 indexed territoryId,
        uint256 tonnes,
        uint256 bufferBurned,
        uint256 ownerTokensBurned,
        uint256 escrowBurned,
        bytes32 reasonHash
    );
    event BufferReleased(uint256 indexed vintageId, address indexed holder, uint256 amount);

    /// @notice Proponent: issues an AUTHORIZED / ART6_ATTESTED vintage.
    function issue(uint256 vintageId) external returns (address token);

    /// @notice VVB: burns buffer first, then unsold owner tokens including OTC escrow.
    function reverse(uint256 territoryId, uint256 vintageId, uint256 tonnes, bytes32 reasonHash) external;

    /// @notice Anyone: releases the locked buffer once the territory is EXPIRED.
    function releaseBuffer(uint256 vintageId) external;

    function tokenOf(uint256 vintageId) external view returns (address);
}

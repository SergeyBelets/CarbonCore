// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

/// @title IParticipantNFT
/// @notice Transferable ERC-721 participant identity. No PII: only a KYC hash and a profile URI.
///         An address may hold any number of profiles; every action is performed on behalf
///         of a selected tokenId and contracts check ownerOf(tokenId).
interface IParticipantNFT is IERC721 {
    error EmptyProfileUri();

    event ProfileCreated(uint256 indexed tokenId, address indexed owner, bytes32 kycHash, string profileUri);
    event ProfileUpdated(uint256 indexed tokenId, bytes32 kycHash, string profileUri);

    function createProfile(bytes32 kycHash, string calldata profileUri) external returns (uint256 tokenId);

    function updateProfile(uint256 tokenId, bytes32 kycHash, string calldata profileUri) external;

    function ownershipVersion(uint256 tokenId) external view returns (uint256);

    function kycHash(uint256 tokenId) external view returns (bytes32);

    function profileUri(uint256 tokenId) external view returns (string memory);
}

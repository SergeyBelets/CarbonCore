// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Context} from "@openzeppelin/contracts/utils/Context.sol";
import {ERC2771Context} from "@openzeppelin/contracts/metatx/ERC2771Context.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IParticipantNFT} from "../interfaces/IParticipantNFT.sol";

/// @title ParticipantNFT
/// @notice Transferable ERC-721 participant identity (not soulbound). Rights recorded against a
///         tokenId (roles, accreditations, territories) move with the token. No PII on-chain:
///         only a KYC hash and a profile URI. Any address may hold any number of profiles.
contract ParticipantNFT is IParticipantNFT, ERC721, ModuleBase {
    struct Profile {
        bytes32 kycHash;
        string profileUri;
    }

    /// @custom:storage-location erc7201:carboncore.storage.ParticipantNFT
    struct ParticipantNFTStorage {
        uint256 lastTokenId;
        mapping(uint256 tokenId => Profile) profiles;
        mapping(uint256 tokenId => uint256) ownershipVersions;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.ParticipantNFT")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x181ceb5342e93ff1c62905c256a27b9051a560aee83e271fb39f262f26ab3d00;

    constructor(IAddressBook addressBook_, address trustedForwarder, string memory name_, string memory symbol_)
        ERC721(name_, symbol_)
        ModuleBase(addressBook_, trustedForwarder)
    {}

    /// @inheritdoc IParticipantNFT
    function createProfile(bytes32 kycHash_, string calldata profileUri_) external whenOpen returns (uint256 tokenId) {
        if (bytes(profileUri_).length == 0) revert EmptyProfileUri();
        ParticipantNFTStorage storage $ = _storage();
        tokenId = ++$.lastTokenId;
        $.profiles[tokenId] = Profile(kycHash_, profileUri_);
        address owner = _msgSender();
        _safeMint(owner, tokenId);
        emit ProfileCreated(tokenId, owner, kycHash_, profileUri_);
    }

    /// @inheritdoc IParticipantNFT
    function updateProfile(uint256 tokenId, bytes32 kycHash_, string calldata profileUri_) external whenOpen {
        _requireTokenOwner(tokenId);
        _consumeOperation(tokenId);
        if (bytes(profileUri_).length == 0) revert EmptyProfileUri();
        _storage().profiles[tokenId] = Profile(kycHash_, profileUri_);
        emit ProfileUpdated(tokenId, kycHash_, profileUri_);
    }

    /// @inheritdoc IParticipantNFT
    function kycHash(uint256 tokenId) external view returns (bytes32) {
        _requireOwned(tokenId);
        return _storage().profiles[tokenId].kycHash;
    }

    /// @inheritdoc IParticipantNFT
    function profileUri(uint256 tokenId) external view returns (string memory) {
        _requireOwned(tokenId);
        return _storage().profiles[tokenId].profileUri;
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        return _storage().profiles[tokenId].profileUri;
    }

    function totalProfiles() external view returns (uint256) {
        return _storage().lastTokenId;
    }

    function ownershipVersion(uint256 tokenId) external view returns (uint256) {
        _requireOwned(tokenId);
        return _storage().ownershipVersions[tokenId];
    }

    function _update(address to, uint256 tokenId, address auth) internal override whenOpen returns (address from) {
        from = super._update(to, tokenId, auth);
        if (from != to) ++_storage().ownershipVersions[tokenId];
    }

    function _participantNft() internal view override returns (IParticipantNFT) {
        return IParticipantNFT(address(this));
    }

    function _msgSender() internal view override(Context, ERC2771Context) returns (address) {
        return ERC2771Context._msgSender();
    }

    function _msgData() internal view override(Context, ERC2771Context) returns (bytes calldata) {
        return ERC2771Context._msgData();
    }

    function _contextSuffixLength() internal view override(Context, ERC2771Context) returns (uint256) {
        return ERC2771Context._contextSuffixLength();
    }

    function _storage() private pure returns (ParticipantNFTStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

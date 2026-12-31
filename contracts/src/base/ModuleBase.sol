// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ERC2771Context} from "@openzeppelin/contracts/metatx/ERC2771Context.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IParticipantNFT} from "../interfaces/IParticipantNFT.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";

/// @title ModuleBase
/// @notice Shared access helpers: Admin from AddressBook, participant NFT ownership, module calls.
abstract contract ModuleBase is ERC2771Context {
    error NotAdmin(address caller);
    error NotTokenOwner(uint256 tokenId, address caller);
    error UnauthorizedModule(address caller);

    IAddressBook public immutable addressBook;

    error ReleasePaused();

    modifier whenOpen() {
        if (!addressBook.writesOpen()) revert ReleasePaused();
        _;
    }

    function _consumeOperation(uint256 profile) internal {
        addressBook.consumeOperation(_msgSender(), profile, _msgData());
    }

    constructor(IAddressBook addressBook_, address trustedForwarder) ERC2771Context(trustedForwarder) {
        addressBook = addressBook_;
    }

    modifier onlyAdmin() {
        _requireAdmin();
        _;
    }

    function _requireAdmin() internal view {
        address caller = _msgSender();
        if (caller != addressBook.admin()) revert NotAdmin(caller);
    }

    function _requireTokenOwner(uint256 tokenId) internal view {
        address caller = _msgSender();
        if (_participantNft().ownerOf(tokenId) != caller) revert NotTokenOwner(tokenId, caller);
    }

    function _requireModule(bytes32 key) internal view {
        if (msg.sender != addressBook.getModule(key)) revert UnauthorizedModule(msg.sender);
    }

    function _requireActive(bytes32 key) internal view {
        if (address(this) != addressBook.getModule(key)) revert UnauthorizedModule(address(this));
    }

    function _module(bytes32 key) internal view returns (address) {
        return addressBook.getModule(key);
    }

    function _participantNft() internal view virtual returns (IParticipantNFT) {
        return IParticipantNFT(addressBook.getModule(ModuleKeys.PARTICIPANT_NFT));
    }
}

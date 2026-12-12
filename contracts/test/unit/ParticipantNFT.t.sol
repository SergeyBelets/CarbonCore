// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {IParticipantNFT} from "../../src/interfaces/IParticipantNFT.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";

contract ParticipantNFTTest is TerritoryRegistryBase {
    function test_createProfile() public {
        uint256 before = nft.totalProfiles();
        vm.expectEmit(address(nft));
        emit IParticipantNFT.ProfileCreated(before + 1, stranger, HASH, "ipfs://p");
        vm.prank(stranger);
        uint256 id = nft.createProfile(HASH, "ipfs://p");
        assertEq(id, before + 1);
        assertEq(nft.ownerOf(id), stranger);
        assertEq(nft.kycHash(id), HASH);
        assertEq(nft.profileUri(id), "ipfs://p");
        assertEq(nft.tokenURI(id), "ipfs://p");
    }

    function test_createProfile_withoutKycHash() public {
        vm.prank(stranger);
        uint256 id = nft.createProfile(bytes32(0), "ipfs://p");
        assertEq(nft.kycHash(id), bytes32(0));
    }

    function test_createProfile_emptyUriReverts() public {
        vm.prank(stranger);
        vm.expectRevert(IParticipantNFT.EmptyProfileUri.selector);
        nft.createProfile(HASH, "");
    }

    function test_manyProfilesPerAddress() public {
        vm.startPrank(stranger);
        uint256 a = nft.createProfile(HASH, "a");
        uint256 b = nft.createProfile(HASH, "b");
        vm.stopPrank();
        assertEq(nft.balanceOf(stranger), 2);
        assertTrue(a != b);
    }

    function test_updateProfile_onlyOwner() public {
        vm.prank(proponent);
        nft.updateProfile(proponentToken, keccak256("k2"), "u2");
        assertEq(nft.kycHash(proponentToken), keccak256("k2"));
        assertEq(nft.profileUri(proponentToken), "u2");

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotTokenOwner.selector, proponentToken, stranger));
        nft.updateProfile(proponentToken, HASH, "x");

        vm.prank(proponent);
        vm.expectRevert(IParticipantNFT.EmptyProfileUri.selector);
        nft.updateProfile(proponentToken, HASH, "");
    }

    function test_transferable_rolesMoveWithToken() public {
        vm.prank(proponent);
        nft.transferFrom(proponent, stranger, proponentToken);
        assertEq(nft.ownerOf(proponentToken), stranger);
        assertTrue(roles.hasRole(proponentToken, keccak256("CarbonCore.Role.PROPONENT")));
        vm.prank(stranger);
        nft.updateProfile(proponentToken, HASH, "new owner");
    }

    function test_views_nonexistentReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        nft.kycHash(999);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        nft.profileUri(999);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        nft.tokenURI(999);
    }
}

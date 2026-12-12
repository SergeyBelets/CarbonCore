// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.33;

// Test-only doubles for modules that are not implemented yet. They exist only under test/
// and are never deployed. Each one exposes just the functions TerritoryRegistry calls.

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

contract TestParticipantNFT is ERC721 {
    uint256 public nextId;

    constructor() ERC721("CarbonCore Participant (test)", "CCP-T") {}

    function mint(address to) external returns (uint256 tokenId) {
        tokenId = ++nextId;
        _mint(to, tokenId);
    }
}

contract TestRoleRegistry {
    mapping(uint256 => mapping(bytes32 => bool)) public hasRole;
    mapping(uint256 => mapping(uint256 => bool)) public isAccreditedVvb;

    function setRole(uint256 tokenId, bytes32 role, bool value) external {
        hasRole[tokenId][role] = value;
    }

    function setAccreditation(uint256 tokenId, uint256 standardId, bool value) external {
        isAccreditedVvb[tokenId][standardId] = value;
    }
}

contract TestReferenceRegistry {
    mapping(uint256 => bool) public isDocumentType;
    uint256[] private _onboarding;

    function setDocumentType(uint256 id, bool value) external {
        isDocumentType[id] = value;
    }

    function setOnboardingDocumentTypes(uint256[] calldata ids) external {
        _onboarding = ids;
    }

    function onboardingDocumentTypes() external view returns (uint256[] memory) {
        return _onboarding;
    }
}

contract TestStandardsRegistry {
    mapping(uint256 => bool) public isActiveStandard;
    mapping(uint256 => mapping(uint256 => bool)) public isActiveMethodology;
    mapping(uint256 => uint256[]) private _required;

    function setStandard(uint256 id, bool active, uint256[] calldata required) external {
        isActiveStandard[id] = active;
        _required[id] = required;
    }

    function setMethodology(uint256 standardId, uint256 methodologyId, bool active) external {
        isActiveMethodology[standardId][methodologyId] = active;
    }

    function requiredDocumentTypes(uint256 id) external view returns (uint256[] memory) {
        return _required[id];
    }
}

/// @dev Stands in for InvoiceManager: records cancellations and forwards hooks to the registry.
contract TestInvoiceManager {
    uint256 public cancelCount;
    uint256 public lastCancelledTerritory;

    function cancelOnboardingInvoice(uint256 territoryId) external {
        ++cancelCount;
        lastCancelledTerritory = territoryId;
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../../script/Deploy.s.sol";
import {DeployIssuanceModules} from "../../script/DeployIssuanceModules.s.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {AddressBook} from "../../src/upgrade/AddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {ParticipantNFT} from "../../src/access/ParticipantNFT.sol";
import {ReferenceRegistry} from "../../src/registry/ReferenceRegistry.sol";
import {IssuanceManager} from "../../src/issuance/IssuanceManager.sol";
import {ERC2771Context} from "@openzeppelin/contracts/metatx/ERC2771Context.sol";
import {IERC721Metadata} from "@openzeppelin/contracts/token/ERC721/extensions/IERC721Metadata.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @notice Runs the production deploy routine and checks wiring, forwarder trust and the Admin hand-over.
contract DeployTest is Test {
    Deploy internal script;
    Deploy.Params internal p;
    address internal safe = makeAddr("adminSafe");

    function setUp() public {
        script = new Deploy();
        p = Deploy.Params({
            localFixture: true,
            adminSafe: safe,
            forwarderName: "CarbonCoreForwarder",
            participantNftName: "CarbonCore Participant",
            participantNftSymbol: "CCP",
            tokenNamePrefix: "CarbonCore",
            tokenSymbolPrefix: "CCT"
        });
    }

    function _deploy() internal returns (Deploy.Deployment memory d) {
        d = script.deploy(p, address(script));
    }

    function test_registersEveryModule() public {
        Deploy.Deployment memory d = _deploy();
        AddressBook book = AddressBook(d.addressBook);
        assertEq(book.getModule(ModuleKeys.PARTICIPANT_NFT), d.participantNft);
        assertEq(book.getModule(ModuleKeys.ROLE_REGISTRY), d.roleRegistry);
        assertEq(book.getModule(ModuleKeys.REFERENCE_REGISTRY), d.referenceRegistry);
        assertEq(book.getModule(ModuleKeys.STANDARDS_REGISTRY), d.standardsRegistry);
        assertEq(book.getModule(ModuleKeys.TERRITORY_REGISTRY), d.territoryRegistry);
        assertEq(book.getModule(ModuleKeys.VINTAGE_REGISTRY), d.vintageRegistry);
        assertEq(book.getModule(ModuleKeys.INVOICE_MANAGER), d.invoiceManager);
        assertEq(book.getModule(ModuleKeys.ISSUANCE_MANAGER), d.issuanceManager);
        assertEq(book.getModule(ModuleKeys.RETIREMENT_REGISTRY), d.retirementRegistry);
        assertEq(book.getModule(ModuleKeys.OTC_MARKET), d.otcMarket);
        assertEq(book.getModule(ModuleKeys.SPONSORSHIP_POLICY), d.sponsorshipPolicy);
    }

    function test_everyModuleTrustsTheForwarderAndBook() public {
        Deploy.Deployment memory d = _deploy();
        address[12] memory modules = [
            d.participantNft,
            d.roleRegistry,
            d.referenceRegistry,
            d.standardsRegistry,
            d.territoryRegistry,
            d.vintageRegistry,
            d.invoiceManager,
            d.vintageTokenImplementation,
            d.issuanceManager,
            d.retirementRegistry,
            d.otcMarket,
            d.sponsorshipPolicy
        ];
        for (uint256 i; i < 12; ++i) {
            assertEq(ERC2771Context(modules[i]).trustedForwarder(), d.forwarder, "forwarder");
            if (modules[i] != d.territoryRegistry) {
                assertEq(address(ModuleBase(modules[i]).addressBook()), d.addressBook, "book");
            }
        }
        assertEq(IssuanceManager(d.issuanceManager).tokenImplementation(), d.vintageTokenImplementation);
        assertEq(IERC721Metadata(d.participantNft).name(), p.participantNftName);
        assertEq(IERC721Metadata(d.participantNft).symbol(), p.participantNftSymbol);
    }

    function test_adminIsSafeOnlyAfterAccept() public {
        Deploy.Deployment memory d = _deploy();
        AddressBook book = AddressBook(d.addressBook);
        assertEq(book.pendingOwner(), safe);
        assertEq(book.admin(), address(script), "deployer stays admin until the Safe accepts");

        vm.prank(safe);
        book.acceptOwnership();
        assertEq(book.admin(), safe);

        // The former deployer has no Admin rights anymore.
        vm.prank(address(script));
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, address(script)));
        ReferenceRegistry(d.referenceRegistry).setTreasury(address(1));

        vm.prank(address(script));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(script)));
        book.setModule(ModuleKeys.OTC_MARKET, address(1));

        vm.prank(safe);
        ReferenceRegistry(d.referenceRegistry).setTreasury(address(1));
        assertEq(ReferenceRegistry(d.referenceRegistry).treasury(), address(1));
    }

    function test_deployerAsAdminOwnsImmediately() public {
        p.adminSafe = address(script);
        Deploy.Deployment memory d = _deploy();
        AddressBook book = AddressBook(d.addressBook);
        assertEq(book.admin(), address(script));
        assertEq(book.pendingOwner(), address(0), "no hand-over pending");
        vm.prank(address(script));
        ReferenceRegistry(d.referenceRegistry).setTreasury(address(1));
        assertEq(ReferenceRegistry(d.referenceRegistry).treasury(), address(1));
    }

    function test_readParamsRevertsWhenVariableMissing() public {
        vm.expectRevert();
        script.readParams();
    }

    function test_participantNftWorksAfterDeploy() public {
        Deploy.Deployment memory d = _deploy();
        address user = makeAddr("user");
        vm.prank(user);
        uint256 id = ParticipantNFT(d.participantNft).createProfile(keccak256("kyc"), "uri");
        assertEq(ParticipantNFT(d.participantNft).ownerOf(id), user);
    }

    function test_replaceIssuanceModules() public {
        DeployIssuanceModules replacer = new DeployIssuanceModules();
        p.adminSafe = address(script);
        Deploy.Deployment memory d = _deploy();
        AddressBook book = AddressBook(d.addressBook);

        vm.expectRevert(
            abi.encodeWithSelector(DeployIssuanceModules.NotAdmin.selector, address(replacer), address(script))
        );
        replacer.replace(book, d.forwarder, address(replacer), p.tokenNamePrefix, p.tokenSymbolPrefix);

        vm.prank(address(script));
        book.transferOwnership(address(replacer));
        vm.prank(address(replacer));
        book.acceptOwnership();

        vm.mockCall(d.vintageRegistry, abi.encodeCall(IVintageRegistry.vintageCount, ()), abi.encode(1));
        vm.expectRevert(abi.encodeWithSelector(DeployIssuanceModules.VintagesExist.selector, 1));
        replacer.replace(book, d.forwarder, address(replacer), p.tokenNamePrefix, p.tokenSymbolPrefix);
        vm.clearMockedCalls();

        (address registry, address manager) =
            replacer.replace(book, d.forwarder, address(replacer), p.tokenNamePrefix, p.tokenSymbolPrefix);
        assertTrue(registry != d.vintageRegistry);
        assertEq(book.getModule(ModuleKeys.VINTAGE_REGISTRY), registry);
        assertEq(address(ModuleBase(registry).addressBook()), d.addressBook);
        assertEq(ERC2771Context(registry).trustedForwarder(), d.forwarder);
        assertTrue(manager != d.issuanceManager);
        assertEq(book.getModule(ModuleKeys.ISSUANCE_MANAGER), manager);
        assertEq(address(ModuleBase(manager).addressBook()), d.addressBook);
        assertEq(ERC2771Context(manager).trustedForwarder(), d.forwarder);
        assertEq(IssuanceManager(manager).tokenImplementation(), d.vintageTokenImplementation);
    }
}

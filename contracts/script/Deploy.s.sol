// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Script} from "forge-std/Script.sol";
import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";
import {AddressBook} from "../src/upgrade/AddressBook.sol";
import {IAddressBook} from "../src/interfaces/IAddressBook.sol";
import {ModuleKeys} from "../src/libraries/ModuleKeys.sol";
import {ParticipantNFT} from "../src/access/ParticipantNFT.sol";
import {RoleRegistry} from "../src/access/RoleRegistry.sol";
import {ReferenceRegistry} from "../src/registry/ReferenceRegistry.sol";
import {ReferenceStore} from "../src/registry/ReferenceStore.sol";
import {StandardsRegistry} from "../src/registry/StandardsRegistry.sol";
import {TerritoryRegistry} from "../src/registry/TerritoryRegistry.sol";
import {VintageRegistry} from "../src/registry/VintageRegistry.sol";
import {InvoiceManager} from "../src/billing/InvoiceManager.sol";
import {VintageToken} from "../src/issuance/VintageToken.sol";
import {IssuanceManager} from "../src/issuance/IssuanceManager.sol";
import {RetirementRegistry} from "../src/retirement/RetirementRegistry.sol";
import {OTCMarket} from "../src/market/OTCMarket.sol";
import {SponsorshipPolicy} from "../src/metatx/SponsorshipPolicy.sol";

/// @title Deploy
/// @notice Deploys the forwarder, the AddressBook and every module, registers the modules and
///         hands the AddressBook over to the Admin wallet (two-step: the Admin must call acceptOwnership).
///         When the deployer is the Admin itself, it stays the owner and no hand-over is needed.
/// @dev    Parameters come only from environment variables set by `deploy.mjs` from config/config.js.
///         Missing variables revert (no defaults). Reference data (treasury, stablecoins, lead time,
///         sponsorship rules, relayers) is configured afterwards by the Admin Safe.
contract Deploy is Script {
    struct Params {
        bool localFixture;
        address adminSafe;
        string forwarderName;
        string participantNftName;
        string participantNftSymbol;
        string tokenNamePrefix;
        string tokenSymbolPrefix;
    }

    struct Deployment {
        address forwarder;
        address addressBook;
        address participantNft;
        address roleRegistry;
        address referenceRegistry;
        address standardsRegistry;
        address territoryRegistry;
        address vintageRegistry;
        address invoiceManager;
        address vintageTokenImplementation;
        address issuanceManager;
        address retirementRegistry;
        address otcMarket;
        address sponsorshipPolicy;
    }

    function run() external {
        Params memory p = readParams();
        vm.startBroadcast();
        (, address deployer,) = vm.readCallers();
        Deployment memory d = deploy(p, deployer);
        vm.stopBroadcast();
        _write(d, deployer, vm.envString("CARBONCORE_DEPLOYMENT_OUT"));
    }

    function readParams() public view returns (Params memory p) {
        p.localFixture = vm.envOr("CARBONCORE_LOCAL_FIXTURE", false);
        p.adminSafe = vm.envAddress("CARBONCORE_ADMIN_SAFE");
        p.forwarderName = vm.envString("CARBONCORE_FORWARDER_NAME");
        p.participantNftName = vm.envString("CARBONCORE_PARTICIPANT_NFT_NAME");
        p.participantNftSymbol = vm.envString("CARBONCORE_PARTICIPANT_NFT_SYMBOL");
        p.tokenNamePrefix = vm.envString("CARBONCORE_TOKEN_NAME_PREFIX");
        p.tokenSymbolPrefix = vm.envString("CARBONCORE_TOKEN_SYMBOL_PREFIX");
    }

    /// @param deployer temporary AddressBook owner while modules are registered.
    function deploy(Params memory p, address deployer) public returns (Deployment memory d) {
        ERC2771Forwarder forwarder = new ERC2771Forwarder(p.forwarderName);
        AddressBook book = new AddressBook(deployer, p.localFixture);
        IAddressBook b = IAddressBook(address(book));
        address f = address(forwarder);

        d.forwarder = f;
        d.addressBook = address(book);
        d.participantNft = address(new ParticipantNFT(b, f, p.participantNftName, p.participantNftSymbol));
        d.roleRegistry = address(new RoleRegistry(b, f));
        d.referenceRegistry = address(new ReferenceRegistry(b, f, ReferenceStore(address(0))));
        d.standardsRegistry = address(new StandardsRegistry(b, f));
        d.territoryRegistry = address(new TerritoryRegistry(b, f));
        d.vintageRegistry = address(new VintageRegistry(b, f));
        d.invoiceManager = address(new InvoiceManager(b, f));
        d.vintageTokenImplementation = address(new VintageToken(b, f));
        d.issuanceManager =
            address(new IssuanceManager(b, f, d.vintageTokenImplementation, p.tokenNamePrefix, p.tokenSymbolPrefix));
        d.retirementRegistry = address(new RetirementRegistry(b, f));
        d.otcMarket = address(new OTCMarket(b, f));
        d.sponsorshipPolicy = address(new SponsorshipPolicy(b, f));

        book.setModule(ModuleKeys.PARTICIPANT_NFT, d.participantNft);
        book.setModule(ModuleKeys.ROLE_REGISTRY, d.roleRegistry);
        book.setModule(ModuleKeys.REFERENCE_REGISTRY, d.referenceRegistry);
        book.setModule(ModuleKeys.STANDARDS_REGISTRY, d.standardsRegistry);
        book.setModule(ModuleKeys.TERRITORY_REGISTRY, d.territoryRegistry);
        book.setModule(ModuleKeys.VINTAGE_REGISTRY, d.vintageRegistry);
        book.setModule(ModuleKeys.INVOICE_MANAGER, d.invoiceManager);
        book.setModule(ModuleKeys.ISSUANCE_MANAGER, d.issuanceManager);
        book.setModule(ModuleKeys.RETIREMENT_REGISTRY, d.retirementRegistry);
        book.setModule(ModuleKeys.OTC_MARKET, d.otcMarket);
        book.setModule(ModuleKeys.SPONSORSHIP_POLICY, d.sponsorshipPolicy);

        if (p.adminSafe != deployer) book.transferOwnership(p.adminSafe);
    }

    function _write(Deployment memory d, address deployer, string memory path) private {
        string memory k = "deployment";
        vm.serializeAddress(k, "deployer", deployer);
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeUint(k, "startBlock", block.number);
        vm.serializeAddress(k, "forwarder", d.forwarder);
        vm.serializeAddress(k, "addressBook", d.addressBook);
        vm.serializeAddress(k, "participantNft", d.participantNft);
        vm.serializeAddress(k, "roleRegistry", d.roleRegistry);
        vm.serializeAddress(k, "referenceRegistry", d.referenceRegistry);
        vm.serializeAddress(k, "standardsRegistry", d.standardsRegistry);
        vm.serializeAddress(k, "territoryRegistry", d.territoryRegistry);
        vm.serializeAddress(k, "vintageRegistry", d.vintageRegistry);
        vm.serializeAddress(k, "invoiceManager", d.invoiceManager);
        vm.serializeAddress(k, "vintageTokenImplementation", d.vintageTokenImplementation);
        vm.serializeAddress(k, "issuanceManager", d.issuanceManager);
        vm.serializeAddress(k, "retirementRegistry", d.retirementRegistry);
        vm.serializeAddress(k, "otcMarket", d.otcMarket);
        string memory json = vm.serializeAddress(k, "sponsorshipPolicy", d.sponsorshipPolicy);
        vm.writeJson(json, path);
    }
}

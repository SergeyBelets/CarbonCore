// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.33;

import {Test} from "forge-std/Test.sol";
import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";
import {AddressBook} from "../../src/upgrade/AddressBook.sol";
import {TerritoryRegistry} from "../../src/registry/TerritoryRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";
import {Roles} from "../../src/libraries/Roles.sol";
import {
    TestParticipantNFT,
    TestRoleRegistry,
    TestReferenceRegistry,
    TestStandardsRegistry,
    TestInvoiceManager
} from "./TestDoubles.sol";

abstract contract TerritoryRegistryBase is Test {
    // Test-data identifiers (test fixtures, not production configuration).
    uint256 internal constant DOC_GEOMETRY = 1;
    uint256 internal constant DOC_TITLE = 2;
    uint256 internal constant DOC_PDD_S1 = 10;
    uint256 internal constant DOC_PDD_S2 = 20;
    uint256 internal constant DOC_UNKNOWN = 999;
    uint256 internal constant STANDARD_1 = 1;
    uint256 internal constant STANDARD_2 = 2;
    uint256 internal constant STANDARD_INACTIVE = 3;
    uint256 internal constant METHOD_S1 = 100;
    uint256 internal constant METHOD_S2 = 200;
    uint64 internal constant VALIDITY = 365 days;

    bytes32 internal constant GEOMETRY = keccak256("geometry");
    bytes32 internal constant HASH = keccak256("hash");
    string internal constant URI = "https://documents.example/doc";

    address internal admin = makeAddr("admin");
    address internal proponent;
    uint256 internal proponentPk;
    address internal vvb = makeAddr("vvb");
    address internal vvb2 = makeAddr("vvb2");
    address internal vvbS2 = makeAddr("vvbS2");
    address internal stranger = makeAddr("stranger");
    address internal issuanceManager = makeAddr("issuanceManager");
    address internal relayer = makeAddr("relayer");

    AddressBook internal book;
    TerritoryRegistry internal registry;
    ERC2771Forwarder internal forwarder;
    TestParticipantNFT internal nft;
    TestRoleRegistry internal roles;
    TestReferenceRegistry internal refs;
    TestStandardsRegistry internal standards;
    TestInvoiceManager internal invoices;

    uint256 internal proponentToken;
    uint256 internal vvbToken;
    uint256 internal vvb2Token;
    uint256 internal vvbS2Token;

    function setUp() public virtual {
        (proponent, proponentPk) = makeAddrAndKey("proponent");
        book = new AddressBook(admin);
        forwarder = new ERC2771Forwarder("CarbonCoreForwarder");
        registry = new TerritoryRegistry(IAddressBook(address(book)), address(forwarder));
        nft = new TestParticipantNFT();
        roles = new TestRoleRegistry();
        refs = new TestReferenceRegistry();
        standards = new TestStandardsRegistry();
        invoices = new TestInvoiceManager();

        vm.startPrank(admin);
        book.setModule(ModuleKeys.PARTICIPANT_NFT, address(nft));
        book.setModule(ModuleKeys.ROLE_REGISTRY, address(roles));
        book.setModule(ModuleKeys.REFERENCE_REGISTRY, address(refs));
        book.setModule(ModuleKeys.STANDARDS_REGISTRY, address(standards));
        book.setModule(ModuleKeys.INVOICE_MANAGER, address(invoices));
        book.setModule(ModuleKeys.ISSUANCE_MANAGER, issuanceManager);
        vm.stopPrank();

        proponentToken = nft.mint(proponent);
        vvbToken = nft.mint(vvb);
        vvb2Token = nft.mint(vvb2);
        vvbS2Token = nft.mint(vvbS2);
        roles.setRole(proponentToken, Roles.PROPONENT, true);
        roles.setAccreditation(vvbToken, STANDARD_1, true);
        roles.setAccreditation(vvb2Token, STANDARD_1, true);
        roles.setAccreditation(vvbS2Token, STANDARD_2, true);

        refs.setDocumentType(DOC_GEOMETRY, true);
        refs.setDocumentType(DOC_TITLE, true);
        refs.setDocumentType(DOC_PDD_S1, true);
        refs.setDocumentType(DOC_PDD_S2, true);
        uint256[] memory onboarding = new uint256[](2);
        onboarding[0] = DOC_GEOMETRY;
        onboarding[1] = DOC_TITLE;
        refs.setOnboardingDocumentTypes(onboarding);

        uint256[] memory s1 = new uint256[](1);
        s1[0] = DOC_PDD_S1;
        uint256[] memory s2 = new uint256[](1);
        s2[0] = DOC_PDD_S2;
        standards.setStandard(STANDARD_1, true, s1);
        standards.setStandard(STANDARD_2, true, s2);
        standards.setStandard(STANDARD_INACTIVE, false, s1);
        standards.setMethodology(STANDARD_1, METHOD_S1, true);
        standards.setMethodology(STANDARD_2, METHOD_S2, true);
    }

    // ------------------------------------------------------------------
    // Drivers: bring a fresh territory to a given status via legal transitions.
    // ------------------------------------------------------------------

    function _create() internal returns (uint256 id) {
        vm.prank(proponent);
        id = registry.createTerritory(proponentToken, GEOMETRY);
    }

    function _addDoc(uint256 id, uint256 docType) internal {
        vm.prank(proponent);
        registry.addDocument(id, docType, HASH, URI);
    }

    function _toSubmitted() internal returns (uint256 id) {
        id = _create();
        _addDoc(id, DOC_GEOMETRY);
        _addDoc(id, DOC_TITLE);
        vm.prank(proponent);
        registry.submit(id);
    }

    function _toInvoiced() internal returns (uint256 id) {
        id = _toSubmitted();
        vm.prank(address(invoices));
        registry.onOnboardingInvoiceIssued(id);
    }

    function _toPaid() internal returns (uint256 id) {
        id = _toInvoiced();
        vm.prank(address(invoices));
        registry.onOnboardingPaymentClaimed(id);
    }

    function _toOnboarded() internal returns (uint256 id) {
        id = _toPaid();
        vm.prank(address(invoices));
        registry.onOnboardingConfirmed(id);
        _addDoc(id, DOC_PDD_S1);
    }

    function _toVvbRequested() internal returns (uint256 id) {
        id = _toOnboarded();
        vm.prank(proponent);
        registry.requestValidation(id, vvbToken, STANDARD_1);
    }

    function _toUnderValidation() internal returns (uint256 id) {
        id = _toVvbRequested();
        vm.prank(vvb);
        registry.acceptValidation(id);
    }

    function _toRevision() internal returns (uint256 id) {
        id = _toUnderValidation();
        vm.prank(vvb);
        registry.requestRevision(id, HASH);
    }

    function _toRejected() internal returns (uint256 id) {
        id = _toUnderValidation();
        vm.prank(vvb);
        registry.reject(id, HASH);
    }

    function _toValidated() internal returns (uint256 id) {
        id = _toUnderValidation();
        vm.prank(vvb);
        registry.validate(
            id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, uint64(block.timestamp) + VALIDITY, true, HASH
        );
    }

    function _toExpired() internal returns (uint256 id) {
        id = _toValidated();
        vm.warp(registry.getTerritory(id).validUntil + 1);
    }

    function _driveTo(ITerritoryRegistry.TerritoryStatus s) internal returns (uint256) {
        if (s == ITerritoryRegistry.TerritoryStatus.DRAFT) return _create();
        if (s == ITerritoryRegistry.TerritoryStatus.SUBMITTED) return _toSubmitted();
        if (s == ITerritoryRegistry.TerritoryStatus.INVOICED) return _toInvoiced();
        if (s == ITerritoryRegistry.TerritoryStatus.PAID) return _toPaid();
        if (s == ITerritoryRegistry.TerritoryStatus.ONBOARDED) return _toOnboarded();
        if (s == ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED) return _toVvbRequested();
        if (s == ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION) return _toUnderValidation();
        if (s == ITerritoryRegistry.TerritoryStatus.REVISION) return _toRevision();
        if (s == ITerritoryRegistry.TerritoryStatus.REJECTED) return _toRejected();
        if (s == ITerritoryRegistry.TerritoryStatus.VALIDATED) return _toValidated();
        if (s == ITerritoryRegistry.TerritoryStatus.EXPIRED) return _toExpired();
        revert("unsupported status");
    }

    function _status(uint256 id) internal view returns (ITerritoryRegistry.TerritoryStatus) {
        return registry.statusOf(id);
    }
}

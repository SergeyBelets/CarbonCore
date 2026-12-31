// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Test} from "forge-std/Test.sol";
import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";
import {AddressBook} from "../../src/upgrade/AddressBook.sol";
import {TerritoryRegistry} from "../../src/registry/TerritoryRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";
import {Roles} from "../../src/libraries/Roles.sol";
import {ParticipantNFT} from "../../src/access/ParticipantNFT.sol";
import {RoleRegistry} from "../../src/access/RoleRegistry.sol";
import {ReferenceRegistry} from "../../src/registry/ReferenceRegistry.sol";
import {ReferenceStore} from "../../src/registry/ReferenceStore.sol";
import {StandardsRegistry} from "../../src/registry/StandardsRegistry.sol";
import {InvoiceManager} from "../../src/billing/InvoiceManager.sol";
import {TestStablecoin} from "./TestStablecoin.sol";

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
    ParticipantNFT internal nft;
    RoleRegistry internal roles;
    ReferenceRegistry internal refs;
    StandardsRegistry internal standards;
    InvoiceManager internal invoices;
    TestStablecoin internal usd;
    address internal treasury = makeAddr("treasury");
    uint256 internal constant FEE = 1_000e6;

    uint256 internal proponentToken;
    uint256 internal vvbToken;
    uint256 internal vvb2Token;
    uint256 internal vvbS2Token;

    function _stubIssuance() internal pure virtual returns (bool) {
        return true;
    }

    function setUp() public virtual {
        (proponent, proponentPk) = makeAddrAndKey("proponent");
        book = new AddressBook(admin, true);
        forwarder = new ERC2771Forwarder("CarbonCoreForwarder");
        registry = new TerritoryRegistry(IAddressBook(address(book)), address(forwarder));
        nft = new ParticipantNFT(IAddressBook(address(book)), address(forwarder), "CarbonCore Participant", "CCP");
        roles = new RoleRegistry(IAddressBook(address(book)), address(forwarder));
        refs = new ReferenceRegistry(IAddressBook(address(book)), address(forwarder), ReferenceStore(address(0)));
        standards = new StandardsRegistry(IAddressBook(address(book)), address(forwarder));
        invoices = new InvoiceManager(IAddressBook(address(book)), address(forwarder));
        usd = new TestStablecoin();

        vm.startPrank(admin);
        book.setModule(ModuleKeys.PARTICIPANT_NFT, address(nft));
        book.setModule(ModuleKeys.ROLE_REGISTRY, address(roles));
        book.setModule(ModuleKeys.REFERENCE_REGISTRY, address(refs));
        book.setModule(ModuleKeys.STANDARDS_REGISTRY, address(standards));
        book.setModule(ModuleKeys.TERRITORY_REGISTRY, address(registry));
        book.setModule(ModuleKeys.INVOICE_MANAGER, address(invoices));
        if (_stubIssuance()) book.setModule(ModuleKeys.ISSUANCE_MANAGER, issuanceManager);

        refs.setTreasury(treasury);
        refs.setStablecoin(address(usd), true);
        refs.setDocumentType(DOC_GEOMETRY, true, "Geometry");
        refs.setDocumentType(DOC_TITLE, true, "Title deed");
        refs.setDocumentType(DOC_PDD_S1, true, "PDD S1");
        refs.setDocumentType(DOC_PDD_S2, true, "PDD S2");
        uint256[] memory onboarding = new uint256[](2);
        onboarding[0] = DOC_GEOMETRY;
        onboarding[1] = DOC_TITLE;
        refs.setOnboardingDocumentTypes(onboarding);

        uint256[] memory s1 = new uint256[](1);
        s1[0] = DOC_PDD_S1;
        uint256[] memory s2 = new uint256[](1);
        s2[0] = DOC_PDD_S2;
        standards.setStandard(STANDARD_1, true, "Standard 1", s1);
        standards.setStandard(STANDARD_2, true, "Standard 2", s2);
        standards.setStandard(STANDARD_INACTIVE, false, "Inactive", s1);
        standards.setMethodology(STANDARD_1, METHOD_S1, true, "Method S1");
        standards.setMethodology(STANDARD_2, METHOD_S2, true, "Method S2");
        vm.stopPrank();

        proponentToken = _profile(proponent);
        vvbToken = _profile(vvb);
        vvb2Token = _profile(vvb2);
        vvbS2Token = _profile(vvbS2);
        _grantRole(proponentToken, Roles.PROPONENT);
        _accredit(vvbToken, STANDARD_1);
        _accredit(vvb2Token, STANDARD_1);
        _accredit(vvbS2Token, STANDARD_2);
    }

    // ------------------------------------------------------------------
    // Participants
    // ------------------------------------------------------------------

    function _profile(address who) internal returns (uint256 tokenId) {
        vm.prank(who);
        tokenId = nft.createProfile(keccak256(abi.encode("kyc", who)), "ipfs://profile");
    }

    function _grantRole(uint256 tokenId, bytes32 role) internal {
        vm.prank(nft.ownerOf(tokenId));
        roles.applyForRole(tokenId, role, HASH);
        vm.prank(admin);
        roles.approveRole(tokenId, role);
    }

    function _accredit(uint256 tokenId, uint256 standardId) internal {
        vm.prank(nft.ownerOf(tokenId));
        roles.applyForAccreditation(tokenId, standardId, HASH);
        vm.prank(admin);
        roles.approveAccreditation(tokenId, standardId);
    }

    function _revokeAccreditation(uint256 tokenId, uint256 standardId) internal {
        vm.prank(admin);
        roles.revokeAccreditation(tokenId, standardId, HASH);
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
        vm.prank(admin);
        invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);
    }

    function _toPaid() internal returns (uint256 id) {
        id = _toInvoiced();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.prank(proponent);
        invoices.claimFiatPayment(invoiceId, HASH);
    }

    function _toOnboarded() internal returns (uint256 id) {
        id = _toPaid();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.prank(admin);
        invoices.confirmPayment(invoiceId);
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

    bytes32 internal constant FORWARD_REQUEST_TYPEHASH = keccak256(
        "ForwardRequest(address from,address to,uint256 value,uint256 gas,uint256 nonce,uint48 deadline,bytes data)"
    );

    function _domainSeparator() internal view returns (bytes32) {
        (, string memory name, string memory version, uint256 chainId, address verifyingContract,,) =
            forwarder.eip712Domain();
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes(version)),
                chainId,
                verifyingContract
            )
        );
    }

    function _requestFor(uint256 signerPk, address from, address target, bytes memory data)
        internal
        view
        returns (ERC2771Forwarder.ForwardRequestData memory req)
    {
        bytes32 domainSeparator = _domainSeparator();
        uint48 deadline = uint48(block.timestamp + 1 hours);
        bytes32 structHash = keccak256(
            abi.encode(
                FORWARD_REQUEST_TYPEHASH,
                from,
                target,
                uint256(0),
                uint256(500_000),
                forwarder.nonces(from),
                deadline,
                keccak256(data)
            )
        );
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(signerPk, keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash)));
        req = ERC2771Forwarder.ForwardRequestData({
            from: from,
            to: target,
            value: 0,
            gas: 500_000,
            deadline: deadline,
            data: data,
            signature: abi.encodePacked(r, s, v)
        });
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {IInvoiceManager} from "../../src/interfaces/IInvoiceManager.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {TerritoryRegistry} from "../../src/registry/TerritoryRegistry.sol";
import {AddressBook} from "../../src/upgrade/AddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";
import {Roles} from "../../src/libraries/Roles.sol";

contract TerritoryRegistryTest is TerritoryRegistryBase {
    // ------------------------------------------------------------------
    // Creation and DRAFT
    // ------------------------------------------------------------------

    function test_create_setsDraftAndEmits() public {
        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.TerritoryCreated(1, proponentToken, GEOMETRY);
        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.StatusChanged(
            1, ITerritoryRegistry.TerritoryStatus.NONE, ITerritoryRegistry.TerritoryStatus.DRAFT
        );
        uint256 id = _create();
        assertEq(id, 1);
        assertEq(registry.territoryCount(), 1);
        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertEq(t.proponentTokenId, proponentToken);
        assertEq(t.geometryHash, GEOMETRY);
        assertEq(uint256(t.status), uint256(ITerritoryRegistry.TerritoryStatus.DRAFT));
        assertEq(registry.ownerOfTerritory(id), proponent);
    }

    function test_create_revertsForNonOwner() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotTokenOwner.selector, proponentToken, stranger));
        registry.createTerritory(proponentToken, GEOMETRY);
    }

    function test_create_revertsWithoutProponentRole() public {
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.MissingRole.selector, vvbToken, Roles.PROPONENT));
        registry.createTerritory(vvbToken, GEOMETRY);
    }

    function test_create_revertsForEmptyGeometry() public {
        vm.prank(proponent);
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.createTerritory(proponentToken, bytes32(0));
    }

    function test_create_revertsForNonexistentToken() public {
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 777));
        registry.createTerritory(777, GEOMETRY);
    }

    function test_create_multipleProfilesPerAddress() public {
        uint256 second = _profile(proponent);
        _grantRole(second, Roles.PROPONENT);
        vm.startPrank(proponent);
        uint256 a = registry.createTerritory(proponentToken, GEOMETRY);
        uint256 b = registry.createTerritory(second, GEOMETRY);
        vm.stopPrank();
        assertEq(registry.getTerritory(a).proponentTokenId, proponentToken);
        assertEq(registry.getTerritory(b).proponentTokenId, second);
    }

    function test_updateGeometry() public {
        uint256 id = _create();
        bytes32 g = keccak256("g2");
        vm.prank(proponent);
        registry.updateGeometry(id, g);
        assertEq(registry.getTerritory(id).geometryHash, g);

        vm.prank(proponent);
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.updateGeometry(id, bytes32(0));
    }

    function test_unknownTerritoryReverts() public {
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.TerritoryNotFound.selector, 1));
        registry.statusOf(1);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.TerritoryNotFound.selector, 0));
        registry.getTerritory(0);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.TerritoryNotFound.selector, 5));
        registry.submit(5);
    }

    // ------------------------------------------------------------------
    // Documents
    // ------------------------------------------------------------------

    function test_addDocument_rollsRootAndMarksType() public {
        uint256 id = _create();
        bytes32 expected = keccak256(abi.encode(bytes32(0), DOC_TITLE, HASH, keccak256(bytes(URI))));
        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.DocumentAdded(id, DOC_TITLE, HASH, URI, expected);
        _addDoc(id, DOC_TITLE);
        assertEq(registry.getTerritory(id).documentsRoot, expected);
        assertTrue(registry.hasDocumentType(id, DOC_TITLE));
        assertFalse(registry.hasDocumentType(id, DOC_GEOMETRY));

        bytes32 expected2 = keccak256(abi.encode(expected, DOC_GEOMETRY, HASH, keccak256(bytes(URI))));
        _addDoc(id, DOC_GEOMETRY);
        assertEq(registry.getTerritory(id).documentsRoot, expected2);
    }

    function test_addDocument_reverts() public {
        uint256 id = _create();
        vm.startPrank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.UnknownDocumentType.selector, DOC_UNKNOWN));
        registry.addDocument(id, DOC_UNKNOWN, HASH, URI);
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.addDocument(id, DOC_TITLE, bytes32(0), URI);
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.addDocument(id, DOC_TITLE, HASH, "");
        vm.stopPrank();

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotTokenOwner.selector, proponentToken, stranger));
        registry.addDocument(id, DOC_TITLE, HASH, URI);
    }

    function test_submit_requiresEachOnboardingDocument() public {
        uint256 id = _create();
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.MissingDocumentType.selector, id, DOC_GEOMETRY));
        registry.submit(id);

        _addDoc(id, DOC_GEOMETRY);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.MissingDocumentType.selector, id, DOC_TITLE));
        registry.submit(id);

        _addDoc(id, DOC_TITLE);
        vm.prank(proponent);
        registry.submit(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.SUBMITTED));
    }

    function test_submit_withEmptyOnboardingSet() public {
        vm.prank(admin);
        refs.setOnboardingDocumentTypes(new uint256[](0));
        uint256 id = _create();
        vm.prank(proponent);
        registry.submit(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.SUBMITTED));
    }

    // ------------------------------------------------------------------
    // Onboarding and invoices
    // ------------------------------------------------------------------

    function test_withdraw_fromSubmitted_doesNotTouchInvoices() public {
        uint256 id = _toSubmitted();
        vm.prank(proponent);
        registry.withdrawSubmission(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.DRAFT));
        assertEq(invoices.invoiceCount(), 0);
    }

    function test_withdraw_fromInvoiced_cancelsInvoice() public {
        uint256 id = _toInvoiced();
        vm.prank(proponent);
        registry.withdrawSubmission(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.DRAFT));
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        assertEq(uint256(invoices.getInvoice(invoiceId).status), uint256(IInvoiceManager.InvoiceStatus.CANCELLED));
    }

    function test_withdraw_thenResubmit() public {
        uint256 id = _toInvoiced();
        vm.startPrank(proponent);
        registry.withdrawSubmission(id);
        registry.submit(id);
        vm.stopPrank();
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.SUBMITTED));
    }

    function test_stablecoinPath_invoicedToOnboarded() public {
        uint256 id = _toInvoiced();
        vm.prank(address(invoices));
        registry.onOnboardingConfirmed(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
    }

    function test_fiatPath_rejectedThenConfirmed() public {
        uint256 id = _toPaid();
        vm.startPrank(address(invoices));
        registry.onOnboardingPaymentRejected(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.INVOICED));
        registry.onOnboardingPaymentClaimed(id);
        registry.onOnboardingConfirmed(id);
        vm.stopPrank();
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
    }

    function test_moduleHooks_onlyInvoiceManager() public {
        uint256 id = _toSubmitted();
        address[3] memory callers = [admin, proponent, issuanceManager];
        for (uint256 i; i < callers.length; ++i) {
            vm.startPrank(callers[i]);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.UnauthorizedModule.selector, callers[i]));
            registry.onOnboardingInvoiceIssued(id);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.UnauthorizedModule.selector, callers[i]));
            registry.onOnboardingPaymentClaimed(id);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.UnauthorizedModule.selector, callers[i]));
            registry.onOnboardingConfirmed(id);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.UnauthorizedModule.selector, callers[i]));
            registry.onOnboardingPaymentRejected(id);
            vm.stopPrank();
        }
    }

    function test_recordIssuance_onlyIssuanceManager() public {
        uint256 id = _toValidated();
        vm.prank(address(invoices));
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.UnauthorizedModule.selector, address(invoices)));
        registry.recordIssuance(id);
        vm.prank(issuanceManager);
        registry.recordIssuance(id);
        vm.prank(issuanceManager);
        registry.recordIssuance(id);
        assertEq(registry.getTerritory(id).issuedVintages, 2);
    }

    function test_moduleNotSet_reverts() public {
        AddressBook emptyBook = new AddressBook(admin, true);
        TerritoryRegistry bare = new TerritoryRegistry(IAddressBook(address(emptyBook)), address(forwarder));
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IAddressBook.ModuleNotSet.selector, ModuleKeys.PARTICIPANT_NFT));
        bare.createTerritory(proponentToken, GEOMETRY);
    }

    // ------------------------------------------------------------------
    // Validation request
    // ------------------------------------------------------------------

    function test_requestValidation_checks() public {
        uint256 id = _toOnboarded();
        vm.startPrank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.StandardNotActive.selector, STANDARD_INACTIVE));
        registry.requestValidation(id, vvbToken, STANDARD_INACTIVE);

        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.VvbNotAccredited.selector, vvbToken, STANDARD_2));
        registry.requestValidation(id, vvbToken, STANDARD_2);

        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.MissingDocumentType.selector, id, DOC_PDD_S2));
        registry.requestValidation(id, vvbS2Token, STANDARD_2);

        vm.expectRevert(
            abi.encodeWithSelector(ITerritoryRegistry.VvbNotAccredited.selector, proponentToken, STANDARD_1)
        );
        registry.requestValidation(id, proponentToken, STANDARD_1);
        vm.stopPrank();

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotTokenOwner.selector, proponentToken, stranger));
        registry.requestValidation(id, vvbToken, STANDARD_1);

        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.ValidationRequested(id, vvbToken, STANDARD_1);
        vm.prank(proponent);
        registry.requestValidation(id, vvbToken, STANDARD_1);
        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertEq(t.vvbTokenId, vvbToken);
        assertEq(t.standardId, STANDARD_1);
        assertFalse(t.standardPinned);
    }

    function test_decline_beforePin_allowsAnotherStandard() public {
        uint256 id = _toVvbRequested();
        vm.prank(vvb);
        registry.declineValidation(id, HASH);
        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertEq(uint256(t.status), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
        assertEq(t.vvbTokenId, 0);
        assertEq(t.standardId, 0);

        _addDoc(id, DOC_PDD_S2);
        vm.prank(proponent);
        registry.requestValidation(id, vvbS2Token, STANDARD_2);
        assertEq(registry.getTerritory(id).standardId, STANDARD_2);
    }

    function test_decline_requiresReason() public {
        uint256 id = _toVvbRequested();
        vm.prank(vvb);
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.declineValidation(id, bytes32(0));
    }

    function test_withdrawValidationRequest_clearsVvb() public {
        uint256 id = _toVvbRequested();
        vm.prank(proponent);
        registry.withdrawValidationRequest(id);
        assertEq(registry.getTerritory(id).vvbTokenId, 0);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
    }

    // ------------------------------------------------------------------
    // VVB authorisation
    // ------------------------------------------------------------------

    function test_vvbActions_onlyAssignedVvb() public {
        uint256 id = _toVvbRequested();
        address[3] memory callers = [vvb2, proponent, admin];
        for (uint256 i; i < callers.length; ++i) {
            vm.startPrank(callers[i]);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotAssignedVvb.selector, id, vvbToken));
            registry.acceptValidation(id);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotAssignedVvb.selector, id, vvbToken));
            registry.declineValidation(id, HASH);
            vm.stopPrank();
        }

        vm.prank(vvb);
        registry.acceptValidation(id);
        for (uint256 i; i < callers.length; ++i) {
            vm.startPrank(callers[i]);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotAssignedVvb.selector, id, vvbToken));
            registry.requestRevision(id, HASH);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotAssignedVvb.selector, id, vvbToken));
            registry.reject(id, HASH);
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotAssignedVvb.selector, id, vvbToken));
            registry.validate(
                id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, uint64(block.timestamp + 1), true, HASH
            );
            vm.stopPrank();
        }
    }

    function test_proponentActions_onlyProponent() public {
        uint256 id = _toRevision();
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotTokenOwner.selector, proponentToken, vvb));
        registry.resubmitForValidation(id);
    }

    function test_vvbLosesAccreditation_cannotAct() public {
        uint256 id = _toUnderValidation();
        _revokeAccreditation(vvbToken, STANDARD_1);
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.VvbNotAccredited.selector, vvbToken, STANDARD_1));
        registry.requestRevision(id, HASH);
    }

    function test_vvbNftTransfer_movesRights() public {
        uint256 id = _toVvbRequested();
        address newHolder = makeAddr("newVvbHolder");
        vm.prank(vvb);
        nft.transferFrom(vvb, newHolder, vvbToken);

        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotAssignedVvb.selector, id, vvbToken));
        registry.acceptValidation(id);

        vm.prank(newHolder);
        registry.acceptValidation(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION));
    }

    function test_proponentNftTransfer_movesTerritory() public {
        uint256 id = _toOnboarded();
        address buyer = makeAddr("newOwner");
        vm.prank(proponent);
        nft.transferFrom(proponent, buyer, proponentToken);
        assertEq(registry.ownerOfTerritory(id), buyer);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotTokenOwner.selector, proponentToken, proponent));
        registry.requestValidation(id, vvbToken, STANDARD_1);

        vm.prank(buyer);
        registry.requestValidation(id, vvbToken, STANDARD_1);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED));
    }

    function test_proponentRoleRevoked_blocksActions() public {
        uint256 id = _create();
        vm.prank(admin);
        roles.revokeRole(proponentToken, Roles.PROPONENT, HASH);
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(ITerritoryRegistry.MissingRole.selector, proponentToken, Roles.PROPONENT)
        );
        registry.updateGeometry(id, keccak256("x"));
    }

    // ------------------------------------------------------------------
    // Revision, rejection, validation
    // ------------------------------------------------------------------

    function test_revisionLoop() public {
        uint256 id = _toRevision();
        _addDoc(id, DOC_TITLE);
        vm.prank(proponent);
        registry.resubmitForValidation(id);
        vm.prank(vvb);
        registry.requestRevision(id, HASH);
        vm.prank(proponent);
        registry.resubmitForValidation(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION));
    }

    function test_revisionAndReject_requireHash() public {
        uint256 id = _toUnderValidation();
        vm.startPrank(vvb);
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.requestRevision(id, bytes32(0));
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.reject(id, bytes32(0));
        vm.stopPrank();
    }

    function test_validate_checks() public {
        uint256 id = _toUnderValidation();
        uint64 nowTs = uint64(block.timestamp);
        vm.startPrank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.ValidUntilInPast.selector, nowTs));
        registry.validate(id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, nowTs, true, HASH);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.ValidUntilInPast.selector, nowTs - 1));
        registry.validate(id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, nowTs - 1, true, HASH);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.WarningsNotReviewed.selector, id));
        registry.validate(id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, nowTs + 1, false, HASH);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.MethodologyNotActive.selector, STANDARD_1, METHOD_S2));
        registry.validate(id, METHOD_S2, ITerritoryRegistry.Article6Mode.NONE, nowTs + 1, true, HASH);
        vm.expectRevert(ITerritoryRegistry.EmptyHash.selector);
        registry.validate(id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, nowTs + 1, true, bytes32(0));

        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.TerritoryValidated(
            id, vvbToken, STANDARD_1, METHOD_S1, ITerritoryRegistry.Article6Mode.ARTICLE_6_4, nowTs + 1, HASH
        );
        registry.validate(id, METHOD_S1, ITerritoryRegistry.Article6Mode.ARTICLE_6_4, nowTs + 1, true, HASH);
        vm.stopPrank();

        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertTrue(t.standardPinned);
        assertTrue(t.warningsReviewed);
        assertEq(t.methodologyId, METHOD_S1);
        assertEq(uint256(t.article6Mode), uint256(ITerritoryRegistry.Article6Mode.ARTICLE_6_4));
        assertEq(t.validUntil, nowTs + 1);
    }

    function testFuzz_validate_validUntil(uint64 validUntil) public {
        uint256 id = _toUnderValidation();
        vm.prank(vvb);
        if (validUntil <= block.timestamp) {
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.ValidUntilInPast.selector, validUntil));
            registry.validate(id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, validUntil, true, HASH);
        } else {
            registry.validate(id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, validUntil, true, HASH);
            assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED));
        }
    }

    // ------------------------------------------------------------------
    // Expiry and revalidation
    // ------------------------------------------------------------------

    function test_expiry_boundary() public {
        uint256 id = _toValidated();
        uint64 until = registry.getTerritory(id).validUntil;
        vm.warp(until);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED), "equal is still valid");
        vm.warp(uint256(until) + 1);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.EXPIRED));
        assertEq(uint256(registry.getTerritory(id).status), uint256(ITerritoryRegistry.TerritoryStatus.EXPIRED));
    }

    function test_revalidation_sameStandardOnly() public {
        uint256 id = _toExpired();
        _addDoc(id, DOC_PDD_S2);
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(ITerritoryRegistry.StandardMismatch.selector, id, STANDARD_1, STANDARD_2)
        );
        registry.requestValidation(id, vvbS2Token, STANDARD_2);

        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.StatusChanged(
            id, ITerritoryRegistry.TerritoryStatus.EXPIRED, ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED
        );
        vm.prank(proponent);
        registry.requestValidation(id, vvb2Token, STANDARD_1);

        vm.prank(vvb2);
        registry.acceptValidation(id);
        vm.prank(vvb2);
        registry.validate(
            id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, uint64(block.timestamp) + VALIDITY, true, HASH
        );
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED));
        assertEq(registry.getTerritory(id).standardId, STANDARD_1);
    }

    function test_declineAfterPin_keepsStandard() public {
        uint256 id = _toExpired();
        vm.prank(proponent);
        registry.requestValidation(id, vvb2Token, STANDARD_1);
        vm.prank(vvb2);
        registry.declineValidation(id, HASH);
        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertEq(uint256(t.status), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
        assertEq(t.standardId, STANDARD_1);
        assertTrue(t.standardPinned);

        _addDoc(id, DOC_PDD_S2);
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(ITerritoryRegistry.StandardMismatch.selector, id, STANDARD_1, STANDARD_2)
        );
        registry.requestValidation(id, vvbS2Token, STANDARD_2);
    }

    function test_recordIssuance_beforeValidation_reverts() public {
        uint256 id = _toUnderValidation();
        vm.prank(issuanceManager);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotValidatedYet.selector, id));
        registry.recordIssuance(id);
    }
}

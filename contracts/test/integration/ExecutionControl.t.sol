// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {MarketBase} from "../utils/MarketBase.sol";
import {IExecutionControl as Control} from "../../src/interfaces/IExecutionControl.sol";
import {IInvoiceManager} from "../../src/interfaces/IInvoiceManager.sol";
import {ISponsorshipPolicy} from "../../src/interfaces/ISponsorshipPolicy.sol";
import {IParticipantNFT} from "../../src/interfaces/IParticipantNFT.sol";
import {IRetirementRegistry} from "../../src/interfaces/IRetirementRegistry.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {ReferenceRegistry} from "../../src/registry/ReferenceRegistry.sol";
import {ReviewEvidence} from "../../src/retirement/ReviewEvidence.sol";
import {AddressBook} from "../../src/upgrade/AddressBook.sol";
import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";

abstract contract ControlBase is MarketBase {
    address internal issuer = makeAddr("journal");
    address internal reviewer = makeAddr("independent approver");
    address internal standby = makeAddr("standby");
    address internal officer = makeAddr("registry");
    bytes32 internal report = keccak256("reconciled release");
    bytes32 internal checkpoint = keccak256("fixture hash");

    function _lock() internal {
        vm.prank(admin);
        book.lockWrites();
        assertFalse(book.writesOpen());
    }

    function _proposal(address registrar) internal returns (Control.Admission memory a) {
        uint256 height = block.number;
        vm.roll(height + 1);
        vm.setBlockhash(height, checkpoint);
        return Control.Admission(registrar, reviewer, report, height, checkpoint);
    }

    function _open(address registrar) internal {
        Control.Admission memory a = _proposal(registrar);
        uint64 e = book.epoch();
        vm.prank(admin);
        book.proposeAdmission(e, a);
        vm.prank(reviewer);
        book.approveAdmission(e, report);
        assertTrue(book.writesOpen());
    }

    function _bound(bytes memory data, bytes32 key) internal view returns (bytes memory) {
        return abi.encodePacked(data, key, uint256(book.operation(key).serial));
    }

    function _direct(address actor, address target, bytes memory data) internal returns (bool) {
        vm.prank(actor);
        (bool ok,) = target.call(data);
        return ok;
    }
}

contract ExecutionControlTest is ControlBase {
    uint256 private invoice;
    bytes private pay;
    bytes4 private constant PAY = IInvoiceManager.payWithStablecoin.selector;

    function setUp() public override {
        super.setUp();
        invoice = invoices.onboardingInvoiceOf(_toInvoiced());
        usd.mint(proponent, FEE);
        vm.prank(proponent);
        usd.approve(address(invoices), FEE);
        pay = abi.encodeCall(IInvoiceManager.payWithStablecoin, (invoice, 10));
        vm.startPrank(admin);
        sponsorship.setRule(address(invoices), PAY, ISponsorshipPolicy.Rule(true, bytes32(0), 5));
        sponsorship.setRelayer(relayer, true);
        vm.stopPrank();
        _lock();
        _open(issuer);
    }

    function _origin(uint64 part) private view returns (Control.Origin memory) {
        return Control.Origin(bytes32(invoice), 1, part, keccak256(abi.encode("receipt", part)));
    }

    function _grant(Control.Origin memory o, bytes memory data) private returns (bytes32) {
        uint64 e = book.epoch();
        vm.prank(book.admission().registrar);
        return
            book.grantOperation(
                e, o, address(invoices), proponentToken, proponent, data, uint64(block.timestamp + 1 days)
            );
    }

    function _sponsor(bytes memory data) private returns (bytes32) {
        ERC2771Forwarder.ForwardRequestData memory req = _requestFor(proponentPk, proponent, address(invoices), data);
        vm.prank(relayer);
        sponsorship.executeSponsored(proponentToken, req);
        return keccak256(abi.encode(proponentToken, req));
    }

    function test_defaultDeploymentClosedAndFixtureCannotRunOnPublicChain() public {
        AddressBook strict = new AddressBook(admin, false);
        assertTrue(strict.controlled());
        assertFalse(strict.writesOpen());
        vm.chainId(1);
        vm.expectRevert(Control.InvalidFixture.selector);
        new AddressBook(admin, true);
    }

    function test_oneSourceAcrossPathsAndSeparateEqualInstalment() public {
        bytes32 key = _grant(_origin(1), pay);
        assertEq(_grant(_origin(1), pay), key);
        bytes memory data = _bound(pay, key);
        assertFalse(_direct(proponent, address(invoices), pay));
        assertTrue(_direct(proponent, address(invoices), data));
        ERC2771Forwarder.ForwardRequestData memory req = _requestFor(proponentPk, proponent, address(invoices), data);
        vm.expectRevert(abi.encodeWithSelector(Control.OperationCompleted.selector, key, block.number));
        vm.prank(relayer);
        sponsorship.executeSponsored(proponentToken, req);
        assertEq(sponsorship.usageToday(address(invoices), PAY, proponentToken), 0);
        assertEq(forwarder.nonces(proponent), 0);
        bytes32 second = _grant(_origin(2), pay);
        assertNotEq(key, second);
        bytes memory next = _bound(pay, second);
        bytes32 id = _sponsor(next);
        assertEq(sponsorship.sponsoredBlock(id), book.operation(second).completedBlock);
        assertFalse(_direct(proponent, address(invoices), next));
        req = _requestFor(proponentPk, proponent, address(invoices), next);
        assertNotEq(id, keccak256(abi.encode(proponentToken, req)));
        vm.expectRevert(abi.encodeWithSelector(Control.OperationCompleted.selector, second, block.number));
        vm.prank(relayer);
        sponsorship.executeSponsored(proponentToken, req);
        assertEq(sponsorship.usageToday(address(invoices), PAY, proponentToken), 1);
        assertEq(forwarder.nonces(proponent), 1);
        assertEq(usd.balanceOf(treasury), 20);
        assertEq(invoices.getInvoice(invoice).paidAmount, 20);
    }

    function test_aliasAndChangedPaymentMethodCannotGrantSameLineTwice() public {
        Control.Origin memory original = _origin(1);
        bytes32 key = _grant(original, pay);
        uint64 e = book.epoch();
        bytes memory fiat = abi.encodeCall(IInvoiceManager.claimFiatPayment, (invoice, HASH));
        assertEq(book.operationKey(original, address(invoices), IInvoiceManager.claimFiatPayment.selector), key);
        bytes32 source = original.sourceRef;
        original.sourceRef = HASH;
        vm.startPrank(issuer);
        vm.expectRevert(abi.encodeWithSelector(Control.GrantConflict.selector, key));
        book.grantOperation(
            e, original, address(invoices), proponentToken, proponent, fiat, uint64(block.timestamp + 50)
        );
        original.sourceRef = source;
        original.part = 8;
        vm.expectRevert(abi.encodeWithSelector(Control.GrantConflict.selector, key));
        book.grantOperation(
            e, original, address(invoices), proponentToken, proponent, pay, uint64(block.timestamp + 50)
        );
        original.objectRef = bytes32(invoice + 1);
        vm.expectRevert(Control.InvalidGrant.selector);
        book.grantOperation(
            e, original, address(invoices), proponentToken, proponent, pay, uint64(block.timestamp + 50)
        );
        vm.stopPrank();
    }

    function test_rollbackOnUnsettledPaymentPreservesIntentQuotaAndNonce() public {
        bytes memory data = _bound(pay, _grant(_origin(1), pay));
        vm.prank(proponent);
        usd.approve(address(invoices), 0);
        ERC2771Forwarder.ForwardRequestData memory req = _requestFor(proponentPk, proponent, address(invoices), data);
        vm.expectRevert();
        vm.prank(relayer);
        sponsorship.executeSponsored(proponentToken, req);
        assertEq(forwarder.nonces(proponent), 0);
        assertEq(sponsorship.usageToday(address(invoices), PAY, proponentToken), 0);
        assertEq(invoices.getInvoice(invoice).paidAmount, 0);
        assertEq(book.operation(book.operationKey(_origin(1), address(invoices), PAY)).completedBlock, 0);
        vm.prank(proponent);
        usd.approve(address(invoices), 10);
        _sponsor(data);
        assertEq(invoices.getInvoice(invoice).paidAmount, 10);
    }

    function test_failoverClosesOldWriterAndPinsNewAuthorisation() public {
        bytes32 key = _grant(_origin(1), pay);
        bytes memory old = _bound(pay, key);
        uint64 obsolete = book.epoch();
        _lock();
        assertFalse(_direct(proponent, address(invoices), old));
        Control.Admission memory a = _proposal(standby);
        uint64 e = book.epoch();
        vm.prank(admin);
        book.proposeAdmission(e, a);
        vm.expectRevert(Control.InvalidAdmission.selector);
        vm.prank(standby);
        book.approveAdmission(e, report);
        vm.expectRevert(Control.InvalidAdmission.selector);
        vm.prank(reviewer);
        book.approveAdmission(e, HASH);
        vm.expectRevert(Control.InvalidAdmission.selector);
        vm.prank(reviewer);
        book.approveAdmission(obsolete, report);
        vm.prank(reviewer);
        book.approveAdmission(e, report);
        vm.prank(issuer);
        vm.expectRevert(Control.WritesClosed.selector);
        book.grantOperation(
            e, _origin(2), address(invoices), proponentToken, proponent, pay, uint64(block.timestamp + 60)
        );
        assertFalse(_direct(proponent, address(invoices), old));
        assertEq(_grant(_origin(1), pay), key);
        assertFalse(_direct(proponent, address(invoices), old));
        assertTrue(_direct(proponent, address(invoices), _bound(pay, key)));
        _lock();
        _open(issuer);
        assertEq(book.operation(key).completedBlock, block.number - 1);
    }

    function test_replayGateRequiresRecentCanonicalBlockAndDistinctRoles() public {
        _lock();
        uint64 e = book.epoch();
        Control.Admission memory a = _proposal(issuer);
        a.approver = issuer;
        vm.startPrank(admin);
        vm.expectRevert(Control.InvalidAdmission.selector);
        book.proposeAdmission(e, a);
        a.approver = reviewer;
        a.checkpointHash = HASH;
        vm.expectRevert(Control.InvalidAdmission.selector);
        book.proposeAdmission(e, a);
        a.checkpointHash = checkpoint;
        book.proposeAdmission(e, a);
        vm.stopPrank();
        vm.roll(block.number + 256);
        vm.prank(reviewer);
        vm.expectRevert(Control.InvalidAdmission.selector);
        book.approveAdmission(e, report);
        assertFalse(book.writesOpen());
    }

    function testFuzz_wrongAmountNeverConsumesAnApprovedOperation(uint128 amount) public {
        vm.assume(amount != 10);
        bytes32 key = _grant(_origin(1), pay);
        bytes memory changed = abi.encodeCall(IInvoiceManager.payWithStablecoin, (invoice, amount));
        assertFalse(_direct(proponent, address(invoices), _bound(changed, key)));
        assertEq(book.operation(key).completedBlock, 0);
        assertEq(invoices.getInvoice(invoice).paidAmount, 0);
    }

    function test_expiredAndTransferredGrantsRequireFreshApproval() public {
        bytes32 key = _grant(_origin(1), pay);
        bytes memory old = _bound(pay, key);
        vm.prank(proponent);
        nft.transferFrom(proponent, buyer, proponentToken);
        vm.prank(buyer);
        nft.transferFrom(buyer, proponent, proponentToken);
        assertFalse(_direct(proponent, address(invoices), old));
        assertEq(_grant(_origin(1), pay), key);
        bytes memory next = _bound(pay, key);
        vm.warp(block.timestamp + 1 days + 1);
        assertFalse(_direct(proponent, address(invoices), next));
        assertEq(_grant(_origin(1), pay), key);
        assertEq(book.operation(key).serial, 3);
        assertTrue(_direct(proponent, address(invoices), _bound(pay, key)));
    }
}

contract ReviewControlTest is ControlBase {
    uint256 private receipt;
    uint256 private vintage;
    IVintageToken private asset;
    bytes32 private immutable source = keccak256("unique review 1");
    bytes32 private immutable appeal = keccak256("unique appeal 2");
    bytes32 private immutable originalName = keccak256("Acme");
    bytes32 private original;

    function setUp() public override {
        super.setUp();
        (, vintage, asset) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        asset.transfer(buyer, 80 * T);
        vm.prank(buyer);
        receipt = retirements.retire(buyerToken, address(asset), T, "Acme", HASH);
        original = keccak256(abi.encode(retirements.getRetirement(receipt)));
        _lock();
        _open(issuer);
        vm.prank(admin);
        retirements.setIdentitySource(officer, keccak256("record office"));
        _attest(proponentToken, 11);
        _attest(buyerToken, 22);
        _attest(vvbToken, 33);
        _attest(vvb2Token, 44);
    }

    function _attest(uint256 id, uint256 organisation) private {
        vm.prank(officer);
        retirements.attestOrganisation(id, bytes32(organisation), HASH, uint64(block.timestamp + 5 days));
    }

    function _basis(uint256 revision, uint256 profile, bytes32 name)
        private
        view
        returns (ReviewEvidence.Basis memory)
    {
        return ReviewEvidence.Basis(
            receipt, revision, profile, bytes32(uint256(22)), name, uint64(block.timestamp + 1 days)
        );
    }

    function _prepare() private {
        vm.prank(officer);
        retirements.approveReviewSource(source, _basis(1, vvbToken, originalName));
    }

    function _review() private {
        vm.prank(vvb);
        retirements.reviewBeneficiary(receipt, 0, "Acme", source);
    }

    function test_disputeAndIndependentAppealDoNotAlterRetirementOrGap() public {
        _prepare();
        _review();
        vm.prank(vvb);
        vintages.correctVolume(vintage, 890, HASH);
        vm.prank(buyer);
        retirements.disputeBeneficiary(receipt, 1, HASH);
        assertEq(retirements.beneficiaryReview(receipt).vvbTokenId, 0);
        vm.prank(officer);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        retirements.approveReviewSource(appeal, _basis(3, vvbToken, keccak256("Acme Ltd")));
        _attest(vvb2Token, 33);
        vm.prank(officer);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        retirements.approveReviewSource(appeal, _basis(3, vvb2Token, keccak256("Acme Ltd")));
        _attest(vvb2Token, 44);
        vm.prank(officer);
        retirements.approveReviewSource(appeal, _basis(3, vvb2Token, keccak256("Acme Ltd")));
        vm.prank(vvb);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        retirements.reviewBeneficiary(receipt, 2, "Acme Ltd", appeal);
        vm.prank(vvb2);
        retirements.reviewBeneficiary(receipt, 2, "Acme Ltd", appeal);
        assertEq(retirements.beneficiaryReview(receipt).revision, 3);
        assertEq(retirements.beneficiaryReview(receipt).organisation, "Acme Ltd");
        assertEq(keccak256(abi.encode(retirements.getRetirement(receipt))), original);
        assertEq(retirements.retiredAmount(vintage), T);
        assertFalse(vintages.isRetirable(vintage));
    }

    function test_missingExpiredOrSupersededSourceCannotConfirm() public {
        vm.expectRevert(ReviewEvidence.InvalidEvidence.selector);
        _review();
        _prepare();
        vm.prank(vvb);
        vm.expectRevert(ReviewEvidence.InvalidEvidence.selector);
        retirements.reviewBeneficiary(receipt, 0, "Different name", source);
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(ReviewEvidence.InvalidEvidence.selector);
        _review();
        vm.prank(officer);
        retirements.approveReviewSource(appeal, _basis(1, vvbToken, originalName));
        vm.prank(admin);
        retirements.setIdentitySource(officer, keccak256("updated source"));
        assertEq(retirements.organisationOf(vvbToken), bytes32(0));
        vm.prank(vvb);
        vm.expectRevert(ReviewEvidence.InvalidEvidence.selector);
        retirements.reviewBeneficiary(receipt, 0, "Acme", appeal);
    }

    function test_transferAndReturnInvalidateOldSource() public {
        _prepare();
        vm.prank(vvb);
        nft.transferFrom(vvb, stranger, vvbToken);
        assertEq(retirements.organisationOf(vvbToken), bytes32(0));
        vm.prank(stranger);
        nft.transferFrom(stranger, vvb, vvbToken);
        _attest(vvbToken, 33);
        vm.expectRevert(ReviewEvidence.InvalidEvidence.selector);
        _review();
        assertEq(retirements.beneficiaryReview(receipt).revision, 0);
    }

    function test_independenceCheckedAgainAtUse() public {
        _prepare();
        _attest(vvbToken, 11);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        _review();
        _attest(vvbToken, 22);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        _review();
        vm.prank(officer);
        retirements.revokeAffiliation(vvbToken);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        _review();
        _attest(vvbToken, 33);
        _revokeAccreditation(vvbToken, STANDARD_1);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        _review();
    }

    function test_onlyOfficerAndSourceRevocation() public {
        vm.expectRevert(ReviewEvidence.InvalidEvidence.selector);
        vm.prank(vvb);
        retirements.approveReviewSource(source, _basis(1, vvbToken, originalName));
        _prepare();
        vm.prank(officer);
        retirements.revokeReviewSource(source);
        vm.expectRevert(ReviewEvidence.InvalidEvidence.selector);
        _review();
        vm.prank(stranger);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        retirements.disputeBeneficiary(receipt, 0, source);
    }

    function test_duplicateRetirementAndDeficitRollback() public {
        bytes memory data = abi.encodeCall(IRetirementRegistry.retire, (buyerToken, address(asset), T, "Acme", HASH));
        Control.Origin memory entry = Control.Origin(HASH, 1, 1, source);
        uint64 e = book.epoch();
        vm.prank(issuer);
        bytes32 key = book.grantOperation(
            e, entry, address(retirements), buyerToken, buyer, data, uint64(block.timestamp + 1 days)
        );
        bytes memory callData = _bound(data, key);
        assertFalse(_direct(buyer, address(retirements), data));
        assertTrue(_direct(buyer, address(retirements), callData));
        assertFalse(_direct(buyer, address(retirements), callData));
        vm.prank(vvb);
        vintages.correctVolume(vintage, 900, HASH);
        entry.part = 2;
        entry.sourceRef = appeal;
        vm.prank(issuer);
        key = book.grantOperation(
            e, entry, address(retirements), buyerToken, buyer, data, uint64(block.timestamp + 1 days)
        );
        assertFalse(_direct(buyer, address(retirements), _bound(data, key)));
        assertEq(book.operation(key).completedBlock, 0);
        assertEq(retirements.retirementCount(), 2);
        assertEq(retirements.retiredAmount(vintage), 2 * T);
        assertEq(keccak256(abi.encode(retirements.getRetirement(receipt))), original);
    }
}

contract QuotaSwitchTest is ControlBase {
    function test_policyChangeWhileLockedVoidsPendingApproval() public {
        _lock();
        uint64 e = book.epoch();
        Control.Admission memory proposed = _proposal(issuer);
        vm.prank(admin);
        book.proposeAdmission(e, proposed);
        vm.prank(admin);
        sponsorship.setRelayer(issuer, false);
        assertGt(book.epoch(), e);
        vm.expectRevert(Control.InvalidAdmission.selector);
        vm.prank(reviewer);
        book.approveAdmission(e, report);
        assertFalse(book.writesOpen());
        _open(standby);
    }

    function test_consumptionSurvivesFreshAddressAndRollback() public {
        uint256 profile = _profile(admin);
        (, uint256 pk) = makeAddrAndKey("admin");
        bytes4 selector = ReferenceRegistry.setDocumentType.selector;
        ReferenceRegistry next = new ReferenceRegistry(book, address(forwarder), refs.store());
        ISponsorshipPolicy.Rule memory rule = ISponsorshipPolicy.Rule(true, bytes32(0), 1);
        _lock();
        _open(issuer);
        vm.startPrank(admin);
        sponsorship.setRule(address(refs), selector, rule);
        sponsorship.setRelayer(relayer, true);
        vm.stopPrank();
        bytes memory data = abi.encodeWithSelector(selector, 51, true, "Source");
        ERC2771Forwarder.ForwardRequestData memory req = _requestFor(pk, admin, address(refs), data);
        vm.prank(relayer);
        sponsorship.executeSponsored(profile, req);
        assertEq(sponsorship.usageToday(address(refs), selector, profile), 1);
        vm.prank(admin);
        book.replaceReferenceRegistry(address(refs), address(next));
        assertFalse(book.writesOpen());
        vm.expectRevert(ModuleBase.ReleasePaused.selector);
        vm.prank(admin);
        next.setDocumentType(52, true, "Hold");
        assertFalse(sponsorship.getRule(address(refs), selector).enabled);
        assertFalse(sponsorship.getRule(address(next), selector).enabled);
        vm.prank(admin);
        sponsorship.setRule(address(next), selector, rule);
        _open(standby);
        assertEq(sponsorship.usageToday(address(next), selector, profile), 1);
        assertFalse(sponsorship.getRule(address(next), selector).enabled);
        assertEq(book.sponsorshipFrom(address(next)), (block.timestamp / 1 days + 1) * 1 days);
        assertFalse(sponsorship.isSponsored(address(next), selector, profile));
        vm.prank(admin);
        book.replaceReferenceRegistry(address(next), address(refs));
        _open(issuer);
        assertFalse(sponsorship.getRule(address(refs), selector).enabled);
        vm.prank(admin);
        sponsorship.setRule(address(refs), selector, rule);
        assertFalse(sponsorship.isSponsored(address(refs), selector, profile));
        vm.warp(book.sponsorshipFrom(address(refs)) - 1);
        assertFalse(sponsorship.getRule(address(refs), selector).enabled);
        vm.warp(block.timestamp + 1);
        assertTrue(sponsorship.getRule(address(refs), selector).enabled);
        assertTrue(sponsorship.isSponsored(address(refs), selector, profile));
        assertFalse(sponsorship.isSponsored(address(next), selector, profile));
        assertEq(sponsorship.usageToday(address(refs), selector, profile), 0);
    }
}

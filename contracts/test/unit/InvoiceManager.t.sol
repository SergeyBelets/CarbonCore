// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IERC20Errors, IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {IInvoiceManager} from "../../src/interfaces/IInvoiceManager.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {Roles} from "../../src/libraries/Roles.sol";
import {TestStablecoin} from "../utils/TestStablecoin.sol";

contract InvoiceManagerTest is TerritoryRegistryBase {
    address internal expert = makeAddr("expert");
    uint256 internal expertToken;

    function setUp() public override {
        super.setUp();
        expertToken = _profile(expert);
        _grantRole(expertToken, Roles.EXPERT);
        usd.mint(proponent, 1_000_000e6);
        vm.prank(proponent);
        usd.approve(address(invoices), type(uint256).max);
    }

    function _expertInvoice() internal returns (uint256 invoiceId) {
        vm.prank(expert);
        invoiceId = invoices.issueExpertInvoice(expertToken, proponentToken, 0, address(usd), FEE, HASH);
    }

    function _inv(uint256 id) internal view returns (IInvoiceManager.Invoice memory) {
        return invoices.getInvoice(id);
    }

    // ------------------------------------------------------------------
    // Status x action matrix (Expert invoice: no territory side effects)
    // ------------------------------------------------------------------

    enum Action {
        PAY_FULL,
        PAY_PARTIAL,
        CLAIM,
        CONFIRM,
        REJECT_CLAIM,
        CANCEL
    }

    function _driveExpert(IInvoiceManager.InvoiceStatus s) internal returns (uint256 id) {
        id = _expertInvoice();
        if (s == IInvoiceManager.InvoiceStatus.PAYMENT_CLAIMED) {
            vm.prank(proponent);
            invoices.claimFiatPayment(id, HASH);
        } else if (s == IInvoiceManager.InvoiceStatus.CONFIRMED) {
            vm.prank(proponent);
            invoices.payWithStablecoin(id, FEE);
        } else if (s == IInvoiceManager.InvoiceStatus.CANCELLED) {
            vm.prank(expert);
            invoices.cancelInvoice(id);
        }
    }

    function _allowed(IInvoiceManager.InvoiceStatus s, Action a)
        internal
        pure
        returns (bool, IInvoiceManager.InvoiceStatus)
    {
        if (s == IInvoiceManager.InvoiceStatus.ISSUED) {
            if (a == Action.PAY_FULL) return (true, IInvoiceManager.InvoiceStatus.CONFIRMED);
            if (a == Action.PAY_PARTIAL) return (true, IInvoiceManager.InvoiceStatus.ISSUED);
            if (a == Action.CLAIM) return (true, IInvoiceManager.InvoiceStatus.PAYMENT_CLAIMED);
            if (a == Action.CANCEL) return (true, IInvoiceManager.InvoiceStatus.CANCELLED);
        }
        if (s == IInvoiceManager.InvoiceStatus.PAYMENT_CLAIMED) {
            if (a == Action.CONFIRM) return (true, IInvoiceManager.InvoiceStatus.CONFIRMED);
            if (a == Action.REJECT_CLAIM) return (true, IInvoiceManager.InvoiceStatus.ISSUED);
        }
        return (false, s);
    }

    function test_matrix_expertInvoice() public {
        for (uint256 si = 1; si <= uint256(IInvoiceManager.InvoiceStatus.CANCELLED); ++si) {
            for (uint256 ai; ai <= uint256(Action.CANCEL); ++ai) {
                uint256 snap = vm.snapshotState();
                _checkCell(IInvoiceManager.InvoiceStatus(si), Action(ai));
                vm.revertToState(snap);
            }
        }
    }

    function _checkCell(IInvoiceManager.InvoiceStatus s, Action a) internal {
        uint256 id = _driveExpert(s);
        assertEq(uint256(_inv(id).status), uint256(s));
        (address actor, bytes memory data) = _call(a, id);
        vm.prank(actor);
        (bool ok, bytes memory ret) = address(invoices).call(data);
        (bool allowed, IInvoiceManager.InvoiceStatus to) = _allowed(s, a);
        assertEq(ok, allowed, string.concat("invoice s=", vm.toString(uint256(s)), " a=", vm.toString(uint256(a))));
        if (ok) assertEq(uint256(_inv(id).status), uint256(to));
        else assertEq(bytes4(ret), IInvoiceManager.InvalidInvoiceStatus.selector);
    }

    function _call(Action a, uint256 id) internal view returns (address actor, bytes memory data) {
        actor = proponent;
        if (a == Action.PAY_FULL) {
            data = abi.encodeCall(IInvoiceManager.payWithStablecoin, (id, FEE));
        } else if (a == Action.PAY_PARTIAL) {
            data = abi.encodeCall(IInvoiceManager.payWithStablecoin, (id, FEE / 2));
        } else if (a == Action.CLAIM) {
            data = abi.encodeCall(IInvoiceManager.claimFiatPayment, (id, HASH));
        } else if (a == Action.CONFIRM) {
            actor = expert;
            data = abi.encodeCall(IInvoiceManager.confirmPayment, (id));
        } else if (a == Action.REJECT_CLAIM) {
            actor = expert;
            data = abi.encodeCall(IInvoiceManager.rejectPaymentClaim, (id, HASH));
        } else {
            actor = expert;
            data = abi.encodeCall(IInvoiceManager.cancelInvoice, (id));
        }
    }

    // ------------------------------------------------------------------
    // Onboarding invoices drive the territory
    // ------------------------------------------------------------------

    function test_onboarding_issue() public {
        uint256 id = _toSubmitted();
        vm.prank(admin);
        uint256 invoiceId = invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);
        IInvoiceManager.Invoice memory inv = _inv(invoiceId);
        assertEq(uint256(inv.kind), uint256(IInvoiceManager.InvoiceKind.ONBOARDING));
        assertEq(inv.issuerTokenId, 0);
        assertEq(inv.payerTokenId, proponentToken);
        assertEq(inv.territoryId, id);
        assertEq(invoices.onboardingInvoiceOf(id), invoiceId);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.INVOICED));
    }

    function test_onboarding_issue_checks() public {
        uint256 id = _toSubmitted();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);

        TestStablecoin other = new TestStablecoin();
        vm.startPrank(admin);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.StablecoinNotAccepted.selector, address(other)));
        invoices.issueOnboardingInvoice(id, address(other), FEE, HASH);
        vm.expectRevert(IInvoiceManager.ZeroAmount.selector);
        invoices.issueOnboardingInvoice(id, address(usd), 0, HASH);
        vm.expectRevert(IInvoiceManager.EmptyHash.selector);
        invoices.issueOnboardingInvoice(id, address(usd), FEE, bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.TerritoryNotFound.selector, 99));
        invoices.issueOnboardingInvoice(99, address(usd), FEE, HASH);

        uint256 invoiceId = invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.OpenOnboardingInvoice.selector, id, invoiceId));
        invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);
        vm.stopPrank();
    }

    function test_onboarding_issue_draftTerritoryReverts() public {
        uint256 id = _create();
        vm.prank(admin);
        vm.expectRevert(
            abi.encodeWithSelector(
                ITerritoryRegistry.InvalidStatus.selector, id, ITerritoryRegistry.TerritoryStatus.DRAFT
            )
        );
        invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);
    }

    function test_onboarding_fullStablecoin_toTreasury_onboards() public {
        uint256 id = _toInvoiced();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.expectEmit(address(invoices));
        emit IInvoiceManager.StablecoinPayment(invoiceId, proponent, treasury, FEE, 0);
        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, FEE);
        assertEq(usd.balanceOf(treasury), FEE);
        assertEq(uint256(_inv(invoiceId).status), uint256(IInvoiceManager.InvoiceStatus.CONFIRMED));
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
    }

    function test_onboarding_underpaymentKeepsStatus_thenCompletes() public {
        uint256 id = _toInvoiced();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, FEE - 1);
        assertEq(uint256(_inv(invoiceId).status), uint256(IInvoiceManager.InvoiceStatus.ISSUED));
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.INVOICED));
        assertEq(_inv(invoiceId).paidAmount, FEE - 1);

        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, 1);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
    }

    function test_onboarding_overpaymentRecorded() public {
        uint256 id = _toInvoiced();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.expectEmit(address(invoices));
        emit IInvoiceManager.StablecoinPayment(invoiceId, proponent, treasury, FEE + 5, 5);
        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, FEE + 5);
        assertEq(_inv(invoiceId).paidAmount, FEE + 5);
        assertEq(usd.balanceOf(treasury), FEE + 5);
    }

    function test_onboarding_fiatRejectThenConfirm() public {
        uint256 id = _toPaid();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.NotIssuer.selector, invoiceId, stranger));
        invoices.confirmPayment(invoiceId);

        vm.prank(admin);
        invoices.rejectPaymentClaim(invoiceId, HASH);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.INVOICED));
        vm.prank(proponent);
        invoices.claimFiatPayment(invoiceId, HASH);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.PAID));
        vm.prank(admin);
        invoices.confirmPayment(invoiceId);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
    }

    function test_onboarding_cancelOnlyViaWithdrawal() public {
        uint256 id = _toInvoiced();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.OnboardingCancelOnlyByWithdrawal.selector, invoiceId));
        invoices.cancelInvoice(invoiceId);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, admin));
        invoices.cancelOnboardingInvoice(id);
    }

    function test_onboarding_withdrawBlockedAfterPartialPayment() public {
        uint256 id = _toInvoiced();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, 10);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.PartiallyPaid.selector, invoiceId, 10));
        registry.withdrawSubmission(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.INVOICED));
    }

    function test_onboarding_reissueAfterWithdrawal() public {
        uint256 id = _toInvoiced();
        uint256 first = invoices.onboardingInvoiceOf(id);
        vm.startPrank(proponent);
        registry.withdrawSubmission(id);
        registry.submit(id);
        vm.stopPrank();
        vm.prank(admin);
        uint256 second = invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);
        assertTrue(second != first);
        assertEq(uint256(_inv(first).status), uint256(IInvoiceManager.InvoiceStatus.CANCELLED));
        assertEq(invoices.onboardingInvoiceOf(id), second);
    }

    function test_onboarding_payerFollowsNft() public {
        uint256 id = _toInvoiced();
        uint256 invoiceId = invoices.onboardingInvoiceOf(id);
        vm.prank(proponent);
        nft.transferFrom(proponent, stranger, proponentToken);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.NotPayer.selector, invoiceId, proponent));
        invoices.claimFiatPayment(invoiceId, HASH);
        vm.prank(stranger);
        invoices.claimFiatPayment(invoiceId, HASH);
    }

    // ------------------------------------------------------------------
    // Expert invoices
    // ------------------------------------------------------------------

    function test_expert_paysCurrentHolder_noTerritoryEffect() public {
        uint256 id = _toSubmitted();
        vm.prank(expert);
        uint256 invoiceId = invoices.issueExpertInvoice(expertToken, proponentToken, id, address(usd), FEE, HASH);
        address newHolder = makeAddr("expertBuyer");
        vm.prank(expert);
        nft.transferFrom(expert, newHolder, expertToken);

        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, FEE);
        assertEq(usd.balanceOf(newHolder), FEE);
        assertEq(usd.balanceOf(expert), 0);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.SUBMITTED));
    }

    function test_expert_issue_checks() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotTokenOwner.selector, expertToken, stranger));
        invoices.issueExpertInvoice(expertToken, proponentToken, 0, address(usd), FEE, HASH);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.MissingRole.selector, proponentToken, Roles.EXPERT));
        invoices.issueExpertInvoice(proponentToken, proponentToken, 0, address(usd), FEE, HASH);

        vm.startPrank(expert);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        invoices.issueExpertInvoice(expertToken, 999, 0, address(usd), FEE, HASH);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.TerritoryNotFound.selector, 42));
        invoices.issueExpertInvoice(expertToken, proponentToken, 42, address(usd), FEE, HASH);
        vm.stopPrank();
    }

    function test_expert_cancel_onlyIssuer_andNotPartiallyPaid() public {
        uint256 invoiceId = _expertInvoice();
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.NotIssuer.selector, invoiceId, proponent));
        invoices.cancelInvoice(invoiceId);
        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, 1);
        vm.prank(expert);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.PartiallyPaid.selector, invoiceId, 1));
        invoices.cancelInvoice(invoiceId);
    }

    function test_expert_adminCannotConfirm() public {
        uint256 invoiceId = _expertInvoice();
        vm.prank(proponent);
        invoices.claimFiatPayment(invoiceId, HASH);
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.NotIssuer.selector, invoiceId, admin));
        invoices.confirmPayment(invoiceId);
    }

    // ------------------------------------------------------------------
    // Payment edge cases
    // ------------------------------------------------------------------

    function test_pay_checks() public {
        uint256 invoiceId = _expertInvoice();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.NotPayer.selector, invoiceId, stranger));
        invoices.payWithStablecoin(invoiceId, FEE);
        vm.prank(proponent);
        vm.expectRevert(IInvoiceManager.ZeroAmount.selector);
        invoices.payWithStablecoin(invoiceId, 0);
        vm.prank(proponent);
        vm.expectRevert(IInvoiceManager.EmptyHash.selector);
        invoices.claimFiatPayment(invoiceId, bytes32(0));
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceManager.InvoiceNotFound.selector, 77));
        invoices.payWithStablecoin(77, FEE);
    }

    function test_pay_insufficientAllowanceReverts() public {
        uint256 invoiceId = _expertInvoice();
        vm.prank(proponent);
        usd.approve(address(invoices), FEE - 1);
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(invoices), FEE - 1, FEE)
        );
        invoices.payWithStablecoin(invoiceId, FEE);
        assertEq(_inv(invoiceId).paidAmount, 0);
    }

    function test_rejectClaim_requiresReason() public {
        uint256 invoiceId = _expertInvoice();
        vm.prank(proponent);
        invoices.claimFiatPayment(invoiceId, HASH);
        vm.prank(expert);
        vm.expectRevert(IInvoiceManager.EmptyHash.selector);
        invoices.rejectPaymentClaim(invoiceId, bytes32(0));
    }

    function testFuzz_pay_settlesExactlyAtAmount(uint96 first, uint96 second) public {
        uint256 invoiceId = _expertInvoice();
        uint256 a = bound(first, 1, FEE * 2);
        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, a);
        if (a >= FEE) {
            assertEq(uint256(_inv(invoiceId).status), uint256(IInvoiceManager.InvoiceStatus.CONFIRMED));
            return;
        }
        uint256 b = bound(second, 1, FEE * 2);
        vm.prank(proponent);
        invoices.payWithStablecoin(invoiceId, b);
        IInvoiceManager.InvoiceStatus expected =
            a + b >= FEE ? IInvoiceManager.InvoiceStatus.CONFIRMED : IInvoiceManager.InvoiceStatus.ISSUED;
        assertEq(uint256(_inv(invoiceId).status), uint256(expected));
        assertEq(usd.balanceOf(expert), a + b);
    }
}

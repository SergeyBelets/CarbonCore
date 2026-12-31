// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IInvoiceManager} from "../interfaces/IInvoiceManager.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";

/// @title InvoiceManager
/// @notice Invoice state machine, see docs/state-machine.md section 3.
///         ISSUED -> PAYMENT_CLAIMED (payer, fiat) -> CONFIRMED (issuer)
///         ISSUED -> CONFIRMED (full stablecoin payment, automatic)
///         PAYMENT_CLAIMED -> ISSUED (issuer: payment not found)
///         ISSUED -> CANCELLED (issuer; onboarding invoices only via territory withdrawal)
///         Onboarding invoices (Admin) drive the territory; Expert invoices do not.
///         Onboarding payments go to the treasury, Expert payments to the current Expert NFT holder.
contract InvoiceManager is IInvoiceManager, ModuleBase, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// @custom:storage-location erc7201:carboncore.storage.InvoiceManager
    struct InvoiceManagerStorage {
        uint256 invoiceCount;
        mapping(uint256 invoiceId => Invoice) invoices;
        mapping(uint256 territoryId => uint256 invoiceId) onboardingInvoiceOf;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.InvoiceManager")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x3a4cb73b160220f80fc808755b3ff48efa9b1d608a52f8d224314dbfc7875a00;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    // ------------------------------------------------------------------
    // Issue
    // ------------------------------------------------------------------

    /// @inheritdoc IInvoiceManager
    function issueOnboardingInvoice(uint256 territoryId, address stablecoin, uint256 amount, bytes32 documentHash)
        external
        whenOpen
        onlyAdmin
        returns (uint256 invoiceId)
    {
        InvoiceManagerStorage storage $ = _storage();
        uint256 previous = $.onboardingInvoiceOf[territoryId];
        if (previous != 0) {
            InvoiceStatus ps = $.invoices[previous].status;
            if (ps == InvoiceStatus.ISSUED || ps == InvoiceStatus.PAYMENT_CLAIMED) {
                revert OpenOnboardingInvoice(territoryId, previous);
            }
        }
        _checkTerms(stablecoin, amount, documentHash);
        ITerritoryRegistry territories = _territoryRegistry();
        uint256 payerTokenId = territories.getTerritory(territoryId).proponentTokenId;

        invoiceId = _create(InvoiceKind.ONBOARDING, territoryId, 0, payerTokenId, stablecoin, amount, documentHash);
        $.onboardingInvoiceOf[territoryId] = invoiceId;
        territories.onOnboardingInvoiceIssued(territoryId);
    }

    /// @inheritdoc IInvoiceManager
    function issueExpertInvoice(
        uint256 expertTokenId,
        uint256 payerTokenId,
        uint256 territoryId,
        address stablecoin,
        uint256 amount,
        bytes32 documentHash
    ) external whenOpen returns (uint256 invoiceId) {
        _requireTokenOwner(expertTokenId);
        _consumeOperation(expertTokenId);
        if (!_roleRegistry().hasRole(expertTokenId, Roles.EXPERT)) revert MissingRole(expertTokenId, Roles.EXPERT);
        _participantNft().ownerOf(payerTokenId); // reverts for a nonexistent payer profile
        if (territoryId != 0) _territoryRegistry().statusOf(territoryId); // reverts for an unknown territory
        _checkTerms(stablecoin, amount, documentHash);
        invoiceId =
            _create(InvoiceKind.EXPERT, territoryId, expertTokenId, payerTokenId, stablecoin, amount, documentHash);
    }

    // ------------------------------------------------------------------
    // Pay
    // ------------------------------------------------------------------

    /// @inheritdoc IInvoiceManager
    function payWithStablecoin(uint256 invoiceId, uint256 amount) external whenOpen nonReentrant {
        Invoice storage inv = _invoice(invoiceId);
        _requireStatus(invoiceId, inv, InvoiceStatus.ISSUED);
        address payer = _requirePayer(invoiceId, inv);
        _consumeOperation(inv.payerTokenId);
        if (amount == 0) revert ZeroAmount();

        address recipient = inv.kind == InvoiceKind.ONBOARDING
            ? _referenceRegistry().treasury()
            : _participantNft().ownerOf(inv.issuerTokenId);

        uint256 paid = inv.paidAmount + amount;
        inv.paidAmount = paid;
        uint256 overpayment = paid > inv.amount ? paid - inv.amount : 0;
        bool settled = paid >= inv.amount;
        if (settled) _setStatus(invoiceId, inv, InvoiceStatus.CONFIRMED);

        IERC20(inv.stablecoin).safeTransferFrom(payer, recipient, amount);
        emit StablecoinPayment(invoiceId, payer, recipient, amount, overpayment);

        if (settled && inv.kind == InvoiceKind.ONBOARDING) {
            _territoryRegistry().onOnboardingConfirmed(inv.territoryId);
        }
    }

    /// @inheritdoc IInvoiceManager
    function claimFiatPayment(uint256 invoiceId, bytes32 proofHash) external whenOpen {
        Invoice storage inv = _invoice(invoiceId);
        _requireStatus(invoiceId, inv, InvoiceStatus.ISSUED);
        _requirePayer(invoiceId, inv);
        _consumeOperation(inv.payerTokenId);
        if (proofHash == bytes32(0)) revert EmptyHash();
        _setStatus(invoiceId, inv, InvoiceStatus.PAYMENT_CLAIMED);
        emit FiatPaymentClaimed(invoiceId, proofHash);
        if (inv.kind == InvoiceKind.ONBOARDING) _territoryRegistry().onOnboardingPaymentClaimed(inv.territoryId);
    }

    /// @inheritdoc IInvoiceManager
    function confirmPayment(uint256 invoiceId) external whenOpen {
        Invoice storage inv = _invoice(invoiceId);
        _requireStatus(invoiceId, inv, InvoiceStatus.PAYMENT_CLAIMED);
        _requireIssuer(invoiceId, inv);
        _setStatus(invoiceId, inv, InvoiceStatus.CONFIRMED);
        if (inv.kind == InvoiceKind.ONBOARDING) _territoryRegistry().onOnboardingConfirmed(inv.territoryId);
    }

    /// @inheritdoc IInvoiceManager
    function rejectPaymentClaim(uint256 invoiceId, bytes32 reasonHash) external whenOpen {
        Invoice storage inv = _invoice(invoiceId);
        _requireStatus(invoiceId, inv, InvoiceStatus.PAYMENT_CLAIMED);
        _requireIssuer(invoiceId, inv);
        if (reasonHash == bytes32(0)) revert EmptyHash();
        _setStatus(invoiceId, inv, InvoiceStatus.ISSUED);
        emit PaymentClaimRejected(invoiceId, reasonHash);
        if (inv.kind == InvoiceKind.ONBOARDING) _territoryRegistry().onOnboardingPaymentRejected(inv.territoryId);
    }

    // ------------------------------------------------------------------
    // Cancel
    // ------------------------------------------------------------------

    /// @inheritdoc IInvoiceManager
    function cancelInvoice(uint256 invoiceId) external whenOpen {
        Invoice storage inv = _invoice(invoiceId);
        if (inv.kind == InvoiceKind.ONBOARDING) revert OnboardingCancelOnlyByWithdrawal(invoiceId);
        _requireStatus(invoiceId, inv, InvoiceStatus.ISSUED);
        _requireIssuer(invoiceId, inv);
        if (inv.paidAmount != 0) revert PartiallyPaid(invoiceId, inv.paidAmount);
        _setStatus(invoiceId, inv, InvoiceStatus.CANCELLED);
    }

    /// @inheritdoc IInvoiceManager
    function cancelOnboardingInvoice(uint256 territoryId) external whenOpen {
        _requireModule(ModuleKeys.TERRITORY_REGISTRY);
        uint256 invoiceId = _storage().onboardingInvoiceOf[territoryId];
        if (invoiceId == 0) revert NoOpenOnboardingInvoice(territoryId);
        Invoice storage inv = _storage().invoices[invoiceId];
        _requireStatus(invoiceId, inv, InvoiceStatus.ISSUED);
        if (inv.paidAmount != 0) revert PartiallyPaid(invoiceId, inv.paidAmount);
        _setStatus(invoiceId, inv, InvoiceStatus.CANCELLED);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IInvoiceManager
    function getInvoice(uint256 invoiceId) external view returns (Invoice memory) {
        return _invoice(invoiceId);
    }

    /// @inheritdoc IInvoiceManager
    function onboardingInvoiceOf(uint256 territoryId) external view returns (uint256) {
        return _storage().onboardingInvoiceOf[territoryId];
    }

    /// @inheritdoc IInvoiceManager
    function invoiceCount() external view returns (uint256) {
        return _storage().invoiceCount;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    function _create(
        InvoiceKind kind,
        uint256 territoryId,
        uint256 issuerTokenId,
        uint256 payerTokenId,
        address stablecoin,
        uint256 amount,
        bytes32 documentHash
    ) private returns (uint256 invoiceId) {
        InvoiceManagerStorage storage $ = _storage();
        invoiceId = ++$.invoiceCount;
        $.invoices[invoiceId] = Invoice({
            kind: kind,
            status: InvoiceStatus.ISSUED,
            territoryId: territoryId,
            issuerTokenId: issuerTokenId,
            payerTokenId: payerTokenId,
            stablecoin: stablecoin,
            amount: amount,
            paidAmount: 0,
            documentHash: documentHash
        });
        emit InvoiceIssued(invoiceId, kind, territoryId, issuerTokenId, payerTokenId, stablecoin, amount, documentHash);
        emit InvoiceStatusChanged(invoiceId, InvoiceStatus.NONE, InvoiceStatus.ISSUED);
    }

    function _checkTerms(address stablecoin, uint256 amount, bytes32 documentHash) private view {
        if (!_referenceRegistry().isAcceptedStablecoin(stablecoin)) revert StablecoinNotAccepted(stablecoin);
        if (amount == 0) revert ZeroAmount();
        if (documentHash == bytes32(0)) revert EmptyHash();
    }

    function _invoice(uint256 invoiceId) private view returns (Invoice storage inv) {
        inv = _storage().invoices[invoiceId];
        if (inv.status == InvoiceStatus.NONE) revert InvoiceNotFound(invoiceId);
    }

    function _requireStatus(uint256 invoiceId, Invoice storage inv, InvoiceStatus expected) private view {
        if (inv.status != expected) revert InvalidInvoiceStatus(invoiceId, inv.status);
    }

    function _requirePayer(uint256 invoiceId, Invoice storage inv) private view returns (address caller) {
        caller = _msgSender();
        if (_participantNft().ownerOf(inv.payerTokenId) != caller) revert NotPayer(invoiceId, caller);
    }

    function _requireIssuer(uint256 invoiceId, Invoice storage inv) private view {
        address caller = _msgSender();
        address issuer =
            inv.kind == InvoiceKind.ONBOARDING ? addressBook.admin() : _participantNft().ownerOf(inv.issuerTokenId);
        if (caller != issuer) revert NotIssuer(invoiceId, caller);
    }

    function _setStatus(uint256 invoiceId, Invoice storage inv, InvoiceStatus to) private {
        InvoiceStatus from = inv.status;
        inv.status = to;
        emit InvoiceStatusChanged(invoiceId, from, to);
    }

    function _territoryRegistry() private view returns (ITerritoryRegistry) {
        return ITerritoryRegistry(_module(ModuleKeys.TERRITORY_REGISTRY));
    }

    function _referenceRegistry() private view returns (IReferenceRegistry) {
        return IReferenceRegistry(_module(ModuleKeys.REFERENCE_REGISTRY));
    }

    function _roleRegistry() private view returns (IRoleRegistry) {
        return IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY));
    }

    function _storage() private pure returns (InvoiceManagerStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

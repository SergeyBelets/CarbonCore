// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IInvoiceManager
/// @notice Invoice state machine (docs/state-machine.md, section 3). Invoices are issued by
///         Admin (onboarding, moves the territory) and by Experts (does not move the territory).
///         An invoice is confirmed by whoever issued it.
interface IInvoiceManager {
    enum InvoiceStatus {
        NONE,
        ISSUED,
        PAYMENT_CLAIMED,
        CONFIRMED,
        CANCELLED
    }

    enum InvoiceKind {
        ONBOARDING,
        EXPERT
    }

    /// @dev issuerTokenId is 0 for onboarding invoices (issuer = Admin Safe).
    struct Invoice {
        InvoiceKind kind;
        InvoiceStatus status;
        uint256 territoryId;
        uint256 issuerTokenId;
        uint256 payerTokenId;
        address stablecoin;
        uint256 amount;
        uint256 paidAmount;
        bytes32 documentHash;
    }

    error InvoiceNotFound(uint256 invoiceId);
    error InvalidInvoiceStatus(uint256 invoiceId, InvoiceStatus current);
    error StablecoinNotAccepted(address token);
    error ZeroAmount();
    error EmptyHash();
    error MissingRole(uint256 tokenId, bytes32 role);
    error NotIssuer(uint256 invoiceId, address caller);
    error NotPayer(uint256 invoiceId, address caller);
    error OpenOnboardingInvoice(uint256 territoryId, uint256 invoiceId);
    error NoOpenOnboardingInvoice(uint256 territoryId);
    error PartiallyPaid(uint256 invoiceId, uint256 paidAmount);
    error OnboardingCancelOnlyByWithdrawal(uint256 invoiceId);

    event InvoiceStatusChanged(uint256 indexed invoiceId, InvoiceStatus indexed from, InvoiceStatus indexed to);
    event InvoiceIssued(
        uint256 indexed invoiceId,
        InvoiceKind kind,
        uint256 indexed territoryId,
        uint256 issuerTokenId,
        uint256 payerTokenId,
        address stablecoin,
        uint256 amount,
        bytes32 documentHash
    );
    event StablecoinPayment(
        uint256 indexed invoiceId, address indexed payer, address indexed recipient, uint256 amount, uint256 overpayment
    );
    event FiatPaymentClaimed(uint256 indexed invoiceId, bytes32 proofHash);
    event PaymentClaimRejected(uint256 indexed invoiceId, bytes32 reasonHash);

    function issueOnboardingInvoice(uint256 territoryId, address stablecoin, uint256 amount, bytes32 documentHash)
        external
        returns (uint256 invoiceId);

    function issueExpertInvoice(
        uint256 expertTokenId,
        uint256 payerTokenId,
        uint256 territoryId,
        address stablecoin,
        uint256 amount,
        bytes32 documentHash
    ) external returns (uint256 invoiceId);

    function payWithStablecoin(uint256 invoiceId, uint256 amount) external;

    function claimFiatPayment(uint256 invoiceId, bytes32 proofHash) external;

    function confirmPayment(uint256 invoiceId) external;

    function rejectPaymentClaim(uint256 invoiceId, bytes32 reasonHash) external;

    /// @notice Issuer cancels an unpaid invoice. Onboarding invoices are cancelled only
    ///         through territory withdrawal (TerritoryRegistry.withdrawSubmission).
    function cancelInvoice(uint256 invoiceId) external;

    /// @notice TerritoryRegistry only: cancels the open onboarding invoice on withdrawal.
    function cancelOnboardingInvoice(uint256 territoryId) external;

    function getInvoice(uint256 invoiceId) external view returns (Invoice memory);

    /// @notice Last onboarding invoice of a territory (0 if none).
    function onboardingInvoiceOf(uint256 territoryId) external view returns (uint256);

    function invoiceCount() external view returns (uint256);
}

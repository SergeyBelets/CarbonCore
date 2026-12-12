// SPDX-License-Identifier: UNLICENSED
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

    event InvoiceStatusChanged(uint256 indexed invoiceId, InvoiceStatus indexed from, InvoiceStatus indexed to);
    event InvoiceIssued(
        uint256 indexed invoiceId, InvoiceKind kind, uint256 indexed territoryId, address stablecoin, uint256 amount
    );
    event StablecoinPayment(uint256 indexed invoiceId, address indexed payer, uint256 amount, uint256 overpayment);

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

    function cancelInvoice(uint256 invoiceId) external;

    /// @notice TerritoryRegistry only: cancels the open onboarding invoice on withdrawal.
    function cancelOnboardingInvoice(uint256 territoryId) external;

    function getInvoice(uint256 invoiceId) external view returns (Invoice memory);
}

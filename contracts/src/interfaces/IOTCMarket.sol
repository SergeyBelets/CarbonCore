// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IOTCMarket
/// @notice Single OTC contract. Order kinds: MARKET (instant, anyone with the Buyer role, partial fills
///         for stablecoin settlement), DIRECT (one named counterparty, full amount) and RFQ (a buyer posts a
///         request, sellers answer with escrowed quotes addressed to that buyer). Sellers' tokens are held
///         in escrow. Settlement in an accepted stablecoin (atomic) or in fiat (buyer reserves, seller
///         confirms receipt manually).
interface IOTCMarket {
    enum OrderKind {
        MARKET,
        DIRECT,
        RFQ
    }

    enum Settlement {
        STABLECOIN,
        FIAT
    }

    enum OrderStatus {
        NONE,
        OPEN,
        FIAT_PENDING,
        FILLED,
        CANCELLED,
        FORCE_CANCELLED
    }

    struct OrderParams {
        uint256 sellerTokenId;
        OrderKind kind;
        Settlement settlement;
        address vintageToken;
        uint256 amount;
        address stablecoin;
        uint256 pricePerToken;
        uint256 counterpartyTokenId;
    }

    /// @dev amount = tokens currently in escrow. pricePerToken = stablecoin units per 1e18 token units
    ///      (informational for fiat). Pending fields are set while a fiat fill awaits confirmation.
    struct Order {
        OrderKind kind;
        Settlement settlement;
        OrderStatus status;
        uint256 sellerTokenId;
        address seller;
        address vintageToken;
        uint256 amount;
        address stablecoin;
        uint256 pricePerToken;
        uint256 counterpartyTokenId;
        uint256 rfqId;
        uint256 pendingBuyerTokenId;
        address pendingBuyer;
    }

    struct Rfq {
        uint256 buyerTokenId;
        address buyer;
        address vintageToken;
        uint256 amount;
        bytes32 detailsHash;
        bool open;
    }

    error OrderNotFound(uint256 orderId);
    error RfqNotFound(uint256 rfqId);
    error InvalidOrderStatus(uint256 orderId, OrderStatus current);
    error RfqClosed(uint256 rfqId);
    error NotVintageToken(address token);
    error StablecoinNotAccepted(address token);
    error InvalidSettlementTerms();
    error InvalidKind();
    error ZeroAmount();
    error ZeroPrice();
    error EmptyHash();
    error AmountExceedsOrder(uint256 requested, uint256 available);
    error FullFillRequired(uint256 requested, uint256 available);
    error NotCounterparty(uint256 orderId, uint256 buyerTokenId);
    error NotSeller(uint256 orderId, address caller);
    error NotRfqBuyer(uint256 rfqId, address caller);
    error RfqTokenMismatch(uint256 rfqId, address expected, address provided);
    error MissingRole(uint256 tokenId, bytes32 role);
    error NoCounterparty();

    event OrderCreated(
        uint256 indexed orderId,
        OrderKind kind,
        Settlement settlement,
        uint256 indexed sellerTokenId,
        address indexed vintageToken,
        uint256 amount,
        address stablecoin,
        uint256 pricePerToken,
        uint256 counterpartyTokenId,
        uint256 rfqId
    );
    event OrderStatusChanged(uint256 indexed orderId, OrderStatus indexed from, OrderStatus indexed to);
    event OrderFilled(
        uint256 indexed orderId, uint256 indexed buyerTokenId, address buyer, uint256 amount, uint256 paid
    );
    event FiatFillReserved(uint256 indexed orderId, uint256 indexed buyerTokenId, address buyer, uint256 amount);
    event FiatFillRejected(uint256 indexed orderId, uint256 indexed buyerTokenId);
    event RfqCreated(
        uint256 indexed rfqId, uint256 indexed buyerTokenId, address vintageToken, uint256 amount, bytes32 detailsHash
    );
    event RfqClosedEvent(uint256 indexed rfqId);
    event ForceCancelled(address indexed vintageToken, address indexed seller, uint256 returned);

    // Seller (Proponent or Buyer role)
    function createOrder(OrderParams calldata params) external returns (uint256 orderId);

    function createOrderWithPermit(OrderParams calldata params, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
        external
        returns (uint256 orderId);

    function quoteRfq(
        uint256 rfqId,
        uint256 sellerTokenId,
        address vintageToken,
        uint256 amount,
        Settlement settlement,
        address stablecoin,
        uint256 pricePerToken
    ) external returns (uint256 orderId);

    function cancel(uint256 orderId) external;

    function confirmFiatSettlement(uint256 orderId) external;

    function rejectFiatSettlement(uint256 orderId) external;

    // Buyer
    function createRfq(uint256 buyerTokenId, address vintageToken, uint256 amount, bytes32 detailsHash)
        external
        returns (uint256 rfqId);

    function closeRfq(uint256 rfqId) external;

    function fill(uint256 orderId, uint256 buyerTokenId, uint256 amount) external;

    /// @notice IssuanceManager only: force-cancels all the seller's open and fiat-pending orders for the token,
    ///         returns all their escrow to the seller and returns min(total returned, maxAmount), the part
    ///         IssuanceManager then burns from the seller.
    function forceCancelForReversal(address vintageToken, address seller, uint256 maxAmount)
        external
        returns (uint256 returned);

    function getOrder(uint256 orderId) external view returns (Order memory);

    function getRfq(uint256 rfqId) external view returns (Rfq memory);

    function orderCount() external view returns (uint256);

    function rfqCount() external view returns (uint256);
}

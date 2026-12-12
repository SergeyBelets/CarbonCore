// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IOTCMarket
/// @notice Single OTC contract: RFQ, Direct and Market/Instant orders with escrow.
///         Settlement in accepted stablecoins, or fiat with manual confirmation.
interface IOTCMarket {
    enum OrderKind {
        RFQ,
        DIRECT,
        MARKET
    }

    enum Settlement {
        STABLECOIN,
        FIAT
    }

    enum OrderStatus {
        NONE,
        OPEN,
        FILLED,
        FIAT_PENDING,
        CANCELLED,
        FORCE_CANCELLED
    }

    struct Order {
        OrderKind kind;
        Settlement settlement;
        OrderStatus status;
        uint256 sellerTokenId;
        address seller;
        address vintageToken;
        uint256 amount;
        address stablecoin;
        uint256 price;
        uint256 counterpartyTokenId;
    }

    event OrderStatusChanged(uint256 indexed orderId, OrderStatus indexed from, OrderStatus indexed to);

    function createOrder(Order calldata order) external returns (uint256 orderId);

    function fill(uint256 orderId, uint256 buyerTokenId, uint256 amount) external;

    function confirmFiatSettlement(uint256 orderId) external;

    function cancel(uint256 orderId) external;

    /// @notice IssuanceManager only: force-cancels the seller's open orders for a token and returns up to
    ///         maxAmount of escrow to the seller, who is then burned by IssuanceManager. Returns the amount returned.
    function forceCancelForReversal(address vintageToken, address seller, uint256 maxAmount)
        external
        returns (uint256 returned);

    function getOrder(uint256 orderId) external view returns (Order memory);
}

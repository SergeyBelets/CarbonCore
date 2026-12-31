// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IOTCMarket} from "../interfaces/IOTCMarket.sol";
import {IIssuanceManager} from "../interfaces/IIssuanceManager.sol";
import {IReferenceRegistry} from "../interfaces/IReferenceRegistry.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";

/// @title OTCMarket
/// @notice See IOTCMarket. Orders belong to the address that escrowed the tokens (`seller`); payments go to
///         that address and only it can cancel or confirm. Stablecoin cost = ceil(amount x pricePerToken / 1e18).
contract OTCMarket is IOTCMarket, ModuleBase, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    uint256 public constant TOKEN_UNIT = 1e18;

    /// @custom:storage-location erc7201:carboncore.storage.OTCMarket
    struct OTCMarketStorage {
        uint256 orderCount;
        uint256 rfqCount;
        mapping(uint256 orderId => Order) orders;
        mapping(uint256 rfqId => Rfq) rfqs;
        mapping(address token => mapping(address seller => uint256[] orderIds)) sellerOrders;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.OTCMarket")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x6aabd11b6d502bc8cb57be595701a3ab808efdf311a8fba8b78c9bb571c61d00;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    // ------------------------------------------------------------------
    // Seller
    // ------------------------------------------------------------------

    /// @inheritdoc IOTCMarket
    function createOrder(OrderParams calldata params) external whenOpen nonReentrant returns (uint256 orderId) {
        if (params.kind == OrderKind.RFQ) revert InvalidKind();
        orderId = _create(params, 0);
    }

    /// @inheritdoc IOTCMarket
    function createOrderWithPermit(OrderParams calldata params, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
        external
        whenOpen
        nonReentrant
        returns (uint256 orderId)
    {
        if (params.kind == OrderKind.RFQ) revert InvalidKind();
        IERC20Permit(params.vintageToken).permit(_msgSender(), address(this), params.amount, deadline, v, r, s);
        orderId = _create(params, 0);
    }

    /// @inheritdoc IOTCMarket
    function quoteRfq(
        uint256 rfqId,
        uint256 sellerTokenId,
        address vintageToken,
        uint256 amount,
        Settlement settlement,
        address stablecoin,
        uint256 pricePerToken
    ) external whenOpen nonReentrant returns (uint256 orderId) {
        Rfq storage q = _rfq(rfqId);
        if (!q.open) revert RfqClosed(rfqId);
        if (q.vintageToken != address(0) && q.vintageToken != vintageToken) {
            revert RfqTokenMismatch(rfqId, q.vintageToken, vintageToken);
        }
        if (amount > q.amount) revert AmountExceedsOrder(amount, q.amount);
        orderId = _create(
            OrderParams({
                sellerTokenId: sellerTokenId,
                kind: OrderKind.RFQ,
                settlement: settlement,
                vintageToken: vintageToken,
                amount: amount,
                stablecoin: stablecoin,
                pricePerToken: pricePerToken,
                counterpartyTokenId: q.buyerTokenId
            }),
            rfqId
        );
    }

    /// @inheritdoc IOTCMarket
    function cancel(uint256 orderId) external whenOpen nonReentrant {
        Order storage o = _order(orderId);
        _requireStatus(orderId, o, OrderStatus.OPEN);
        _requireSeller(orderId, o);
        uint256 amount = o.amount;
        o.amount = 0;
        _setStatus(orderId, o, OrderStatus.CANCELLED);
        IERC20(o.vintageToken).safeTransfer(o.seller, amount);
    }

    /// @inheritdoc IOTCMarket
    function confirmFiatSettlement(uint256 orderId) external whenOpen nonReentrant {
        Order storage o = _order(orderId);
        _requireStatus(orderId, o, OrderStatus.FIAT_PENDING);
        _requireSeller(orderId, o);
        uint256 amount = o.amount;
        address buyer = o.pendingBuyer;
        uint256 buyerTokenId = o.pendingBuyerTokenId;
        o.amount = 0;
        _setStatus(orderId, o, OrderStatus.FILLED);
        if (o.rfqId != 0) _closeRfq(o.rfqId);
        IERC20(o.vintageToken).safeTransfer(buyer, amount);
        emit OrderFilled(orderId, buyerTokenId, buyer, amount, 0);
    }

    /// @inheritdoc IOTCMarket
    function rejectFiatSettlement(uint256 orderId) external whenOpen {
        Order storage o = _order(orderId);
        _requireStatus(orderId, o, OrderStatus.FIAT_PENDING);
        _requireSeller(orderId, o);
        uint256 buyerTokenId = o.pendingBuyerTokenId;
        o.pendingBuyer = address(0);
        o.pendingBuyerTokenId = 0;
        _setStatus(orderId, o, OrderStatus.OPEN);
        emit FiatFillRejected(orderId, buyerTokenId);
    }

    // ------------------------------------------------------------------
    // Buyer
    // ------------------------------------------------------------------

    /// @inheritdoc IOTCMarket
    function createRfq(uint256 buyerTokenId, address vintageToken, uint256 amount, bytes32 detailsHash)
        external
        whenOpen
        returns (uint256 rfqId)
    {
        _requireTokenOwner(buyerTokenId);
        _consumeOperation(buyerTokenId);
        _requireRole(buyerTokenId, Roles.BUYER);
        if (vintageToken != address(0)) _requireVintageToken(vintageToken);
        if (amount == 0) revert ZeroAmount();
        if (detailsHash == bytes32(0)) revert EmptyHash();
        OTCMarketStorage storage $ = _storage();
        rfqId = ++$.rfqCount;
        $.rfqs[rfqId] = Rfq({
            buyerTokenId: buyerTokenId,
            buyer: _msgSender(),
            vintageToken: vintageToken,
            amount: amount,
            detailsHash: detailsHash,
            open: true
        });
        emit RfqCreated(rfqId, buyerTokenId, vintageToken, amount, detailsHash);
    }

    /// @inheritdoc IOTCMarket
    function closeRfq(uint256 rfqId) external whenOpen {
        Rfq storage q = _rfq(rfqId);
        if (_msgSender() != q.buyer) revert NotRfqBuyer(rfqId, _msgSender());
        if (!q.open) revert RfqClosed(rfqId);
        _closeRfq(rfqId);
    }

    /// @inheritdoc IOTCMarket
    function fill(uint256 orderId, uint256 buyerTokenId, uint256 amount) external whenOpen nonReentrant {
        Order storage o = _order(orderId);
        _requireStatus(orderId, o, OrderStatus.OPEN);
        _requireTokenOwner(buyerTokenId);
        _consumeOperation(buyerTokenId);
        _requireRole(buyerTokenId, Roles.BUYER);
        if (amount == 0) revert ZeroAmount();
        if (amount > o.amount) revert AmountExceedsOrder(amount, o.amount);
        if (o.kind != OrderKind.MARKET) {
            if (buyerTokenId != o.counterpartyTokenId) revert NotCounterparty(orderId, buyerTokenId);
        }
        bool fullOnly = o.kind != OrderKind.MARKET || o.settlement == Settlement.FIAT;
        if (fullOnly && amount != o.amount) revert FullFillRequired(amount, o.amount);
        if (o.rfqId != 0 && !_storage().rfqs[o.rfqId].open) revert RfqClosed(o.rfqId);

        address buyer = _msgSender();
        if (o.settlement == Settlement.FIAT) {
            o.pendingBuyer = buyer;
            o.pendingBuyerTokenId = buyerTokenId;
            _setStatus(orderId, o, OrderStatus.FIAT_PENDING);
            emit FiatFillReserved(orderId, buyerTokenId, buyer, amount);
            return;
        }

        uint256 cost = Math.mulDiv(amount, o.pricePerToken, TOKEN_UNIT, Math.Rounding.Ceil);
        uint256 left = o.amount - amount;
        o.amount = left;
        if (left == 0) {
            _setStatus(orderId, o, OrderStatus.FILLED);
            if (o.rfqId != 0) _closeRfq(o.rfqId);
        }
        IERC20(o.stablecoin).safeTransferFrom(buyer, o.seller, cost);
        IERC20(o.vintageToken).safeTransfer(buyer, amount);
        emit OrderFilled(orderId, buyerTokenId, buyer, amount, cost);
    }

    // ------------------------------------------------------------------
    // IssuanceManager
    // ------------------------------------------------------------------

    /// @inheritdoc IOTCMarket
    function forceCancelForReversal(address vintageToken, address seller, uint256 maxAmount)
        external
        whenOpen
        nonReentrant
        returns (uint256 returned)
    {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        OTCMarketStorage storage $ = _storage();
        uint256[] storage ids = $.sellerOrders[vintageToken][seller];
        uint256 total;
        for (uint256 i; i < ids.length; ++i) {
            Order storage o = $.orders[ids[i]];
            if (o.status != OrderStatus.OPEN && o.status != OrderStatus.FIAT_PENDING) continue;
            total += o.amount;
            o.amount = 0;
            _setStatus(ids[i], o, OrderStatus.FORCE_CANCELLED);
        }
        if (total > 0) IERC20(vintageToken).safeTransfer(seller, total);
        emit ForceCancelled(vintageToken, seller, total);
        returned = total < maxAmount ? total : maxAmount;
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IOTCMarket
    function getOrder(uint256 orderId) external view returns (Order memory) {
        return _order(orderId);
    }

    /// @inheritdoc IOTCMarket
    function getRfq(uint256 rfqId) external view returns (Rfq memory) {
        return _rfq(rfqId);
    }

    /// @inheritdoc IOTCMarket
    function orderCount() external view returns (uint256) {
        return _storage().orderCount;
    }

    /// @inheritdoc IOTCMarket
    function rfqCount() external view returns (uint256) {
        return _storage().rfqCount;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    function _create(OrderParams memory p, uint256 rfqId) private returns (uint256 orderId) {
        _requireTokenOwner(p.sellerTokenId);
        _consumeOperation(p.sellerTokenId);
        IRoleRegistry roles = _roleRegistry();
        if (!roles.hasRole(p.sellerTokenId, Roles.PROPONENT) && !roles.hasRole(p.sellerTokenId, Roles.BUYER)) {
            revert MissingRole(p.sellerTokenId, Roles.BUYER);
        }
        _requireVintageToken(p.vintageToken);
        if (p.amount == 0) revert ZeroAmount();
        if (p.settlement == Settlement.STABLECOIN) {
            if (!IReferenceRegistry(_module(ModuleKeys.REFERENCE_REGISTRY)).isAcceptedStablecoin(p.stablecoin)) {
                revert StablecoinNotAccepted(p.stablecoin);
            }
            if (p.pricePerToken == 0) revert ZeroPrice();
        } else if (p.stablecoin != address(0)) {
            revert InvalidSettlementTerms();
        }
        if (p.kind == OrderKind.MARKET) {
            if (p.counterpartyTokenId != 0) revert InvalidSettlementTerms();
        } else {
            if (p.counterpartyTokenId == 0) revert NoCounterparty();
            _participantNft().ownerOf(p.counterpartyTokenId); // reverts for a nonexistent counterparty
        }

        address seller = _msgSender();
        OTCMarketStorage storage $ = _storage();
        orderId = ++$.orderCount;
        $.orders[orderId] = Order({
            kind: p.kind,
            settlement: p.settlement,
            status: OrderStatus.OPEN,
            sellerTokenId: p.sellerTokenId,
            seller: seller,
            vintageToken: p.vintageToken,
            amount: p.amount,
            stablecoin: p.stablecoin,
            pricePerToken: p.pricePerToken,
            counterpartyTokenId: p.counterpartyTokenId,
            rfqId: rfqId,
            pendingBuyerTokenId: 0,
            pendingBuyer: address(0)
        });
        $.sellerOrders[p.vintageToken][seller].push(orderId);
        emit OrderCreated(
            orderId,
            p.kind,
            p.settlement,
            p.sellerTokenId,
            p.vintageToken,
            p.amount,
            p.stablecoin,
            p.pricePerToken,
            p.counterpartyTokenId,
            rfqId
        );
        emit OrderStatusChanged(orderId, OrderStatus.NONE, OrderStatus.OPEN);
        IERC20(p.vintageToken).safeTransferFrom(seller, address(this), p.amount);
    }

    function _closeRfq(uint256 rfqId) private {
        _storage().rfqs[rfqId].open = false;
        emit RfqClosedEvent(rfqId);
    }

    function _requireVintageToken(address token) private view {
        if (IIssuanceManager(_module(ModuleKeys.ISSUANCE_MANAGER)).vintageOfToken(token) == 0) {
            revert NotVintageToken(token);
        }
    }

    function _requireRole(uint256 tokenId, bytes32 role) private view {
        if (!_roleRegistry().hasRole(tokenId, role)) revert MissingRole(tokenId, role);
    }

    function _requireSeller(uint256 orderId, Order storage o) private view {
        if (_msgSender() != o.seller) revert NotSeller(orderId, _msgSender());
    }

    function _requireStatus(uint256 orderId, Order storage o, OrderStatus expected) private view {
        if (o.status != expected) revert InvalidOrderStatus(orderId, o.status);
    }

    function _setStatus(uint256 orderId, Order storage o, OrderStatus to) private {
        OrderStatus from = o.status;
        o.status = to;
        emit OrderStatusChanged(orderId, from, to);
    }

    function _order(uint256 orderId) private view returns (Order storage o) {
        o = _storage().orders[orderId];
        if (o.status == OrderStatus.NONE) revert OrderNotFound(orderId);
    }

    function _rfq(uint256 rfqId) private view returns (Rfq storage q) {
        q = _storage().rfqs[rfqId];
        if (q.buyer == address(0)) revert RfqNotFound(rfqId);
    }

    function _roleRegistry() private view returns (IRoleRegistry) {
        return IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY));
    }

    function _storage() private pure returns (OTCMarketStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

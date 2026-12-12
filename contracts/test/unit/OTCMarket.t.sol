// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {MarketBase} from "../utils/MarketBase.sol";
import {IOTCMarket} from "../../src/interfaces/IOTCMarket.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {Roles} from "../../src/libraries/Roles.sol";
import {TestStablecoin} from "../utils/TestStablecoin.sol";

contract OTCMarketTest is MarketBase {
    IOTCMarket.OrderKind internal constant MARKET = IOTCMarket.OrderKind.MARKET;
    IOTCMarket.OrderKind internal constant DIRECT = IOTCMarket.OrderKind.DIRECT;
    IOTCMarket.Settlement internal constant COIN = IOTCMarket.Settlement.STABLECOIN;
    IOTCMarket.Settlement internal constant FIAT = IOTCMarket.Settlement.FIAT;

    IVintageToken internal vt;
    uint256 internal vintageId;

    function setUp() public override {
        super.setUp();
        (, vintageId, vt) = _issuedVintage(1_000, 1_000); // 900 unlocked, 100 locked
    }

    function _oStatus(uint256 orderId) internal view returns (IOTCMarket.OrderStatus) {
        return otc.getOrder(orderId).status;
    }

    // ------------------------------------------------------------------
    // Market orders, stablecoin
    // ------------------------------------------------------------------

    function test_market_partialThenFull() public {
        uint256 orderId = _list(vt, _params(vt, MARKET, COIN, 100 * T));
        assertEq(vt.balanceOf(address(otc)), 100 * T);

        vm.prank(buyer);
        otc.fill(orderId, buyerToken, 40 * T);
        assertEq(vt.balanceOf(buyer), 40 * T);
        assertEq(usd.balanceOf(proponent), 480e6);
        assertEq(otc.getOrder(orderId).amount, 60 * T);
        assertEq(uint256(_oStatus(orderId)), uint256(IOTCMarket.OrderStatus.OPEN));

        vm.prank(buyer2);
        otc.fill(orderId, buyer2Token, 60 * T);
        assertEq(uint256(_oStatus(orderId)), uint256(IOTCMarket.OrderStatus.FILLED));
        assertEq(usd.balanceOf(proponent), 1_200e6);
        assertEq(vt.balanceOf(address(otc)), 0);
    }

    function test_market_costRoundsUp() public {
        uint256 orderId = _list(vt, _params(vt, MARKET, COIN, 100 * T));
        vm.prank(buyer);
        otc.fill(orderId, buyerToken, 1); // 1 wei of vt: 12e6 * 1 / 1e18 -> ceil = 1
        assertEq(usd.balanceOf(proponent), 1);
    }

    function test_fill_checks() public {
        uint256 orderId = _list(vt, _params(vt, MARKET, COIN, 100 * T));
        vm.prank(buyer);
        vm.expectRevert(IOTCMarket.ZeroAmount.selector);
        otc.fill(orderId, buyerToken, 0);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.AmountExceedsOrder.selector, 101 * T, 100 * T));
        otc.fill(orderId, buyerToken, 101 * T);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotTokenOwner.selector, buyer2Token, buyer));
        otc.fill(orderId, buyer2Token, T);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.MissingRole.selector, proponentToken, Roles.BUYER));
        otc.fill(orderId, proponentToken, T);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.OrderNotFound.selector, 99));
        otc.fill(99, buyerToken, T);
    }

    // ------------------------------------------------------------------
    // Direct orders
    // ------------------------------------------------------------------

    function test_direct_onlyCounterparty_fullAmount() public {
        uint256 orderId = _list(vt, _params(vt, DIRECT, COIN, 50 * T));
        vm.prank(buyer2);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.NotCounterparty.selector, orderId, buyer2Token));
        otc.fill(orderId, buyer2Token, 50 * T);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.FullFillRequired.selector, 10 * T, 50 * T));
        otc.fill(orderId, buyerToken, 10 * T);
        vm.prank(buyer);
        otc.fill(orderId, buyerToken, 50 * T);
        assertEq(vt.balanceOf(buyer), 50 * T);
    }

    // ------------------------------------------------------------------
    // Fiat settlement
    // ------------------------------------------------------------------

    function test_fiat_reserveRejectConfirm() public {
        uint256 orderId = _list(vt, _params(vt, MARKET, FIAT, 30 * T));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.FullFillRequired.selector, 10 * T, 30 * T));
        otc.fill(orderId, buyerToken, 10 * T);

        vm.prank(buyer);
        otc.fill(orderId, buyerToken, 30 * T);
        assertEq(uint256(_oStatus(orderId)), uint256(IOTCMarket.OrderStatus.FIAT_PENDING));
        assertEq(otc.getOrder(orderId).pendingBuyer, buyer);

        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(IOTCMarket.InvalidOrderStatus.selector, orderId, IOTCMarket.OrderStatus.FIAT_PENDING)
        );
        otc.cancel(orderId);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.NotSeller.selector, orderId, buyer));
        otc.confirmFiatSettlement(orderId);

        vm.prank(proponent);
        otc.rejectFiatSettlement(orderId);
        assertEq(uint256(_oStatus(orderId)), uint256(IOTCMarket.OrderStatus.OPEN));

        vm.prank(buyer2);
        otc.fill(orderId, buyer2Token, 30 * T);
        vm.prank(proponent);
        otc.confirmFiatSettlement(orderId);
        assertEq(vt.balanceOf(buyer2), 30 * T);
        assertEq(usd.balanceOf(proponent), 0);
        assertEq(uint256(_oStatus(orderId)), uint256(IOTCMarket.OrderStatus.FILLED));
    }

    /// @dev Exhaustive status x action matrix for a fiat market order.
    function test_matrix_fiatOrder() public {
        for (uint256 si = 1; si <= uint256(IOTCMarket.OrderStatus.FORCE_CANCELLED); ++si) {
            for (uint256 ai; ai < 4; ++ai) {
                uint256 snap = vm.snapshotState();
                _fiatCell(IOTCMarket.OrderStatus(si), ai);
                vm.revertToState(snap);
            }
        }
    }

    function _fiatCell(IOTCMarket.OrderStatus s, uint256 action) internal {
        uint256 orderId = _list(vt, _params(vt, MARKET, FIAT, 10 * T));
        if (s == IOTCMarket.OrderStatus.FIAT_PENDING || s == IOTCMarket.OrderStatus.FILLED) {
            vm.prank(buyer);
            otc.fill(orderId, buyerToken, 10 * T);
            if (s == IOTCMarket.OrderStatus.FILLED) {
                vm.prank(proponent);
                otc.confirmFiatSettlement(orderId);
            }
        } else if (s == IOTCMarket.OrderStatus.CANCELLED) {
            vm.prank(proponent);
            otc.cancel(orderId);
        } else if (s == IOTCMarket.OrderStatus.FORCE_CANCELLED) {
            vm.prank(address(issuance));
            otc.forceCancelForReversal(address(vt), proponent, 0);
        }
        assertEq(uint256(_oStatus(orderId)), uint256(s));

        bytes memory data;
        address actor = proponent;
        bool allowed;
        IOTCMarket.OrderStatus to;
        if (action == 0) {
            data = abi.encodeCall(IOTCMarket.cancel, (orderId));
            (allowed, to) = (s == IOTCMarket.OrderStatus.OPEN, IOTCMarket.OrderStatus.CANCELLED);
        } else if (action == 1) {
            actor = buyer;
            data = abi.encodeCall(IOTCMarket.fill, (orderId, buyerToken, 10 * T));
            (allowed, to) = (s == IOTCMarket.OrderStatus.OPEN, IOTCMarket.OrderStatus.FIAT_PENDING);
        } else if (action == 2) {
            data = abi.encodeCall(IOTCMarket.confirmFiatSettlement, (orderId));
            (allowed, to) = (s == IOTCMarket.OrderStatus.FIAT_PENDING, IOTCMarket.OrderStatus.FILLED);
        } else {
            data = abi.encodeCall(IOTCMarket.rejectFiatSettlement, (orderId));
            (allowed, to) = (s == IOTCMarket.OrderStatus.FIAT_PENDING, IOTCMarket.OrderStatus.OPEN);
        }
        vm.prank(actor);
        (bool ok, bytes memory ret) = address(otc).call(data);
        string memory cell = string.concat("s=", vm.toString(uint256(s)), " a=", vm.toString(action));
        assertEq(ok, allowed, cell);
        if (ok) assertEq(uint256(_oStatus(orderId)), uint256(to), cell);
        else assertEq(bytes4(ret), IOTCMarket.InvalidOrderStatus.selector, cell);
    }

    // ------------------------------------------------------------------
    // RFQ
    // ------------------------------------------------------------------

    function test_rfq_flow() public {
        vm.prank(buyer);
        uint256 rfqId = otc.createRfq(buyerToken, address(0), 100 * T, HASH);

        vm.startPrank(proponent);
        vt.approve(address(otc), 200 * T);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.AmountExceedsOrder.selector, 101 * T, 100 * T));
        otc.quoteRfq(rfqId, proponentToken, address(vt), 101 * T, COIN, address(usd), PRICE);
        uint256 q1 = otc.quoteRfq(rfqId, proponentToken, address(vt), 100 * T, COIN, address(usd), PRICE);
        uint256 q2 = otc.quoteRfq(rfqId, proponentToken, address(vt), 80 * T, COIN, address(usd), PRICE - 1);
        vm.stopPrank();
        assertEq(otc.getOrder(q1).counterpartyTokenId, buyerToken);
        assertEq(otc.getOrder(q1).rfqId, rfqId);

        vm.prank(buyer2);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.NotCounterparty.selector, q2, buyer2Token));
        otc.fill(q2, buyer2Token, 80 * T);

        vm.prank(buyer);
        otc.fill(q2, buyerToken, 80 * T);
        assertFalse(otc.getRfq(rfqId).open);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.RfqClosed.selector, rfqId));
        otc.fill(q1, buyerToken, 100 * T);

        vm.prank(proponent);
        otc.cancel(q1);
        assertEq(vt.unlockedBalanceOf(proponent), 820 * T);
    }

    function test_rfq_checks() public {
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.MissingRole.selector, proponentToken, Roles.BUYER));
        otc.createRfq(proponentToken, address(0), T, HASH);
        vm.startPrank(buyer);
        vm.expectRevert(IOTCMarket.ZeroAmount.selector);
        otc.createRfq(buyerToken, address(0), 0, HASH);
        vm.expectRevert(IOTCMarket.EmptyHash.selector);
        otc.createRfq(buyerToken, address(0), T, bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.NotVintageToken.selector, address(usd)));
        otc.createRfq(buyerToken, address(usd), T, HASH);
        uint256 rfqId = otc.createRfq(buyerToken, address(vt), T, HASH);
        vm.stopPrank();

        (,, IVintageToken other) = _issuedVintage(10, 0);
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(IOTCMarket.RfqTokenMismatch.selector, rfqId, address(vt), address(other))
        );
        otc.quoteRfq(rfqId, proponentToken, address(other), T, COIN, address(usd), PRICE);

        vm.prank(buyer2);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.NotRfqBuyer.selector, rfqId, buyer2));
        otc.closeRfq(rfqId);
        vm.prank(buyer);
        otc.closeRfq(rfqId);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.RfqClosed.selector, rfqId));
        otc.quoteRfq(rfqId, proponentToken, address(vt), T, COIN, address(usd), PRICE);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.RfqNotFound.selector, 9));
        otc.getRfq(9);
    }

    // ------------------------------------------------------------------
    // Order creation checks
    // ------------------------------------------------------------------

    function test_create_checks() public {
        IOTCMarket.OrderParams memory p = _params(vt, MARKET, COIN, 10 * T);
        TestStablecoin bad = new TestStablecoin();
        vm.startPrank(proponent);
        vt.approve(address(otc), type(uint256).max);

        p.amount = 0;
        vm.expectRevert(IOTCMarket.ZeroAmount.selector);
        otc.createOrder(p);
        p.amount = 10 * T;

        p.pricePerToken = 0;
        vm.expectRevert(IOTCMarket.ZeroPrice.selector);
        otc.createOrder(p);
        p.pricePerToken = PRICE;

        p.stablecoin = address(bad);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.StablecoinNotAccepted.selector, address(bad)));
        otc.createOrder(p);
        p.stablecoin = address(usd);

        p.settlement = FIAT;
        vm.expectRevert(IOTCMarket.InvalidSettlementTerms.selector);
        otc.createOrder(p);
        p.settlement = COIN;

        p.counterpartyTokenId = buyerToken;
        vm.expectRevert(IOTCMarket.InvalidSettlementTerms.selector);
        otc.createOrder(p);

        p.kind = DIRECT;
        p.counterpartyTokenId = 0;
        vm.expectRevert(IOTCMarket.NoCounterparty.selector);
        otc.createOrder(p);
        p.counterpartyTokenId = 777;
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 777));
        otc.createOrder(p);

        p.kind = IOTCMarket.OrderKind.RFQ;
        vm.expectRevert(IOTCMarket.InvalidKind.selector);
        otc.createOrder(p);

        p.kind = MARKET;
        p.counterpartyTokenId = 0;
        p.vintageToken = address(usd);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.NotVintageToken.selector, address(usd)));
        otc.createOrder(p);
        p.vintageToken = address(vt);

        p.amount = 901 * T; // 900 unlocked, buffer locked
        vm.expectRevert(
            abi.encodeWithSelector(IVintageToken.InsufficientUnlockedBalance.selector, proponent, 900 * T, 901 * T)
        );
        otc.createOrder(p);
        vm.stopPrank();

        p.amount = T;
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotTokenOwner.selector, proponentToken, stranger));
        otc.createOrder(p);
    }

    function test_resaleByBuyer() public {
        uint256 orderId = _list(vt, _params(vt, MARKET, COIN, 10 * T));
        vm.prank(buyer);
        otc.fill(orderId, buyerToken, 10 * T);
        IOTCMarket.OrderParams memory p = _params(vt, MARKET, COIN, 10 * T);
        p.sellerTokenId = buyerToken;
        vm.startPrank(buyer);
        vt.approve(address(otc), 10 * T);
        uint256 resale = otc.createOrder(p);
        vm.stopPrank();
        vm.prank(buyer2);
        otc.fill(resale, buyer2Token, 10 * T);
        assertEq(vt.balanceOf(buyer2), 10 * T);
    }

    function test_cancel_onlySeller() public {
        uint256 orderId = _list(vt, _params(vt, MARKET, COIN, 10 * T));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IOTCMarket.NotSeller.selector, orderId, buyer));
        otc.cancel(orderId);
        vm.prank(proponent);
        otc.cancel(orderId);
        assertEq(vt.unlockedBalanceOf(proponent), 900 * T);
    }

    function test_createWithPermit() public {
        IOTCMarket.OrderParams memory p = _params(vt, MARKET, COIN, 10 * T);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                proponent,
                address(otc),
                10 * T,
                vt.nonces(proponent),
                deadline
            )
        );
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(proponentPk, keccak256(abi.encodePacked("\x19\x01", vt.DOMAIN_SEPARATOR(), structHash)));
        vm.prank(proponent);
        uint256 orderId = otc.createOrderWithPermit(p, deadline, v, r, s);
        assertEq(otc.getOrder(orderId).amount, 10 * T);
    }

    function test_forceCancel_onlyIssuanceManager() public {
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, admin));
        otc.forceCancelForReversal(address(vt), proponent, 1);
    }

    function test_forceCancel_returnsAllEscrow_reportsCapped() public {
        uint256 a = _list(vt, _params(vt, MARKET, COIN, 30 * T));
        uint256 b = _list(vt, _params(vt, MARKET, FIAT, 20 * T));
        vm.prank(buyer);
        otc.fill(b, buyerToken, 20 * T);
        uint256 c = _list(vt, _params(vt, MARKET, COIN, 5 * T));
        vm.prank(proponent);
        otc.cancel(c);

        vm.prank(address(issuance));
        uint256 returned = otc.forceCancelForReversal(address(vt), proponent, 40 * T);
        assertEq(returned, 40 * T);
        assertEq(vt.unlockedBalanceOf(proponent), 900 * T);
        assertEq(uint256(_oStatus(a)), uint256(IOTCMarket.OrderStatus.FORCE_CANCELLED));
        assertEq(uint256(_oStatus(b)), uint256(IOTCMarket.OrderStatus.FORCE_CANCELLED));
        assertEq(uint256(_oStatus(c)), uint256(IOTCMarket.OrderStatus.CANCELLED));
    }
}

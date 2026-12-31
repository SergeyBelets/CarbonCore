// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IssuanceBase} from "./IssuanceBase.sol";
import {RetirementRegistry} from "../../src/retirement/RetirementRegistry.sol";
import {OTCMarket} from "../../src/market/OTCMarket.sol";
import {SponsorshipPolicy} from "../../src/metatx/SponsorshipPolicy.sol";
import {IOTCMarket} from "../../src/interfaces/IOTCMarket.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";
import {Roles} from "../../src/libraries/Roles.sol";

/// @dev Full module set: every module is the real contract.
abstract contract MarketBase is IssuanceBase {
    uint256 internal constant PRICE = 12e6; // 12 tUSD per token
    RetirementRegistry internal retirements;
    OTCMarket internal otc;
    SponsorshipPolicy internal sponsorship;
    uint256 internal buyerToken;
    address internal buyer2 = makeAddr("buyer2");
    uint256 internal buyer2Token;

    function _stubRetirement() internal pure override returns (bool) {
        return false;
    }

    function setUp() public virtual override {
        super.setUp();
        retirements = new RetirementRegistry(IAddressBook(address(book)), address(forwarder));
        otc = new OTCMarket(IAddressBook(address(book)), address(forwarder));
        sponsorship = new SponsorshipPolicy(IAddressBook(address(book)), address(forwarder));
        vm.startPrank(admin);
        book.setModule(ModuleKeys.RETIREMENT_REGISTRY, address(retirements));
        book.setModule(ModuleKeys.OTC_MARKET, address(otc));
        book.setModule(ModuleKeys.SPONSORSHIP_POLICY, address(sponsorship));
        vm.stopPrank();
        retirement = address(retirements);

        buyerToken = _profile(buyer);
        _grantRole(buyerToken, Roles.BUYER);
        buyer2Token = _profile(buyer2);
        _grantRole(buyer2Token, Roles.BUYER);
        usd.mint(buyer, 1_000_000e6);
        usd.mint(buyer2, 1_000_000e6);
        vm.prank(buyer);
        usd.approve(address(otc), type(uint256).max);
        vm.prank(buyer2);
        usd.approve(address(otc), type(uint256).max);
    }

    function _params(IVintageToken token, IOTCMarket.OrderKind kind, IOTCMarket.Settlement settlement, uint256 amount)
        internal
        view
        returns (IOTCMarket.OrderParams memory p)
    {
        p = IOTCMarket.OrderParams({
            sellerTokenId: proponentToken,
            kind: kind,
            settlement: settlement,
            vintageToken: address(token),
            amount: amount,
            stablecoin: settlement == IOTCMarket.Settlement.STABLECOIN ? address(usd) : address(0),
            pricePerToken: PRICE,
            counterpartyTokenId: kind == IOTCMarket.OrderKind.MARKET ? 0 : buyerToken
        });
    }

    function _list(IVintageToken token, IOTCMarket.OrderParams memory p) internal returns (uint256 orderId) {
        vm.startPrank(proponent);
        token.approve(address(otc), p.amount);
        orderId = otc.createOrder(p);
        vm.stopPrank();
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {MarketBase} from "../utils/MarketBase.sol";
import {IOTCMarket} from "../../src/interfaces/IOTCMarket.sol";
import {IIssuanceManager} from "../../src/interfaces/IIssuanceManager.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice Real modules end to end: issuance -> OTC -> ex-post shortfall with OTC escrow -> retirement.
contract FullLifecycleTest is MarketBase {
    function test_shortfallReachesOtcEscrow_thenRetire() public {
        (uint256 id, uint256 vintageId, IVintageToken vt) = _issuedVintage(1_000, 1_000); // 900 free, 100 buffer

        // 300 sold to the buyer, 600 listed in OTC escrow
        uint256 sold = _list(vt, _params(vt, IOTCMarket.OrderKind.MARKET, IOTCMarket.Settlement.STABLECOIN, 300 * T));
        vm.prank(buyer);
        otc.fill(sold, buyerToken, 300 * T);
        uint256 listed = _list(vt, _params(vt, IOTCMarket.OrderKind.MARKET, IOTCMarket.Settlement.STABLECOIN, 600 * T));
        assertEq(vt.unlockedBalanceOf(proponent), 0);

        // actual 650 t: shortfall 350 t = 100 buffer + 0 free + 250 from escrow
        _verify(vintageId, 650);
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(id, vintageId, 350 * T, 100 * T, 0, 250 * T, 0, HASH);
        issuance.settleShortfall(vintageId);

        assertEq(uint256(otc.getOrder(listed).status), uint256(IOTCMarket.OrderStatus.FORCE_CANCELLED));
        assertEq(vt.balanceOf(proponent), 350 * T, "rest of escrow returned unlocked");
        assertEq(vt.balanceOf(buyer), 300 * T, "sold tokens untouched");
        assertEq(vt.totalSupply(), 650 * T);
        assertEq(uint256(vintages.statusOf(vintageId)), uint256(IVintageRegistry.VintageStatus.VERIFIED));

        vm.prank(buyer);
        retirements.retire(buyerToken, address(vt), 300 * T, "Acme Ltd", HASH);
        assertEq(vt.totalSupply(), 350 * T);
    }

    /// @dev Decision A: an unrecoverable shortfall is published and the vintage still becomes VERIFIED.
    function test_unrecoveredShortfall_publishedAndVerified() public {
        (uint256 id, uint256 vintageId, IVintageToken vt) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        vt.transfer(buyer, 900 * T);
        _verify(vintageId, 500); // shortfall 500: buffer 100, owner 0, escrow 0 -> 400 unrecovered
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(id, vintageId, 500 * T, 100 * T, 0, 0, 400 * T, HASH);
        issuance.settleShortfall(vintageId);
        assertTrue(vintages.isRetirable(vintageId));
        vm.prank(buyer);
        retirements.retire(buyerToken, address(vt), 900 * T, "Acme Ltd", HASH);
    }

    function test_vvbReversalReachesEscrow() public {
        (uint256 id,, IVintageToken vt) = _issuedVintage(100, 1_000);
        _list(vt, _params(vt, IOTCMarket.OrderKind.MARKET, IOTCMarket.Settlement.FIAT, 90 * T));
        vm.prank(vvb);
        issuance.reverse(id, 50, HASH);
        assertEq(vt.balanceOf(proponent), 50 * T);
        assertEq(vt.balanceOf(address(otc)), 0);
    }

    function test_supplyAccounting() public {
        (, uint256 vintageId, IVintageToken vt) = _issuedVintage(1_000, 2_000);
        vm.prank(proponent);
        vt.transfer(buyer, 500 * T);
        _verify(vintageId, 900);
        issuance.settleShortfall(vintageId);
        vm.prank(buyer);
        retirements.retire(buyerToken, address(vt), 200 * T, "Acme Ltd", HASH);
        // issued - reversed - retired
        assertEq(vt.totalSupply(), 1_000 * T - 100 * T - 200 * T);
        assertEq(retirements.retiredAmount(vintageId), 200 * T);
    }
}

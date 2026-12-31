// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {MarketBase} from "../utils/MarketBase.sol";
import {IOTCMarket} from "../../src/interfaces/IOTCMarket.sol";
import {IIssuanceManager} from "../../src/interfaces/IIssuanceManager.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice Real modules end to end: issuance -> OTC -> shortfall with OTC escrow -> retirement.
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

    /// @dev Audit finding Z16 (S15): sold 900 t, actual 500 t. The uncovered series cannot be retired.
    function test_unrecoveredShortfall_blocksRetirementUntilCovered() public {
        (uint256 id, uint256 vintageId, IVintageToken vt) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        vt.transfer(buyer, 900 * T);
        _verify(vintageId, 500); // shortfall 500: buffer 100, owner 0, escrow 0 -> 400 unrecovered
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(id, vintageId, 500 * T, 100 * T, 0, 0, 400 * T, HASH);
        issuance.settleShortfall(vintageId);
        assertEq(uint256(vintages.statusOf(vintageId)), uint256(IVintageRegistry.VintageStatus.SHORTFALL));
        assertEq(vintages.getVintage(vintageId).shortfallTonnes, 400);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, vintageId));
        retirements.retire(buyerToken, address(vt), 1, "Acme Ltd", HASH);

        // nobody can repeat the burn without a new VVB decision
        vm.prank(buyer);
        vt.transfer(proponent, 400 * T);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.ShortfallAlreadyProcessed.selector, vintageId));
        issuance.settleShortfall(vintageId);
        assertEq(vt.balanceOf(proponent), 400 * T);

        // the owner bought back 400 t; the VVB reopens the settlement
        vm.prank(vvb);
        vintages.correctVolume(vintageId, 500, HASH);
        issuance.settleShortfall(vintageId);
        assertEq(uint256(vintages.statusOf(vintageId)), uint256(IVintageRegistry.VintageStatus.VERIFIED));
        vm.prank(buyer);
        retirements.retire(buyerToken, address(vt), 500 * T, "Acme Ltd", HASH);
        assertEq(vt.totalSupply() + retirements.retiredAmount(vintageId), 500 * T);
    }

    /// @dev Audit S14: 540 t retired before the volume was lowered to 500 t. The gap stays visible.
    function test_correctionAfterRetirement_countsRetiredTokens() public {
        (, uint256 vintageId, IVintageToken vt) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        vt.transfer(buyer, 900 * T);
        vm.prank(buyer);
        retirements.retire(buyerToken, address(vt), 540 * T, "Acme Ltd", HASH);
        vm.prank(vvb);
        vintages.correctVolume(vintageId, 500, HASH);
        assertEq(vintages.getVintage(vintageId).shortfallTonnes, 500); // 460 circulating + 540 retired - 500
        vm.prank(buyer);
        vt.transfer(proponent, 360 * T);
        issuance.settleShortfall(vintageId); // buffer 100 + bought back 360
        assertEq(vt.totalSupply(), 0);
        assertEq(vintages.getVintage(vintageId).shortfallTonnes, 40);
        assertFalse(vintages.isRetirable(vintageId));
    }

    /// @dev Audit S12: a second series of the territory cannot cover the first one.
    function test_otherSeriesDoesNotCoverShortfall() public {
        (uint256 id, uint256 v1, IVintageToken t1) = _issuedVintage(1_000, 1_000);
        uint256 v2 =
            _authorized(id, vintages.getVintage(v1).periodEnd, 1_000, 1_000, ITerritoryRegistry.Article6Mode.NONE);
        _issue(v2);
        vm.prank(proponent);
        t1.transfer(buyer, 900 * T);
        vm.prank(vvb);
        vintages.correctVolume(v1, 500, HASH);
        issuance.settleShortfall(v1); // 100 from v1, 400 from v2
        assertEq(uint256(vintages.statusOf(v1)), uint256(IVintageRegistry.VintageStatus.SHORTFALL));
        assertEq(vintages.getVintage(v1).shortfallTonnes, 400);
        assertTrue(vintages.isRetirable(v2));
    }

    /// @dev One minimal unit above the confirmed volume is a shortfall (audit D01).
    function test_shortfallOfOneMinimalUnit() public {
        (, uint256 vintageId, IVintageToken vt) = _issuedVintage(10, 0);
        vm.prank(proponent);
        vt.transfer(buyer, 5 * T);
        vm.prank(buyer);
        retirements.retire(buyerToken, address(vt), 1, "Acme Ltd", HASH);
        vm.prank(vvb);
        vintages.correctVolume(vintageId, 9, HASH);
        assertEq(vintages.getVintage(vintageId).shortfallTonnes, 1);
        issuance.settleShortfall(vintageId);
        assertEq(vt.totalSupply() + retirements.retiredAmount(vintageId), 9 * T);
        assertTrue(vintages.isRetirable(vintageId));
    }

    /// @dev Calendar 2026, territory validated on 30 December 2026, issued on 31 December 2026.
    function test_year2026_issuedBeforeYearEnd() public {
        uint64 jan1 = 1_767_225_600; // 2026-01-01
        uint64 dec30 = 1_798_588_800; // 2026-12-30
        vm.warp(uint256(dec30) + 12 hours);
        uint256 id = _validatedFor(ITerritoryRegistry.Article6Mode.NONE);
        vm.prank(vvb);
        vintages.setCreditingStart(id, jan1, HASH);
        vm.warp(uint256(dec30) + 36 hours);
        uint256 vintageId = _submit(id, jan1);
        vm.startPrank(vvb);
        vintages.startVerification(vintageId);
        vintages.authorize(vintageId, 1_000, 1_000, dec30 + 1 days);
        vm.stopPrank();
        IVintageToken vt = _issue(vintageId);
        assertLt(block.timestamp, 1_798_761_600);
        assertEq(vt.metadata().periodStart, jan1);
        assertEq(vt.metadata().periodEnd, 1_798_761_600); // 2027-01-01
        vm.prank(proponent);
        vt.transfer(buyer, 900 * T);
        vm.prank(buyer);
        retirements.retire(buyerToken, address(vt), 900 * T, "Acme Ltd", HASH);

        // the rest of 2026 cannot be issued again
        vm.warp(1_798_761_600);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodOverlaps.selector, id, vintageId));
        vintages.submitReport(id, dec30 + 1 days, HASH, URI);
        vm.warp(1_798_761_601);
        _submit(id, 1_798_761_600); // 2027 is free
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

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {MarketBase} from "../utils/MarketBase.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {Vm} from "forge-std/Vm.sol";
import {IOTCMarket} from "../../src/interfaces/IOTCMarket.sol";
import {IRetirementRegistry} from "../../src/interfaces/IRetirementRegistry.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {IIssuanceManager} from "../../src/interfaces/IIssuanceManager.sol";
import {Roles} from "../../src/libraries/Roles.sol";

/// Regression accounting only. Isolated test accounts, no fork, external funds or deployment.
/// The vintage registry requires an initial VVB confirmation and allows a second confirmation or a correction.
/// Negative checks stop at the first prohibited retirement. Timing variants are separate.
/// Only the fixture accounts approve and accept their own orders, at the agreed test prices.
contract CoverageAccountingTest is MarketBase {
    uint256 private territory;
    uint256 private series;
    IVintageToken private asset;
    uint256 private cashA;
    uint256 private cashB;
    uint256 private projectStart;

    function setUp() public override {
        super.setUp();
        (territory, series, asset) = _issuedVintage(1000, 1000);
        cashA = usd.balanceOf(buyer);
        cashB = usd.balanceOf(buyer2);
        projectStart = usd.balanceOf(proponent);
        uint256 id =
            _list(asset, _params(asset, IOTCMarket.OrderKind.MARKET, IOTCMarket.Settlement.STABLECOIN, 900 * T));
        vm.prank(buyer);
        otc.fill(id, buyerToken, 540 * T);
        vm.prank(buyer2);
        otc.fill(id, buyer2Token, 360 * T);
        assertEq(uint256(otc.getOrder(id).status), uint256(IOTCMarket.OrderStatus.FILLED));
        assertEq(usd.balanceOf(proponent), projectStart + 10800e6);
        assertEq(usd.balanceOf(buyer), cashA - 6480e6);
        assertEq(usd.balanceOf(buyer2), cashB - 4320e6);
        assertEq(usd.balanceOf(address(otc)), 0);
        assertEq(asset.balanceOf(buyer), 540 * T);
        assertEq(asset.balanceOf(buyer2), 360 * T);
        assertEq(asset.lockedBalance(), 100 * T);
    }

    function _sale(bool fromA, bool toProject, uint256 tonnes, uint256 price) private {
        IOTCMarket.OrderParams memory p =
            _params(asset, IOTCMarket.OrderKind.DIRECT, IOTCMarket.Settlement.STABLECOIN, tonnes * T);
        p.sellerTokenId = fromA ? buyerToken : buyer2Token;
        p.counterpartyTokenId = toProject ? proponentToken : buyer2Token;
        p.pricePerToken = price;
        vm.startPrank(fromA ? buyer : buyer2);
        asset.approve(address(otc), p.amount);
        uint256 order = otc.createOrder(p);
        vm.stopPrank();
        vm.prank(toProject ? proponent : buyer2);
        otc.fill(order, p.counterpartyTokenId, p.amount);
        assertEq(uint256(otc.getOrder(order).status), uint256(IOTCMarket.OrderStatus.FILLED));
    }

    function _repurchase(uint256 a, uint256 b) private {
        _grantRole(proponentToken, Roles.BUYER);
        vm.prank(proponent);
        usd.approve(address(otc), (a + b) * PRICE);
        if (a > 0) _sale(true, true, a, PRICE);
        if (b > 0) _sale(false, true, b, PRICE);
        assertEq(usd.allowance(proponent, address(otc)), 0);
        assertEq(usd.balanceOf(proponent) - projectStart, (900 - a - b) * PRICE);
        assertEq(asset.unlockedBalanceOf(proponent), (a + b) * T);
        emit log_named_uint("buyback_tusd", (a + b) * PRICE / 1e6);
    }

    function _confirm() private {
        uint256 end = vintages.getVintage(series).periodEnd;
        if (block.timestamp < end) vm.warp(end);
        vm.prank(proponent);
        vintages.submitMonitoringReport(series, HASH, URI);
        vm.prank(vvb);
        vintages.verifyMonitoring(series, 500);
        assertEq(vintages.getVintage(series).actualTonnes, 500);
        assertEq(vintages.getVintage(series).shortfallTonnes, 500);
        assertFalse(vintages.isRetirable(series));
    }

    function _settle(uint256 own) private {
        vm.recordLogs();
        issuance.settleShortfall(series);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 matched;
        for (uint256 i; i < logs.length; ++i) {
            Vm.Log memory r = logs[i];
            if (
                r.emitter != address(issuance) || r.topics.length == 0
                    || r.topics[0] != IIssuanceManager.Reversal.selector
            ) continue;
            assertEq(uint256(r.topics[1]), territory);
            assertEq(uint256(r.topics[2]), series);
            assertEq(r.data, abi.encode(500 * T, 100 * T, own * T, uint256(0), (400 - own) * T, HASH));
            (uint256 gross, uint256 reserve, uint256 owner,, uint256 open,) =
                abi.decode(r.data, (uint256, uint256, uint256, uint256, uint256, bytes32));
            emit log_named_uint("shortfall_t", gross / T);
            emit log_named_uint("buffer_burned_t", reserve / T);
            emit log_named_uint("owner_burned_t", owner / T);
            emit log_named_uint("event_unrecovered_t", open / T);
            ++matched;
        }
        assertEq(matched, 1);
        assertEq(asset.totalSupply(), (900 - own) * T);
        assertEq(asset.lockedBalance(), 0);
        assertEq(vintages.isRetirable(series), own == 400);
        if (own < 400) assertEq(vintages.getVintage(series).shortfallTonnes, 400 - own);
        emit log_named_uint("firstGap", 400 - own);
    }

    function _record(uint256 a, uint256 b, uint256 project, uint256 retired) private {
        assertEq(asset.balanceOf(buyer), a * T);
        assertEq(asset.balanceOf(buyer2), b * T);
        assertEq(asset.balanceOf(proponent), project * T);
        assertEq(asset.balanceOf(address(otc)), 0);
        assertEq(asset.totalSupply(), (a + b + project) * T);
        assertEq(retirements.retiredAmount(series), retired * T);
        assertEq(usd.balanceOf(buyer) + usd.balanceOf(buyer2) + usd.balanceOf(proponent), cashA + cashB + projectStart);
        assertEq(usd.balanceOf(address(otc)), 0);
        _measure();
        emit log_named_uint("holder_a_t", asset.balanceOf(buyer) / T);
        emit log_named_uint("holder_b_t", asset.balanceOf(buyer2) / T);
        emit log_named_uint("project_tokens_t", asset.balanceOf(proponent) / T);
        emit log_named_uint("supply_t", asset.totalSupply() / T);
        emit log_named_uint("retired_t", retirements.retiredAmount(series) / T);
        emit log_named_uint("project_receipts_tusd", (usd.balanceOf(proponent) - projectStart) / 1e6);
        emit log_named_uint("a_net_spent_tusd", (cashA - usd.balanceOf(buyer)) / 1e6);
        emit log_named_uint("b_net_spent_tusd", (cashB - usd.balanceOf(buyer2)) / 1e6);
    }

    function _retire(bool personA, uint256 tonnes) private {
        vm.prank(personA ? buyer : buyer2);
        uint256 id = retirements.retire(
            personA ? buyerToken : buyer2Token, address(asset), tonnes * T, personA ? "A Ltd" : "B Ltd", HASH
        );
        IRetirementRegistry.Retirement memory rec = retirements.getRetirement(id);
        assertEq(rec.amount, tonnes * T);
        assertEq(rec.vintageId, series);
        assertEq(rec.holder, personA ? buyer : buyer2);
    }

    function test_S01_paidHoldings() public {
        _confirm();
        _settle(0);
        _record(540, 360, 0, 0);
    }

    function test_S02_fullRepurchaseBeforeSettlement() public {
        _confirm();
        _repurchase(240, 160);
        _settle(400);
        _record(300, 200, 0, 0);
        assertEq(cashA - usd.balanceOf(buyer), 3600e6);
        assertEq(cashB - usd.balanceOf(buyer2), 2400e6);
    }

    function test_S03_partialRepurchaseBeforeSettlement() public {
        _confirm();
        _repurchase(108, 72);
        _settle(180);
        _record(432, 288, 0, 0);
    }

    function test_S04_fullRepurchaseAfterSettlement() public {
        _confirm();
        _settle(0);
        _repurchase(240, 160);
        _record(300, 200, 400, 0);
        assertEq(vintages.getVintage(series).shortfallTonnes, 400);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.ShortfallAlreadyProcessed.selector, series));
        issuance.settleShortfall(series);
        assertEq(asset.totalSupply(), 900 * T);
    }

    function test_S05_secondarySaleAndRepurchase() public {
        _sale(true, false, 180, 15e6);
        assertEq(asset.balanceOf(buyer), 360 * T);
        assertEq(asset.balanceOf(buyer2), 540 * T);
        assertEq(usd.balanceOf(proponent), projectStart + 10800e6);
        assertEq(cashA - usd.balanceOf(buyer), 3780e6);
        assertEq(cashB - usd.balanceOf(buyer2), 7020e6);
        _confirm();
        _repurchase(160, 240);
        _settle(400);
        _record(200, 300, 0, 0);
        assertEq(cashA - usd.balanceOf(buyer), 1860e6);
        assertEq(cashB - usd.balanceOf(buyer2), 4140e6);
    }

    function test_S06_prearrangedRepurchaseBeforeMonitoring() public {
        _repurchase(240, 160);
        _confirm();
        _settle(400);
        _record(300, 200, 0, 0);
    }

    function test_S07_confirmedRetirementsAfterRepurchase() public {
        _confirm();
        _repurchase(240, 160);
        _settle(400);
        _retire(true, 300);
        _retire(false, 200);
        _record(0, 0, 0, 500);
        assertEq(retirements.retirementCount(), 2);
    }

    function test_S08_priorRetirementAndCashRepurchaseOnly() public {
        _confirm();
        _settle(0);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, series));
        retirements.retire(buyerToken, address(asset), 180 * T, "A Ltd", HASH);
        assertEq(retirements.retirementCount(), 0);
        emit log_named_uint("blocked", 1);
        _record(540, 360, 0, 0);
    }

    // An independent VVB decision is a separate, territory-wide record. Whether such a
    // decision is permitted for a particular case must be settled by the governing rules.
    function _territoryDecision(uint256 reserve, uint256 owner) private {
        bytes32 reason = keccak256(abi.encode("Independent fixture decision", territory, series, reserve, owner));
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(territory, 0, (reserve + owner) * T, reserve * T, owner * T, 0, 0, reason);
        vm.prank(vvb);
        issuance.reverse(territory, reserve + owner, reason);
        assertEq(vintages.getVintage(series).actualTonnes, 500);
        uint256 due = asset.totalSupply() + retirements.retiredAmount(series);
        uint256 remaining = due > 500 * T ? due - 500 * T : 0;
        assertEq(vintages.getVintage(series).shortfallTonnes, (remaining + T - 1) / T);
        emit log_named_uint("separate_territory_decision_t", reserve + owner);
        emit log_named_uint("territory_decision_buffer_t", reserve);
        emit log_named_uint("territory_decision_owner_t", owner);
    }

    function test_S09_postSettlementWithSeparateDecision() public {
        _confirm();
        _settle(0);
        _repurchase(240, 160);
        _territoryDecision(0, 400);
        _record(300, 200, 0, 0);
        assertEq(asset.totalSupply(), 500 * T);
    }

    function test_S10_priorRetirementAndSeparateDecision() public {
        _confirm();
        _settle(0);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, series));
        retirements.retire(buyerToken, address(asset), 180 * T, "A Ltd", HASH);
        assertEq(retirements.retirementCount(), 0);
        emit log_named_uint("blocked", 1);
        _record(540, 360, 0, 0);
    }

    function _nextActual() private returns (IVintageToken other) {
        uint64 next = uint64(block.timestamp) + OFFSET;
        uint256 id = _authorized(territory, next, 1000, 1000, ITerritoryRegistry.Article6Mode.NONE);
        other = _issue(id);
        assertTrue(vintages.isRetirable(id));
        assertEq(other.totalSupply(), 1000 * T);
        assertEq(other.lockedBalance(), 100 * T);
    }

    function _otherActualStats(IVintageToken other, uint256 expected) private {
        assertEq(other.totalSupply(), expected * T);
        assertEq(other.lockedBalance(), 0);
        assertEq(uint256(vintages.statusOf(other.metadata().vintageId)), uint256(IVintageRegistry.VintageStatus.ISSUED));
        emit log_named_uint("other_forecast_supply_t", other.totalSupply() / T);
        emit log_named_uint("other_forecast_burned_t", 1000 - other.totalSupply() / T);
    }

    function test_S11_territoryDecisionWithOtherActual() public {
        _confirm();
        _settle(0);
        IVintageToken other = _nextActual();
        _repurchase(240, 160);
        _territoryDecision(100, 300);
        _record(300, 200, 100, 0);
        _otherActualStats(other, 900);
    }

    function test_S12_initialSettlementWithOtherActual() public {
        uint64 endOfFirst = vintages.getVintage(series).periodEnd;
        vm.warp(endOfFirst - OFFSET);
        IVintageToken other = _nextActual();
        _confirm();
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(territory, series, 500 * T, 200 * T, 300 * T, 0, 0, HASH);
        issuance.settleShortfall(series);
        assertFalse(vintages.isRetirable(series));
        assertEq(vintages.getVintage(series).shortfallTonnes, 400);
        emit log_named_uint("firstGap", 400);
        emit log_named_uint("shortfall_t", 500);
        emit log_named_uint("buffer_burned_t", 200);
        emit log_named_uint("owner_burned_t", 300);
        emit log_named_uint("event_unrecovered_t", 0);
        _record(540, 360, 0, 0);
        _otherActualStats(other, 600);
    }

    function _exchange(address who, IVintageToken other, uint256 tonnes) private {
        vm.prank(who);
        assertTrue(asset.transfer(proponent, tonnes * T));
        vm.prank(proponent);
        assertTrue(other.transfer(who, tonnes * T));
    }

    /// Demonstrates a consensual exchange using a different verified series.
    /// No atomic swap, eligibility or legal equivalence is asserted.
    function test_S13_consensualExchangeOfLiveTokens() public {
        _confirm();
        _settle(0);
        (uint256 donor, uint256 replacementId, IVintageToken other) = _issuedVintage(500, 1000);
        assertTrue(donor != territory);
        _verify(replacementId, 500);
        assertTrue(vintages.isRetirable(replacementId));
        assertEq(other.unlockedBalanceOf(proponent), 450 * T);
        _exchange(buyer, other, 240);
        _exchange(buyer2, other, 160);
        _territoryDecision(0, 400);
        _record(300, 200, 0, 0);
        assertEq(other.balanceOf(buyer), 240 * T);
        assertEq(other.balanceOf(buyer2), 160 * T);
        assertEq(other.balanceOf(proponent), 100 * T);
        assertEq(other.lockedBalance(), 50 * T);
        assertEq(other.totalSupply(), 500 * T);
        assertEq(retirements.retiredAmount(replacementId), 0);
        assertEq(asset.balanceOf(buyer) + other.balanceOf(buyer), 540 * T);
        assertEq(asset.balanceOf(buyer2) + other.balanceOf(buyer2), 360 * T);
        emit log_named_uint("replacements_a_t", other.balanceOf(buyer) / T);
        emit log_named_uint("replacements_b_t", other.balanceOf(buyer2) / T);
    }

    // Bookkeeping only. The first purchaser already has a historical record.
    // Taking all remaining tokens out of circulation cannot alter this record.
    function test_S14_existingRecordWithAllRemainingUnitsReturned() public {
        _confirm();
        _settle(0);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, series));
        retirements.retire(buyerToken, address(asset), 540 * T, "A Ltd", HASH);
        assertEq(retirements.retirementCount(), 0);
        emit log_named_uint("blocked", 1);
        _record(540, 360, 0, 0);
    }

    /// The historic ledger in the project's full-retirement example with two paid purchases.
    function test_S15_twoHistoricalReceipts() public {
        _confirm();
        _settle(0);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, series));
        retirements.retire(buyerToken, address(asset), 540 * T, "A Ltd", HASH);
        assertEq(retirements.retirementCount(), 0);
        emit log_named_uint("blocked", 1);
        _record(540, 360, 0, 0);
    }

    function _measure() private {
        uint256 exposure = asset.totalSupply() + retirements.retiredAmount(series);
        uint256 confirmed = vintages.getVintage(series).actualTonnes * T;
        uint256 gap = exposure > confirmed ? exposure - confirmed : 0;
        emit log_named_uint("exactGap", gap);
        emit log_named_uint("live", asset.totalSupply());
        emit log_named_uint("receipts", retirements.retiredAmount(series));
        emit log_named_uint("available", vintages.isRetirable(series) ? 1 : 0);
        emit log_named_uint("storedTonnes", vintages.getVintage(series).shortfallTonnes);
        emit log_named_uint("state", uint256(vintages.statusOf(series)));
        assertEq(confirmed, 500 * T);
        assertEq(vintages.getVintage(series).shortfallTonnes, (gap + T - 1) / T);
        if (gap != 0) assertFalse(vintages.isRetirable(series));
        // A follow-up check after the original endpoint, not counted as part of the old scenario.
        if (gap == 0 && !vintages.isRetirable(series)) {
            vintages.confirmCoverage(series);
            assertTrue(vintages.isRetirable(series));
            emit log_named_uint("confirmedAfter", 1);
        }
    }

    function _lateCorrection() private {
        vm.prank(vvb);
        vintages.correctVolume(series, 500, HASH);
        assertEq(vintages.getVintage(series).shortfallTonnes, 500);
        issuance.settleShortfall(series);
        assertEq(vintages.getVintage(series).shortfallTonnes, 400);
        assertFalse(vintages.isRetirable(series));
    }

    function test_L08_earlierReceipt() public {
        _verify(series, 1000);
        _retire(true, 180);
        _lateCorrection();
        _repurchase(240, 160);
        _record(120, 200, 400, 180);
    }

    function test_L10_earlierReceipt() public {
        _verify(series, 1000);
        _retire(true, 180);
        _lateCorrection();
        _repurchase(240, 160);
        _territoryDecision(0, 400);
        _record(120, 200, 0, 180);
    }

    function test_L14_earlierReceipt() public {
        _verify(series, 1000);
        _retire(true, 540);
        _lateCorrection();
        _repurchase(0, 360);
        _territoryDecision(0, 360);
        assertEq(retirements.getRetirement(1).amount, 540 * T);
        _record(0, 0, 0, 540);
    }

    function test_L15_earlierReceipts() public {
        _verify(series, 1000);
        _retire(true, 540);
        _retire(false, 360);
        _lateCorrection();
        assertEq(retirements.retirementCount(), 2);
        assertEq(retirements.getRetirement(1).amount, 540 * T);
        assertEq(retirements.getRetirement(2).amount, 360 * T);
        _record(0, 0, 0, 900);
    }

    function _boundary(uint256 quantity) private {
        _verify(series, 1000);
        vm.prank(buyer);
        retirements.retire(buyerToken, address(asset), quantity, "A Ltd", HASH);
        vm.prank(buyer);
        asset.transfer(proponent, 540 * T - quantity);
        vm.prank(buyer2);
        asset.transfer(proponent, 360 * T);
        vm.prank(vvb);
        vintages.correctVolume(series, 500, HASH);
        issuance.settleShortfall(series);
        assertEq(retirements.retiredAmount(series), quantity);
        assertEq(asset.totalSupply(), quantity > 500 * T ? 0 : 500 * T - quantity);
        assertEq(vintages.isRetirable(series), quantity <= 500 * T);
        _measure();
    }

    function test_B1_below() public {
        _boundary(500 * T - 1);
    }

    function test_B2_at() public {
        _boundary(500 * T);
    }

    function test_B3_above() public {
        _boundary(500 * T + 1);
    }
}

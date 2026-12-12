// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {MarketBase} from "../utils/MarketBase.sol";
import {IRetirementRegistry} from "../../src/interfaces/IRetirementRegistry.sol";
import {ISponsorshipPolicy} from "../../src/interfaces/ISponsorshipPolicy.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {Roles} from "../../src/libraries/Roles.sol";

contract RetirementAndSponsorshipTest is MarketBase {
    // ------------------------------------------------------------------
    // RetirementRegistry
    // ------------------------------------------------------------------

    function _bought(uint256 amount) internal returns (uint256 vintageId, IVintageToken vt) {
        (, vintageId, vt) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        vt.transfer(buyer, amount);
    }

    function test_retire_recordsAndBurns() public {
        (uint256 vintageId, IVintageToken vt) = _bought(100 * T);
        _verify(vintageId, 1_000);
        uint256 territoryId = vintages.getVintage(vintageId).territoryId;

        vm.expectEmit(address(retirements));
        emit IRetirementRegistry.Retired(1, vintageId, buyer, buyerToken, address(vt), 40 * T, "Acme Ltd", HASH, false);
        vm.prank(buyer);
        uint256 id = retirements.retire(buyerToken, address(vt), 40 * T, "Acme Ltd", HASH);

        IRetirementRegistry.Retirement memory r = retirements.getRetirement(id);
        assertEq(r.holder, buyer);
        assertEq(r.vintageId, vintageId);
        assertEq(r.territoryId, territoryId);
        assertEq(r.amount, 40 * T);
        assertEq(r.beneficiary, "Acme Ltd");
        assertEq(r.timestamp, block.timestamp);
        assertEq(vt.balanceOf(buyer), 60 * T);
        assertEq(vt.totalSupply(), 960 * T);
        assertEq(retirements.retiredAmount(vintageId), 40 * T);
        assertEq(retirements.retirementCount(), 1);
    }

    function test_retire_article6CarriesCorrespondingAdjustment() public {
        uint256 id = _validatedFor(ITerritoryRegistry.Article6Mode.ARTICLE_6_4);
        uint256 vintageId = _authorized(id, _firstStart(id), 10, 0, ITerritoryRegistry.Article6Mode.ARTICLE_6_4);
        IVintageToken vt = _issue(vintageId);
        vm.prank(proponent);
        vt.transfer(buyer, T);
        _verify(vintageId, 10);
        vm.prank(buyer);
        uint256 rid = retirements.retire(buyerToken, address(vt), T, "Acme Ltd", HASH);
        assertTrue(retirements.getRetirement(rid).correspondingAdjustment);
    }

    function test_retire_onlyVerified() public {
        (uint256 vintageId, IVintageToken vt) = _bought(10 * T);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, vintageId));
        retirements.retire(buyerToken, address(vt), T, "Acme Ltd", HASH);

        vm.warp(vintages.getVintage(vintageId).periodEnd);
        vm.prank(proponent);
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, 900);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, vintageId));
        retirements.retire(buyerToken, address(vt), T, "Acme Ltd", HASH);
    }

    function test_retire_checks() public {
        (uint256 vintageId, IVintageToken vt) = _bought(10 * T);
        _verify(vintageId, 1_000);
        vm.startPrank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IRetirementRegistry.NotVintageToken.selector, address(usd)));
        retirements.retire(buyerToken, address(usd), T, "Acme Ltd", HASH);
        vm.expectRevert(IRetirementRegistry.ZeroAmount.selector);
        retirements.retire(buyerToken, address(vt), 0, "Acme Ltd", HASH);
        vm.expectRevert(IRetirementRegistry.EmptyBeneficiary.selector);
        retirements.retire(buyerToken, address(vt), T, "", HASH);
        vm.expectRevert(IRetirementRegistry.EmptyHash.selector);
        retirements.retire(buyerToken, address(vt), T, "Acme Ltd", bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotTokenOwner.selector, buyer2Token, buyer));
        retirements.retire(buyer2Token, address(vt), T, "Acme Ltd", HASH);
        vm.expectRevert(
            abi.encodeWithSelector(IVintageToken.InsufficientUnlockedBalance.selector, buyer, 10 * T, 11 * T)
        );
        retirements.retire(buyerToken, address(vt), 11 * T, "Acme Ltd", HASH);
        vm.stopPrank();

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IRetirementRegistry.MissingRole.selector, proponentToken, Roles.BUYER));
        retirements.retire(proponentToken, address(vt), T, "Acme Ltd", HASH);

        vm.expectRevert(abi.encodeWithSelector(IRetirementRegistry.RetirementNotFound.selector, 5));
        retirements.getRetirement(5);
    }

    function test_retire_lockedBufferCannotBeRetired() public {
        (, uint256 vintageId, IVintageToken vt) = _issuedVintage(100, 1_000);
        _grantRole(proponentToken, Roles.BUYER);
        _verify(vintageId, 100);
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(IVintageToken.InsufficientUnlockedBalance.selector, proponent, 90 * T, 91 * T)
        );
        retirements.retire(proponentToken, address(vt), 91 * T, "Owner", HASH);
        vm.prank(proponent);
        retirements.retire(proponentToken, address(vt), 90 * T, "Owner", HASH);
        assertEq(vt.balanceOf(proponent), 10 * T);
    }

    // ------------------------------------------------------------------
    // SponsorshipPolicy
    // ------------------------------------------------------------------

    bytes4 internal constant SEL = bytes4(keccak256("submit(uint256)"));
    address internal relayerAddr = makeAddr("platformRelayer");

    function _rule(bytes32 role, uint32 limit) internal {
        vm.prank(admin);
        sponsorship.setRule(address(registry), SEL, ISponsorshipPolicy.Rule(true, role, limit));
    }

    function test_sponsor_adminOnly() public {
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        sponsorship.setRule(address(registry), SEL, ISponsorshipPolicy.Rule(true, bytes32(0), 1));
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        sponsorship.setRelayer(relayerAddr, true);
        vm.stopPrank();
    }

    function test_sponsor_ruleValidation() public {
        vm.startPrank(admin);
        vm.expectRevert(ISponsorshipPolicy.ZeroAddress.selector);
        sponsorship.setRule(address(0), SEL, ISponsorshipPolicy.Rule(true, bytes32(0), 1));
        vm.expectRevert(ISponsorshipPolicy.ZeroLimit.selector);
        sponsorship.setRule(address(registry), SEL, ISponsorshipPolicy.Rule(true, bytes32(0), 0));
        sponsorship.setRule(address(registry), SEL, ISponsorshipPolicy.Rule(false, bytes32(0), 0));
        vm.expectRevert(ISponsorshipPolicy.ZeroAddress.selector);
        sponsorship.setRelayer(address(0), true);
        vm.stopPrank();
        assertFalse(sponsorship.isSponsored(address(registry), SEL, proponentToken));
    }

    function test_sponsor_roleGate() public {
        _rule(Roles.PROPONENT, 5);
        assertTrue(sponsorship.isSponsored(address(registry), SEL, proponentToken));
        assertFalse(sponsorship.isSponsored(address(registry), SEL, buyerToken));
        _rule(bytes32(0), 5);
        assertTrue(sponsorship.isSponsored(address(registry), SEL, buyerToken));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999));
        sponsorship.isSponsored(address(registry), SEL, 999);
    }

    function test_sponsor_dailyLimitAndReset() public {
        _rule(bytes32(0), 2);
        vm.prank(admin);
        sponsorship.setRelayer(relayerAddr, true);
        assertTrue(sponsorship.isRelayer(relayerAddr));

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ISponsorshipPolicy.NotRelayer.selector, stranger));
        sponsorship.recordUsage(address(registry), SEL, proponentToken);

        vm.startPrank(relayerAddr);
        sponsorship.recordUsage(address(registry), SEL, proponentToken);
        sponsorship.recordUsage(address(registry), SEL, proponentToken);
        assertEq(sponsorship.usageToday(address(registry), SEL, proponentToken), 2);
        assertFalse(sponsorship.isSponsored(address(registry), SEL, proponentToken));
        vm.expectRevert(
            abi.encodeWithSelector(ISponsorshipPolicy.NotSponsored.selector, address(registry), SEL, proponentToken)
        );
        sponsorship.recordUsage(address(registry), SEL, proponentToken);
        // other profiles have their own counter
        sponsorship.recordUsage(address(registry), SEL, buyerToken);
        vm.stopPrank();

        vm.warp((block.timestamp / 1 days + 1) * 1 days);
        assertEq(sponsorship.usageToday(address(registry), SEL, proponentToken), 0);
        assertTrue(sponsorship.isSponsored(address(registry), SEL, proponentToken));

        vm.prank(admin);
        sponsorship.setRelayer(relayerAddr, false);
        vm.prank(relayerAddr);
        vm.expectRevert(abi.encodeWithSelector(ISponsorshipPolicy.NotRelayer.selector, relayerAddr));
        sponsorship.recordUsage(address(registry), SEL, proponentToken);
    }
}

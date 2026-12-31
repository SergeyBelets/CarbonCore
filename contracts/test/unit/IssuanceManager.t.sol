// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IssuanceBase} from "../utils/IssuanceBase.sol";
import {VintageRegistryBase} from "../utils/VintageRegistryBase.sol";
import {IIssuanceManager} from "../../src/interfaces/IIssuanceManager.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";
import {Roles} from "../../src/libraries/Roles.sol";

contract IssuanceManagerTest is IssuanceBase {
    ITerritoryRegistry.Article6Mode internal constant NONE = ITerritoryRegistry.Article6Mode.NONE;

    // ------------------------------------------------------------------
    // Issue
    // ------------------------------------------------------------------

    function test_issue_mintsNetAndLockedBuffer() public {
        uint256 id = _validatedFor(NONE);
        uint256 vintageId = _authorized(id, _firstStart(id), 1_000, 1_500, NONE);
        address predicted =
            Clones.predictDeterministicAddress(address(tokenImpl), bytes32(vintageId), address(issuance));

        vm.expectEmit(address(issuance));
        emit IIssuanceManager.VintageIssued(vintageId, id, predicted, proponent, 850 * T, 150 * T);
        IVintageToken token = _issue(vintageId);

        assertEq(address(token), predicted);
        assertEq(IERC20Metadata(address(token)).decimals(), 18);
        assertEq(IERC20Metadata(address(token)).name(), "Test Area 1 1970/1971");
        assertEq(IERC20Metadata(address(token)).symbol(), "TT1-V1");
        assertEq(token.totalSupply(), 1_000 * T);
        assertEq(token.balanceOf(proponent), 1_000 * T);
        assertEq(token.lockedBalanceOf(proponent), 150 * T);
        assertEq(token.unlockedBalanceOf(proponent), 850 * T);
        assertEq(token.bufferHolder(), proponent);
        assertEq(uint256(token.bufferStatus()), uint256(IVintageToken.BufferStatus.LOCKED));

        IVintageToken.Metadata memory m = token.metadata();
        assertEq(m.territoryId, id);
        assertEq(m.vintageId, vintageId);
        assertEq(m.standardId, STANDARD_1);
        assertEq(m.methodologyId, METHOD_S1);
        assertEq(m.periodStart, vintages.getVintage(vintageId).periodStart);

        assertEq(uint256(vintages.statusOf(vintageId)), uint256(IVintageRegistry.VintageStatus.ISSUED));
        assertEq(vintages.getVintage(vintageId).token, address(token));
        assertEq(registry.getTerritory(id).issuedVintages, 1);
        assertEq(issuance.tokenOf(vintageId), address(token));
        assertEq(issuance.vintageOfToken(address(token)), vintageId);
        assertEq(issuance.issuedVintagesOf(id).length, 1);
        assertEq(issuance.validUntilAtIssue(vintageId), registry.getTerritory(id).validUntil);
    }

    function test_issue_bufferRoundsUpToWholeTonnes() public {
        (,, IVintageToken a) = _issuedVintage(7, 1_500); // 1.05 -> 2
        assertEq(a.lockedBalance(), 2 * T);
        assertEq(a.unlockedBalanceOf(proponent), 5 * T);
    }

    function test_issue_minimalVolume() public {
        (,, IVintageToken a) = _issuedVintage(1, 1); // 0.0001 -> 1, net 0
        assertEq(a.lockedBalance(), T);
        assertEq(a.unlockedBalanceOf(proponent), 0);
    }

    function test_issue_zeroBuffer() public {
        (,, IVintageToken a) = _issuedVintage(10, 0);
        assertEq(a.lockedBalance(), 0);
        assertEq(uint256(a.bufferStatus()), uint256(IVintageToken.BufferStatus.NONE));
        assertEq(a.unlockedBalanceOf(proponent), 10 * T);
    }

    function testFuzz_issue_split(uint256 tonnes, uint16 bps) public {
        tonnes = bound(tonnes, 1, 1e12);
        bps = uint16(bound(bps, 0, 9_999));
        (,, IVintageToken a) = _issuedVintage(tonnes, bps);
        uint256 buffer = a.lockedBalance();
        assertEq(a.totalSupply(), tonnes * T);
        assertEq(buffer % T, 0, "whole tonnes");
        assertGe(buffer * 10_000, tonnes * T * bps, "buffer not below bps");
        assertLt(buffer, tonnes * T * bps / 10_000 + T, "rounded up by less than a tonne");
    }

    function test_issue_article6_requiresAttestation_andCarriesLoa() public {
        uint256 id = _validatedFor(ITerritoryRegistry.Article6Mode.ARTICLE_6_2);
        uint256 vintageId = _submit(id, _firstStart(id));
        vm.startPrank(vvb);
        vintages.startVerification(vintageId);
        vintages.authorize(vintageId, 100, 1_000, uint64(block.timestamp));
        vm.stopPrank();
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotIssuable.selector, vintageId));
        issuance.issue(vintageId);

        vm.prank(admin);
        vintages.attestArticle6(vintageId, HASH, true);
        IVintageToken token = _issue(vintageId);
        IVintageToken.Metadata memory m = token.metadata();
        assertEq(uint256(m.article6Mode), uint256(ITerritoryRegistry.Article6Mode.ARTICLE_6_2));
        assertEq(m.loaHash, HASH);
        assertTrue(m.correspondingAdjustment);
    }

    function test_issue_checks() public {
        uint256 id = _validatedFor(NONE);
        uint256 vintageId = _submit(id, _firstStart(id));
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotIssuable.selector, vintageId));
        issuance.issue(vintageId);

        vm.startPrank(vvb);
        vintages.startVerification(vintageId);
        vintages.authorize(vintageId, 10, 0, uint64(block.timestamp));
        vm.stopPrank();

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotProponent.selector, id, stranger));
        issuance.issue(vintageId);

        _issue(vintageId);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotIssuable.selector, vintageId));
        issuance.issue(vintageId);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VintageNotFound.selector, 99));
        issuance.issue(99);
    }

    function test_issue_proponentRoleRevoked() public {
        uint256 id = _validatedFor(NONE);
        uint256 vintageId = _authorized(id, _firstStart(id), 10, 0, NONE);
        vm.prank(admin);
        roles.revokeRole(proponentToken, Roles.PROPONENT, HASH);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.MissingRole.selector, proponentToken, Roles.PROPONENT));
        issuance.issue(vintageId);
    }

    function test_issue_afterTerritoryExpiry() public {
        uint256 id = _validatedFor(NONE);
        uint256 vintageId = _authorized(id, _firstStart(id), 10, 0, NONE);
        vm.warp(registry.getTerritory(id).validUntil + 1);
        _issue(vintageId);
        assertEq(uint256(vintages.statusOf(vintageId)), uint256(IVintageRegistry.VintageStatus.ISSUED));
    }

    // ------------------------------------------------------------------
    // Token rules
    // ------------------------------------------------------------------

    function test_token_bufferNotTransferable() public {
        (,, IVintageToken token) = _issuedVintage(1_000, 1_500);
        vm.startPrank(proponent);
        token.transfer(buyer, 850 * T);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.InsufficientUnlockedBalance.selector, proponent, 0, 1));
        token.transfer(buyer, 1);
        token.approve(buyer, 1);
        vm.stopPrank();
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.InsufficientUnlockedBalance.selector, proponent, 0, 1));
        token.transferFrom(proponent, buyer, 1);
        assertEq(token.balanceOf(buyer), 850 * T);
    }

    function test_token_onlyModules() public {
        (,, IVintageToken token) = _issuedVintage(10, 1_000);
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, stranger));
        token.mint(stranger, 1, 0);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, stranger));
        token.releaseBuffer();
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, stranger));
        token.burnBuffer(1);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, stranger));
        token.burnForReversal(proponent, 1);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, stranger));
        token.burnForRetirement(proponent, 1);
        vm.stopPrank();

        vm.prank(address(issuance));
        vm.expectRevert(IVintageToken.AlreadyMinted.selector);
        token.mint(stranger, 1, 0);

        IVintageToken.Metadata memory m;
        vm.prank(address(issuance));
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        token.initialize(m, "x", "y");
    }

    function test_token_implementationCannotBeInitialized() public {
        IVintageToken.Metadata memory m;
        vm.prank(address(issuance));
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        tokenImpl.initialize(m, "x", "y");
    }

    function test_token_retirementBlockedInShortfall() public {
        (, uint256 vintageId, IVintageToken token) = _issuedVintage(100, 1_000);
        vm.prank(vvb);
        vintages.correctVolume(vintageId, 99, HASH);
        vm.prank(retirement);
        vm.expectRevert(abi.encodeWithSelector(IVintageToken.NotRetirable.selector, vintageId));
        token.burnForRetirement(proponent, T);

        vm.prank(vvb);
        vintages.correctVolume(vintageId, 100, HASH);
        vm.prank(retirement);
        token.burnForRetirement(proponent, T);
        assertEq(token.totalSupply(), 99 * T);

        vm.prank(retirement);
        vm.expectRevert(
            abi.encodeWithSelector(IVintageToken.InsufficientUnlockedBalance.selector, proponent, 89 * T, 90 * T)
        );
        token.burnForRetirement(proponent, 90 * T);
    }

    function test_token_permit() public {
        (,, IVintageToken token) = _issuedVintage(10, 0);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                proponent,
                buyer,
                T,
                token.nonces(proponent),
                deadline
            )
        );
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(proponentPk, keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash)));
        token.permit(proponent, buyer, T, deadline, v, r, s);
        assertEq(token.allowance(proponent, buyer), T);
    }

    // ------------------------------------------------------------------
    // Shortfall settlement
    // ------------------------------------------------------------------

    function test_shortfall_coveredByBuffer() public {
        (uint256 id, uint256 vintageId, IVintageToken token) = _issuedVintage(1_000, 1_500);
        _verify(vintageId, 900);
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(id, vintageId, 100 * T, 100 * T, 0, 0, 0, HASH);
        vm.prank(stranger);
        issuance.settleShortfall(vintageId);
        assertEq(token.lockedBalance(), 50 * T);
        assertEq(uint256(token.bufferStatus()), uint256(IVintageToken.BufferStatus.LOCKED));
        assertEq(token.totalSupply(), 900 * T);
        assertEq(uint256(vintages.statusOf(vintageId)), uint256(IVintageRegistry.VintageStatus.VERIFIED));
    }

    function test_shortfall_bufferThenOwnerTokens() public {
        (uint256 id, uint256 vintageId, IVintageToken token) = _issuedVintage(1_000, 1_500);
        _verify(vintageId, 800);
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(id, vintageId, 200 * T, 150 * T, 50 * T, 0, 0, HASH);
        issuance.settleShortfall(vintageId);
        assertEq(uint256(token.bufferStatus()), uint256(IVintageToken.BufferStatus.CANCELLED));
        assertEq(token.balanceOf(proponent), 800 * T);
        assertEq(token.lockedBalance(), 0);
    }

    function test_shortfall_soldTokensNotTouched_escrowStepNeedsOtc() public {
        (, uint256 vintageId, IVintageToken token) = _issuedVintage(1_000, 1_500);
        vm.prank(proponent);
        token.transfer(buyer, 850 * T);
        _verify(vintageId, 700);
        // 300 t shortfall: 150 buffer, owner has 0 unlocked; the OTC escrow step is required
        vm.expectRevert(abi.encodeWithSelector(IAddressBook.ModuleNotSet.selector, ModuleKeys.OTC_MARKET));
        issuance.settleShortfall(vintageId);
        assertEq(token.balanceOf(buyer), 850 * T);
    }

    function test_shortfall_usesOtherVintageBufferBeforeOwnerTokens() public {
        uint256 id = _validatedFor(NONE);
        uint64 start = _firstStart(id);
        uint256 v1 = _authorized(id, start, 1_000, 1_000, NONE);
        IVintageToken t1 = _issue(v1);
        vm.warp(start + YEAR - LEAD);
        uint256 v2 = _authorized(id, start + YEAR, 1_000, 1_000, NONE);
        IVintageToken t2 = _issue(v2);
        assertEq(IERC20Metadata(address(t2)).name(), "Test Area 1 1971/1972");

        _verify(v2, 850); // 150 t: 100 from v2 buffer, 50 from v1 buffer
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(id, v2, 150 * T, 150 * T, 0, 0, 0, HASH);
        issuance.settleShortfall(v2);
        assertEq(t2.lockedBalance(), 0);
        assertEq(t1.lockedBalance(), 50 * T);
        assertEq(t1.unlockedBalanceOf(proponent), 900 * T);
        assertEq(t2.unlockedBalanceOf(proponent), 900 * T);
    }

    function test_shortfall_newOwnerTokensBurned_bufferAtOriginalHolder() public {
        (uint256 id, uint256 vintageId, IVintageToken token) = _issuedVintage(100, 1_000);
        vm.startPrank(proponent);
        token.transfer(buyer, 90 * T);
        nft.transferFrom(proponent, buyer, proponentToken);
        vm.stopPrank();
        assertEq(registry.ownerOfTerritory(id), buyer);

        vm.warp(vintages.getVintage(vintageId).periodEnd);
        vm.prank(buyer);
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, 80);
        issuance.settleShortfall(vintageId); // 20 t: 10 buffer at proponent, 10 from new owner
        assertEq(token.balanceOf(proponent), 0);
        assertEq(token.balanceOf(buyer), 80 * T);
    }

    function test_shortfall_onlyForShortfallVintage() public {
        (, uint256 vintageId,) = _issuedVintage(100, 1_000);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotShortfall.selector, vintageId));
        issuance.settleShortfall(vintageId);
        _verify(vintageId, 100);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotShortfall.selector, vintageId));
        issuance.settleShortfall(vintageId);
    }

    // ------------------------------------------------------------------
    // VVB reversal
    // ------------------------------------------------------------------

    function test_reverse_byVvb() public {
        (uint256 id,, IVintageToken token) = _issuedVintage(1_000, 1_500);
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.Reversal(id, 0, 200 * T, 150 * T, 50 * T, 0, 0, HASH);
        vm.prank(vvb);
        issuance.reverse(id, 200, HASH);
        assertEq(token.totalSupply(), 800 * T);
    }

    function test_reverse_checks() public {
        uint256 id = _validatedFor(NONE);
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NothingIssued.selector, id));
        issuance.reverse(id, 1, HASH);

        _issue(_authorized(id, _firstStart(id), 10, 1_000, NONE));
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotTerritoryVvb.selector, id, stranger));
        issuance.reverse(id, 1, HASH);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotTerritoryVvb.selector, id, proponent));
        issuance.reverse(id, 1, HASH);
        vm.startPrank(vvb);
        vm.expectRevert(IIssuanceManager.ZeroTonnes.selector);
        issuance.reverse(id, 0, HASH);
        vm.expectRevert(IIssuanceManager.EmptyHash.selector);
        issuance.reverse(id, 1, bytes32(0));
        vm.stopPrank();

        _revokeAccreditation(vvbToken, STANDARD_1);
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.VvbNotAccredited.selector, vvbToken, STANDARD_1));
        issuance.reverse(id, 1, HASH);
        registry.applyVvbRevocation(id);
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NoVvbAssigned.selector, id));
        issuance.reverse(id, 1, HASH);
    }

    // ------------------------------------------------------------------
    // Buffer release
    // ------------------------------------------------------------------

    function test_releaseBuffer() public {
        (uint256 id, uint256 vintageId, IVintageToken token) = _issuedVintage(1_000, 1_500);
        _verify(vintageId, 1_000);
        uint64 until = registry.getTerritory(id).validUntil;

        vm.warp(until);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.ValidityNotEnded.selector, vintageId, until));
        issuance.releaseBuffer(vintageId);

        vm.warp(uint256(until) + 1);
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.BufferReleased(vintageId, proponent, 150 * T);
        vm.prank(stranger);
        issuance.releaseBuffer(vintageId);
        assertEq(uint256(token.bufferStatus()), uint256(IVintageToken.BufferStatus.RELEASED));
        assertEq(token.unlockedBalanceOf(proponent), 1_000 * T);
        vm.prank(proponent);
        token.transfer(buyer, 1_000 * T);

        vm.expectRevert(
            abi.encodeWithSelector(IVintageToken.InvalidBufferStatus.selector, IVintageToken.BufferStatus.RELEASED)
        );
        issuance.releaseBuffer(vintageId);
    }

    function test_releaseBuffer_requiresVerified() public {
        (uint256 id, uint256 vintageId,) = _issuedVintage(1_000, 1_500);
        vm.warp(registry.getTerritory(id).validUntil + 1);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotVerified.selector, vintageId));
        issuance.releaseBuffer(vintageId);

        vm.prank(proponent);
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, 900);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotVerified.selector, vintageId));
        issuance.releaseBuffer(vintageId);
    }

    function test_releaseBuffer_afterRevalidation() public {
        (uint256 id, uint256 vintageId, IVintageToken token) = _issuedVintage(1_000, 1_500);
        _verify(vintageId, 1_000);
        vm.warp(registry.getTerritory(id).validUntil + 1);
        vm.prank(proponent);
        registry.requestValidation(id, vvb2Token, STANDARD_1);
        issuance.releaseBuffer(vintageId);
        assertEq(uint256(token.bufferStatus()), uint256(IVintageToken.BufferStatus.RELEASED));
    }

    function test_releaseBuffer_notIssued() public {
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotIssued.selector, 7));
        issuance.releaseBuffer(7);
    }

    function test_releasedBufferSkippedByWaterfall() public {
        uint256 id = _validatedFor(NONE);
        uint64 start = _firstStart(id);
        uint256 v1 = _authorized(id, start, 100, 1_000, NONE);
        IVintageToken t1 = _issue(v1);
        _verify(v1, 100);
        vm.warp(start + YEAR - LEAD);
        uint256 v2 = _authorized(id, start + YEAR, 100, 1_000, NONE);
        IVintageToken t2 = _issue(v2);
        vm.prank(proponent);
        t2.transfer(buyer, 90 * T);
        _verify(v2, 70); // 30 t: 10 buffer v2, then v1 buffer (10), then owner unlocked v1 (10)
        issuance.settleShortfall(v2);
        assertEq(t1.balanceOf(proponent), 80 * T);
        assertEq(uint256(t1.bufferStatus()), uint256(IVintageToken.BufferStatus.CANCELLED));
    }

    // ------------------------------------------------------------------
    // Territory name
    // ------------------------------------------------------------------

    function test_name_calendarYear() public {
        vm.warp(1_798_588_800); // 2026-12-30
        uint256 id = _validatedFor(NONE);
        vm.startPrank(vvb);
        issuance.setTerritoryName(id, unicode"Río Plátano");
        vintages.setCreditingStart(id, 1_767_225_600, HASH);
        vm.stopPrank();
        IVintageToken token = _issue(_authorized(id, 1_767_225_600, 10, 0, NONE));
        assertEq(IERC20Metadata(address(token)).name(), unicode"Test Río Plátano 2026");
        vm.warp(1_798_761_601);
        token = _issue(_authorized(id, 1_798_761_600, 10, 0, NONE));
        assertEq(IERC20Metadata(address(token)).name(), unicode"Test Río Plátano 2027");
    }

    /// @dev Leap year 2028, period from 00:00:01 on 1 January: ends on 31 December, the next one spans two years.
    function test_name_labelsOfOneTerritoryNeverRepeat() public {
        uint64 start = 1_830_297_601;
        vm.warp(start - 1);
        uint256 id = _validatedFor(NONE);
        IVintageToken t1 = _issue(_authorized(id, start, 10, 0, NONE));
        IVintageToken t2 = _issue(_authorized(id, start + YEAR, 10, 0, NONE));
        assertEq(IERC20Metadata(address(t1)).name(), "Test Area 1 2028");
        assertEq(IERC20Metadata(address(t2)).name(), "Test Area 1 2028/2029");
    }

    function test_name_requiredAndFrozen() public {
        uint256 id = VintageRegistryBase._validatedFor(NONE); // no name
        uint256 vintageId = _authorized(id, _firstStart(id), 10, 0, NONE);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.TerritoryNameNotSet.selector, id));
        issuance.issue(vintageId);

        vm.startPrank(vvb);
        issuance.setTerritoryName(id, "First");
        vm.expectEmit(address(issuance));
        emit IIssuanceManager.TerritoryNameSet(id, vvbToken, "Second");
        issuance.setTerritoryName(id, "Second"); // can be corrected before the first issuance
        vm.stopPrank();
        _issue(vintageId);
        assertEq(issuance.territoryNameOf(id), "Second");
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.TerritoryNameFrozen.selector, id));
        issuance.setTerritoryName(id, "Third");
    }

    function test_name_unique() public {
        uint256 a = _validatedFor(NONE);
        uint256 b = _validatedFor(NONE);
        vm.startPrank(vvb);
        issuance.setTerritoryName(a, "Agua Caliente");
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.TerritoryNameTaken.selector, a));
        issuance.setTerritoryName(b, "agua CALIENTE");
        issuance.setTerritoryName(a, "AGUA CALIENTE"); // own name, other case
        issuance.setTerritoryName(a, "Agua Fria");
        issuance.setTerritoryName(b, "Agua Caliente"); // released by the change
        vm.stopPrank();
    }

    function test_name_onlyVvbOfValidatedTerritory() public {
        uint256 id = _validatedFor(NONE);
        address[3] memory others = [proponent, admin, vvb2];
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.NotTerritoryVvb.selector, id, others[i]));
            issuance.setTerritoryName(id, "Other");
        }
        uint256 pending = _toUnderValidation();
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IIssuanceManager.TerritoryNotValidated.selector, pending));
        issuance.setTerritoryName(pending, "Pending");
    }

    function test_name_alphabet() public {
        uint256 id = _validatedFor(NONE);
        string memory max = "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijkl"; // 64
        string[4] memory valid = [unicode"Ñandú-Šumava (N. 1)", "O'Higgins, Lote 7", "A", max];
        vm.startPrank(vvb);
        for (uint256 i; i < valid.length; ++i) {
            issuance.setTerritoryName(id, valid[i]);
            assertEq(issuance.territoryNameOf(id), valid[i]);
        }
        bytes[14] memory invalid = [
            bytes(""),
            " Lead",
            "Trail ",
            "Two  spaces",
            bytes.concat(bytes(max), "m"), // 65 bytes
            bytes(unicode"Агуа"), // Cyrillic
            hex"41cc81", // combining accent
            hex"e2808b41", // zero-width space
            hex"41c3", // cut UTF-8
            hex"c341", // broken UTF-8
            hex"c397", // multiplication sign
            "Line\nbreak",
            "<b>",
            "A/2026"
        ];
        for (uint256 i; i < invalid.length; ++i) {
            vm.expectRevert(IIssuanceManager.InvalidTerritoryName.selector);
            issuance.setTerritoryName(id, string(invalid[i]));
        }
        vm.stopPrank();
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {VintageRegistryBase} from "../utils/VintageRegistryBase.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {Roles} from "../../src/libraries/Roles.sol";

contract VintageRegistryTest is VintageRegistryBase {
    ITerritoryRegistry.Article6Mode internal constant NONE = ITerritoryRegistry.Article6Mode.NONE;
    ITerritoryRegistry.Article6Mode internal constant A62 = ITerritoryRegistry.Article6Mode.ARTICLE_6_2;

    // ------------------------------------------------------------------
    // Report submission and periods
    // ------------------------------------------------------------------

    function test_submit_storesPeriodAndEmits() public {
        uint256 id = _validatedFor(NONE);
        uint64 start = _validFrom(id);
        vm.expectEmit(address(vintages));
        emit IVintageRegistry.ReportSubmitted(1, id, start, start + YEAR, HASH, URI);
        uint256 vintageId = _submit(id, start);
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(v.territoryId, id);
        assertEq(v.periodStart, start);
        assertEq(v.periodEnd, start + YEAR);
        assertEq(uint256(v.status), uint256(IVintageRegistry.VintageStatus.REPORT_SUBMITTED));
        assertEq(vintages.vintagesOf(id).length, 1);
        assertEq(vintages.vintageCount(), 1);
    }

    function test_submit_periodBoundaries() public {
        uint256 id = _validatedFor(NONE);
        uint64 from = _validFrom(id);
        uint64 until = registry.getTerritory(id).validUntil;

        vm.startPrank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.PeriodOutsideValidity.selector, from - 1, from - 1 + YEAR, from, until
            )
        );
        vintages.submitReport(id, from - 1, HASH, URI);

        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodNotEnded.selector, from + 1 + YEAR));
        vintages.submitReport(id, from + 1, HASH, URI);
        vm.stopPrank();

        // last full year ending exactly at validUntil, submitted after expiry
        vm.warp(until + 1);
        assertEq(uint256(registry.statusOf(id)), uint256(ITerritoryRegistry.TerritoryStatus.EXPIRED));
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.PeriodOutsideValidity.selector, until - YEAR + 1, until + 1, from, until
            )
        );
        vintages.submitReport(id, until - YEAR + 1, HASH, URI);
        uint256 last = _submit(id, until - YEAR);
        assertEq(vintages.getVintage(last).periodEnd, until);
    }

    function test_submit_periodEndingNow_isAccepted() public {
        uint256 id = _validatedFor(NONE);
        assertEq(block.timestamp, _validFrom(id) + YEAR);
        _submit(id, _validFrom(id));
    }

    function test_submit_overlapRejected_adjacentAccepted() public {
        uint256 id = _validatedFor(NONE);
        uint64 from = _validFrom(id);
        uint256 first = _submit(id, from);
        vm.warp(from + 2 * YEAR);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodOverlaps.selector, id, first));
        vintages.submitReport(id, from + YEAR - 1, HASH, URI);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodOverlaps.selector, id, first));
        vintages.submitReport(id, from, HASH, URI);

        uint256 second = _submit(id, from + YEAR);
        assertEq(vintages.vintagesOf(id)[1], second);
    }

    function test_submit_rejectedVintageStillBlocksPeriod() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.REJECTED, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        uint64 from = _validFrom(id);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodOverlaps.selector, id, vintageId));
        vintages.submitReport(id, from, HASH, URI);
    }

    function test_submit_requiresValidatedTerritory() public {
        uint256 id = _toUnderValidation();
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.TerritoryNotValidated.selector, id));
        vintages.submitReport(id, uint64(block.timestamp), HASH, URI);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.TerritoryNotFound.selector, 99));
        vintages.submitReport(99, uint64(block.timestamp), HASH, URI);
    }

    function test_submit_frozenDuringRevalidation() public {
        uint256 id = _validatedFor(NONE);
        vm.warp(registry.getTerritory(id).validUntil + 1);
        vm.prank(proponent);
        registry.requestValidation(id, vvb2Token, STANDARD_1);
        uint64 from = _validFrom(id);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.TerritoryNotValidated.selector, id));
        vintages.submitReport(id, from, HASH, URI);
    }

    function test_submit_auth() public {
        uint256 id = _validatedFor(NONE);
        uint64 from = _validFrom(id);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotProponent.selector, id, stranger));
        vintages.submitReport(id, from, HASH, URI);

        vm.prank(proponent);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.submitReport(id, from, bytes32(0), URI);
        vm.prank(proponent);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.submitReport(id, from, HASH, "");

        vm.prank(admin);
        roles.revokeRole(proponentToken, Roles.PROPONENT, HASH);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.MissingRole.selector, proponentToken, Roles.PROPONENT));
        vintages.submitReport(id, from, HASH, URI);
    }

    function test_submit_newNftHolderIsProponent() public {
        uint256 id = _validatedFor(NONE);
        vm.prank(proponent);
        nft.transferFrom(proponent, stranger, proponentToken);
        uint64 from = _validFrom(id);
        vm.prank(stranger);
        vintages.submitReport(id, from, HASH, URI);
    }

    // ------------------------------------------------------------------
    // VVB actions
    // ------------------------------------------------------------------

    function test_vvbActions_onlyTerritoryVvb() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.REPORT_SUBMITTED, NONE);
        vm.prank(vvb2);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, vintageId, vvb2));
        vintages.startVerification(vintageId);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, vintageId, proponent));
        vintages.startVerification(vintageId);

        vm.prank(vvb);
        vintages.startVerification(vintageId);
        assertEq(vintages.getVintage(vintageId).vvbTokenId, vvbToken);

        address[2] memory others = [vvb2, admin];
        for (uint256 i; i < others.length; ++i) {
            vm.startPrank(others[i]);
            vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, vintageId, others[i]));
            vintages.requestRevision(vintageId, HASH);
            vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, vintageId, others[i]));
            vintages.reject(vintageId, HASH);
            vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, vintageId, others[i]));
            vintages.authorize(vintageId, TONNES, BUFFER_BPS);
            vm.stopPrank();
        }
    }

    function test_resubmit_onlyProponent() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.REVISION, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotProponent.selector, id, vvb));
        vintages.resubmitReport(vintageId, HASH, URI);
    }

    function test_hashesRequired() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.UNDER_VERIFICATION, NONE);
        vm.startPrank(vvb);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.requestRevision(vintageId, bytes32(0));
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.reject(vintageId, bytes32(0));
        vintages.requestRevision(vintageId, HASH);
        vm.stopPrank();
        vm.prank(proponent);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.resubmitReport(vintageId, bytes32(0), URI);
    }

    function test_rejected_resubmitClearsVvb_newReportHash() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.REJECTED, NONE);
        bytes32 newHash = keccak256("report-2");
        vm.prank(proponent);
        vintages.resubmitReport(vintageId, newHash, URI);
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(uint256(v.status), uint256(IVintageRegistry.VintageStatus.REPORT_SUBMITTED));
        assertEq(v.vvbTokenId, 0);
        assertEq(v.reportHash, newHash);
    }

    function test_authorize_checksAndSnapshot() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.UNDER_VERIFICATION, A62);
        vm.startPrank(vvb);
        vm.expectRevert(IVintageRegistry.ZeroTonnes.selector);
        vintages.authorize(vintageId, 0, BUFFER_BPS);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.InvalidBuffer.selector, 10_000));
        vintages.authorize(vintageId, TONNES, 10_000);
        vm.expectEmit(address(vintages));
        emit IVintageRegistry.IssuanceAuthorized(vintageId, vvbToken, TONNES, 9_999, A62);
        vintages.authorize(vintageId, TONNES, 9_999);
        vm.stopPrank();
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(v.tonnes, TONNES);
        assertEq(v.bufferBps, 9_999);
        assertEq(v.standardId, STANDARD_1);
        assertEq(v.methodologyId, METHOD_S1);
        assertEq(uint256(v.article6Mode), uint256(A62));
    }

    function test_authorize_zeroBufferAllowed() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.UNDER_VERIFICATION, NONE);
        vm.prank(vvb);
        vintages.authorize(vintageId, 1, 0);
        assertEq(vintages.getVintage(vintageId).bufferBps, 0);
    }

    function test_verificationCompletesAfterExpiry() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.UNDER_VERIFICATION, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        vm.warp(registry.getTerritory(id).validUntil + 1);
        assertEq(uint256(registry.statusOf(id)), uint256(ITerritoryRegistry.TerritoryStatus.EXPIRED));
        vm.prank(vvb);
        vintages.authorize(vintageId, TONNES, BUFFER_BPS);
        vm.prank(issuanceManager);
        vintages.markIssued(vintageId, token);
        assertEq(uint256(_vStatus(vintageId)), uint256(IVintageRegistry.VintageStatus.ISSUED));
    }

    // ------------------------------------------------------------------
    // Article 6 and issuance
    // ------------------------------------------------------------------

    function test_noArticle6_authorizedToIssued() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.AUTHORIZED, NONE);
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.Article6NotApplicable.selector, vintageId));
        vintages.attestArticle6(vintageId, HASH, true);
        vm.expectEmit(address(vintages));
        emit IVintageRegistry.VintageIssued(vintageId, token);
        vm.prank(issuanceManager);
        vintages.markIssued(vintageId, token);
        assertEq(vintages.getVintage(vintageId).token, token);
    }

    function test_article6_attestation() public {
        uint256 vintageId =
            _vintageTo(IVintageRegistry.VintageStatus.AUTHORIZED, ITerritoryRegistry.Article6Mode.ARTICLE_6_4);
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, vvb));
        vintages.attestArticle6(vintageId, HASH, true);
        vm.prank(admin);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.attestArticle6(vintageId, bytes32(0), true);
        vm.prank(admin);
        vintages.attestArticle6(vintageId, HASH, false);
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(v.loaHash, HASH);
        assertFalse(v.correspondingAdjustment);
    }

    function test_markIssued_checks() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.AUTHORIZED, NONE);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, proponent));
        vintages.markIssued(vintageId, token);
        vm.prank(issuanceManager);
        vm.expectRevert(IVintageRegistry.ZeroAddress.selector);
        vintages.markIssued(vintageId, address(0));
        vm.prank(issuanceManager);
        vintages.markIssued(vintageId, token);
        vm.prank(issuanceManager);
        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.InvalidVintageStatus.selector, vintageId, IVintageRegistry.VintageStatus.ISSUED
            )
        );
        vintages.markIssued(vintageId, token);
    }

    // ------------------------------------------------------------------
    // VVB revocation
    // ------------------------------------------------------------------

    function test_reset_afterRevocation_newVvbVerifies() public {
        uint256 issued = _vintageTo(IVintageRegistry.VintageStatus.ISSUED, NONE);
        uint256 id = vintages.getVintage(issued).territoryId;
        vm.prank(issuanceManager);
        registry.recordIssuance(id);

        vm.warp(block.timestamp + YEAR);
        uint256 pending = _submit(id, _validFrom(id) + YEAR);
        vm.prank(vvb);
        vintages.startVerification(pending);
        vm.prank(vvb);
        vintages.authorize(pending, TONNES, BUFFER_BPS);

        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VvbStillAccredited.selector, pending, vvbToken));
        vintages.resetForNewVvb(pending);

        _revokeAccreditation(vvbToken, STANDARD_1);
        registry.applyVvbRevocation(id);
        assertEq(uint256(registry.statusOf(id)), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED));

        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.InvalidVintageStatus.selector, issued, IVintageRegistry.VintageStatus.ISSUED
            )
        );
        vintages.resetForNewVvb(issued);

        vm.expectEmit(address(vintages));
        emit IVintageRegistry.VintageReset(pending, vvbToken);
        vm.prank(stranger);
        vintages.resetForNewVvb(pending);
        IVintageRegistry.Vintage memory v = vintages.getVintage(pending);
        assertEq(uint256(v.status), uint256(IVintageRegistry.VintageStatus.REPORT_SUBMITTED));
        assertEq(v.vvbTokenId, 0);
        assertEq(v.tonnes, 0);
        assertEq(vintages.getVintage(issued).tonnes, TONNES, "issued vintage untouched");

        vm.prank(vvb2);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NoVvbAssigned.selector, id));
        vintages.startVerification(pending);

        vm.prank(proponent);
        registry.reassignVvb(id, vvb2Token);
        vm.prank(vvb2);
        vintages.startVerification(pending);
        assertEq(vintages.getVintage(pending).vvbTokenId, vvb2Token);
    }

    function test_reset_statuses() public {
        IVintageRegistry.VintageStatus[4] memory resettable = [
            IVintageRegistry.VintageStatus.UNDER_VERIFICATION,
            IVintageRegistry.VintageStatus.REVISION,
            IVintageRegistry.VintageStatus.AUTHORIZED,
            IVintageRegistry.VintageStatus.ART6_ATTESTED
        ];
        for (uint256 i; i < resettable.length; ++i) {
            uint256 snap = vm.snapshotState();
            uint256 vintageId = _vintageTo(resettable[i], A62);
            _revokeAccreditation(vvbToken, STANDARD_1);
            vintages.resetForNewVvb(vintageId);
            assertEq(uint256(_vStatus(vintageId)), uint256(IVintageRegistry.VintageStatus.REPORT_SUBMITTED));
            assertEq(vintages.getVintage(vintageId).loaHash, bytes32(0));
            vm.revertToState(snap);
        }
        IVintageRegistry.VintageStatus[3] memory fixedStates = [
            IVintageRegistry.VintageStatus.REPORT_SUBMITTED,
            IVintageRegistry.VintageStatus.REJECTED,
            IVintageRegistry.VintageStatus.ISSUED
        ];
        for (uint256 i; i < fixedStates.length; ++i) {
            uint256 snap = vm.snapshotState();
            uint256 vintageId = _vintageTo(fixedStates[i], NONE);
            _revokeAccreditation(vvbToken, STANDARD_1);
            vm.expectRevert(
                abi.encodeWithSelector(IVintageRegistry.InvalidVintageStatus.selector, vintageId, fixedStates[i])
            );
            vintages.resetForNewVvb(vintageId);
            vm.revertToState(snap);
        }
    }

    function test_vvbChanged_blocksStaleVerification() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.REVISION, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        vm.prank(issuanceManager);
        registry.recordIssuance(id);
        _revokeAccreditation(vvbToken, STANDARD_1);
        registry.applyVvbRevocation(id);
        vm.prank(proponent);
        registry.reassignVvb(id, vvb2Token);
        vm.prank(proponent);
        vintages.resubmitReport(vintageId, HASH, URI);

        vm.prank(vvb2);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VvbChanged.selector, vintageId, vvbToken, vvb2Token));
        vintages.authorize(vintageId, TONNES, BUFFER_BPS);

        vintages.resetForNewVvb(vintageId);
        vm.prank(vvb2);
        vintages.startVerification(vintageId);
        vm.prank(vvb2);
        vintages.authorize(vintageId, TONNES, BUFFER_BPS);
    }

    function test_unknownVintageReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VintageNotFound.selector, 1));
        vintages.getVintage(1);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VintageNotFound.selector, 1));
        vintages.resetForNewVvb(1);
    }
}

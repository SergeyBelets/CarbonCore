// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {VintageRegistryBase} from "../utils/VintageRegistryBase.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {Roles} from "../../src/libraries/Roles.sol";
import {VintagePeriod} from "../../src/libraries/VintagePeriod.sol";

contract VintageRegistryTest is VintageRegistryBase {
    ITerritoryRegistry.Article6Mode internal constant NONE = ITerritoryRegistry.Article6Mode.NONE;
    ITerritoryRegistry.Article6Mode internal constant A62 = ITerritoryRegistry.Article6Mode.ARTICLE_6_2;

    // ------------------------------------------------------------------
    // Submission and periods
    // ------------------------------------------------------------------

    function test_submit_storesPeriodAndEmits() public {
        uint256 id = _validatedFor(NONE);
        uint64 start = _firstStart(id);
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
        assertFalse(vintages.isRetirable(vintageId));
    }

    function test_submit_periodMustHaveStarted() public {
        uint256 id = _validatedFor(NONE);
        uint64 start = _firstStart(id);
        for (uint256 i; i < 2; ++i) {
            vm.warp(uint256(start) - 1 + i); // one second before, exactly at the start
            vm.prank(proponent);
            vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodNotStarted.selector, start));
            vintages.submitReport(id, start, HASH, URI);
        }
        vm.warp(uint256(start) + 1);
        vm.prank(proponent);
        vintages.submitReport(id, start, HASH, URI);
    }

    function test_creditingStart_boundaries() public {
        vm.warp(3 * uint256(YEAR));
        uint256 id = _validatedFor(NONE);
        uint64 from = _validFrom(id);
        uint64 credit = from - YEAR + 1 days;
        assertEq(vintages.creditingStartOf(id), from);
        uint64 until = registry.getTerritory(id).validUntil;

        vm.startPrank(vvb);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.setCreditingStart(id, credit, bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.InvalidCreditingStart.selector, 0, from));
        vintages.setCreditingStart(id, 0, HASH);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.InvalidCreditingStart.selector, from, from));
        vintages.setCreditingStart(id, from, HASH);
        vm.expectEmit(address(vintages));
        emit IVintageRegistry.CreditingStartSet(id, vvbToken, credit, HASH);
        vintages.setCreditingStart(id, credit, HASH);
        vm.stopPrank();
        assertEq(vintages.creditingStartOf(id), credit);

        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.PeriodOutsideValidity.selector, credit - 1, credit - 1 + YEAR, credit, until
            )
        );
        vintages.submitReport(id, credit - 1, HASH, URI);
        _submit(id, credit);
    }

    function test_creditingStart_onlyTerritoryVvb() public {
        uint256 id = _validatedFor(NONE);
        address[3] memory others = [proponent, admin, vvb2];
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, 0, others[i]));
            vintages.setCreditingStart(id, 1, HASH);
        }
        _revokeAccreditation(vvbToken, STANDARD_1);
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VvbNotAccredited.selector, vvbToken, STANDARD_1));
        vintages.setCreditingStart(id, 1, HASH);
    }

    function test_creditingStart_endsWithValidation() public {
        vm.warp(YEAR);
        uint256 id = _validatedFor(NONE);
        uint64 credit = _validFrom(id) - 1;
        vm.prank(vvb);
        vintages.setCreditingStart(id, credit, HASH);
        vm.warp(uint256(registry.getTerritory(id).validUntil) + 1);
        vm.prank(proponent);
        registry.requestValidation(id, vvbToken, STANDARD_1);
        vm.startPrank(vvb);
        registry.acceptValidation(id);
        registry.validate(id, METHOD_S1, NONE, uint64(block.timestamp) + TERM, true, HASH);
        vm.stopPrank();
        assertEq(vintages.creditingStartOf(id), block.timestamp, "record of the previous validation is void");
    }

    function test_submit_validityBoundaries() public {
        uint256 id = _validatedFor(NONE);
        uint64 from = _validFrom(id);
        uint64 until = registry.getTerritory(id).validUntil;
        // the period may end exactly at validUntil, not one second later
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.PeriodOutsideValidity.selector, until - YEAR + 1, until + 1, from, until
            )
        );
        vintages.submitReport(id, until - YEAR + 1, HASH, URI);
        // reported after the start of the last year, still inside the validity
        uint256 last = _submit(id, until - YEAR);
        assertEq(vintages.getVintage(last).periodEnd, until);
    }

    function test_submit_overlapRejected_adjacentAccepted() public {
        uint256 id = _validatedFor(NONE);
        uint64 start = _firstStart(id);
        uint256 first = _submit(id, start);
        vm.warp(uint256(start) + YEAR);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodOverlaps.selector, id, first));
        vintages.submitReport(id, start + YEAR - 1, HASH, URI);

        uint256 second = _submit(id, start + YEAR);
        assertEq(vintages.vintagesOf(id)[1], second);
    }

    function test_submit_rejectedVintageStillBlocksPeriod() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.REJECTED, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        uint64 start = _firstStart(id);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodOverlaps.selector, id, vintageId));
        vintages.submitReport(id, start, HASH, URI);
    }

    // ------------------------------------------------------------------
    // Calendar year
    // ------------------------------------------------------------------

    uint64 internal constant JAN1_2027 = 1_798_761_600;
    uint64 internal constant JAN1_2028 = 1_830_297_600;

    function test_period_calendarYear_2027_is365() public {
        assertEq(VintagePeriod.endOf(JAN1_2027), JAN1_2028);
        assertEq(JAN1_2028 - JAN1_2027, 365 days);
    }

    function test_period_calendarYear_2028_isLeap366() public {
        assertEq(VintagePeriod.endOf(JAN1_2028), JAN1_2028 + 366 days);
    }

    function test_period_centuryRules() public {
        assertEq(VintagePeriod.endOf(946_684_800), 946_684_800 + 366 days); // 2000: leap
        assertEq(VintagePeriod.endOf(4_102_444_800), 4_102_444_800 + 365 days); // 2100: not leap
    }

    function test_period_notJan1_is365() public {
        assertEq(VintagePeriod.endOf(JAN1_2028 + 1 days), JAN1_2028 + 1 days + 365 days);
        assertEq(VintagePeriod.endOf(JAN1_2028 + 1), JAN1_2028 + 1 + 365 days, "Jan 1 but not midnight");
        assertEq(VintagePeriod.endOf(JAN1_2028 - 1 days), JAN1_2028 - 1 days + 365 days, "Dec 31");
    }

    function testFuzz_period_matchesDays(uint32 dayIndex) public pure {
        uint64 ts = uint64(dayIndex % 100_000) * 1 days;
        (uint256 y, uint256 m, uint256 d) = VintagePeriod.civilFromDays(ts / 1 days);
        assertTrue(m >= 1 && m <= 12 && d >= 1 && d <= 31 && y >= 1970);
        uint64 end = VintagePeriod.endOf(ts);
        if (m == 1 && d == 1) assertEq(end - ts, VintagePeriod.isLeap(y) ? 366 days : 365 days);
        else assertEq(end - ts, 365 days);
    }

    function test_submit_calendarYearOnChain() public {
        vm.warp(JAN1_2028 - 30 days);
        uint256 id = _validatedFor(NONE);
        uint256 vintageId = _submit(id, JAN1_2028);
        assertEq(vintages.getVintage(vintageId).periodEnd, JAN1_2028 + 366 days);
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
        uint64 from = uint64(block.timestamp) + OFFSET;
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.TerritoryNotValidated.selector, id));
        vintages.submitReport(id, from, HASH, URI);
    }

    function test_submit_auth() public {
        uint256 id = _validatedFor(NONE);
        uint64 from = _firstStart(id);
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
        uint64 from = _firstStart(id);
        vm.warp(uint256(from) + 1);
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
            vintages.authorize(vintageId, TONNES, BUFFER_BPS, uint64(block.timestamp));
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
        vintages.authorize(vintageId, 0, BUFFER_BPS, uint64(block.timestamp));
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.InvalidBuffer.selector, 10_000));
        vintages.authorize(vintageId, TONNES, 10_000, uint64(block.timestamp));
        vm.expectEmit(address(vintages));
        emit IVintageRegistry.IssuanceAuthorized(vintageId, vvbToken, TONNES, 9_999, A62, uint64(block.timestamp));
        vintages.authorize(vintageId, TONNES, 9_999, uint64(block.timestamp));
        vm.stopPrank();
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(v.tonnes, TONNES);
        assertEq(v.bufferBps, 9_999);
        assertEq(v.standardId, STANDARD_1);
        assertEq(v.methodologyId, METHOD_S1);
        assertEq(uint256(v.article6Mode), uint256(A62));
    }

    function test_authorize_verifiedThroughBoundaries() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.UNDER_VERIFICATION, NONE);
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        uint64 nowTs = v.periodStart + 100 days;
        vm.warp(nowTs);
        vm.startPrank(vvb);
        uint64[2] memory duringPeriod = [v.periodStart, nowTs + 1];
        for (uint256 i; i < duringPeriod.length; ++i) {
            vm.expectRevert(
                abi.encodeWithSelector(
                    IVintageRegistry.InvalidVerifiedThrough.selector, duringPeriod[i], v.periodStart, nowTs
                )
            );
            vintages.authorize(vintageId, TONNES, BUFFER_BPS, duringPeriod[i]);
        }
        vm.warp(uint256(v.periodEnd) + 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.InvalidVerifiedThrough.selector, v.periodEnd + 1, v.periodStart, v.periodEnd
            )
        );
        vintages.authorize(vintageId, TONNES, BUFFER_BPS, v.periodEnd + 1);
        vintages.authorize(vintageId, TONNES, BUFFER_BPS, v.periodEnd);
        vm.stopPrank();
        assertEq(vintages.getVintage(vintageId).verifiedThrough, v.periodEnd);
    }

    function test_markIssued_revokedVvbBlocked() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.AUTHORIZED, NONE);
        _revokeAccreditation(vvbToken, STANDARD_1);
        vm.prank(issuanceManager);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VvbNotAccredited.selector, vvbToken, STANDARD_1));
        vintages.markIssued(vintageId, token);
    }

    function test_correctVolume_checks() public {
        uint256 pending = _vintageTo(IVintageRegistry.VintageStatus.AUTHORIZED, NONE);
        vm.prank(vvb);
        vm.expectRevert(
            abi.encodeWithSelector(
                IVintageRegistry.InvalidVintageStatus.selector, pending, IVintageRegistry.VintageStatus.AUTHORIZED
            )
        );
        vintages.correctVolume(pending, 1, HASH);
        vm.prank(issuanceManager);
        vintages.markIssued(pending, token);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, pending, proponent));
        vintages.correctVolume(pending, 1, HASH);
        vm.startPrank(vvb);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.correctVolume(pending, 1, bytes32(0));
        vintages.correctVolume(pending, type(uint256).max, HASH); // no overflow, status kept
        assertEq(uint256(_vStatus(pending)), uint256(IVintageRegistry.VintageStatus.ISSUED));
        vintages.correctVolume(pending, 0, HASH);
        assertEq(vintages.getVintage(pending).shortfallTonnes, TONNES);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotCovered.selector, pending, TONNES));
        vintages.confirmCoverage(pending);
        vintages.correctVolume(pending, TONNES, HASH); // raised back: covered
        assertEq(uint256(_vStatus(pending)), uint256(IVintageRegistry.VintageStatus.VERIFIED));
        vm.stopPrank();
    }

    function test_authorize_zeroBufferAllowed() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.UNDER_VERIFICATION, NONE);
        vm.prank(vvb);
        vintages.authorize(vintageId, 1, 0, uint64(block.timestamp));
        assertEq(vintages.getVintage(vintageId).bufferBps, 0);
    }

    function test_verificationCompletesAfterExpiry() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.UNDER_VERIFICATION, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        uint64 end = vintages.getVintage(vintageId).periodEnd;
        vm.warp(registry.getTerritory(id).validUntil + 1);
        assertEq(uint256(registry.statusOf(id)), uint256(ITerritoryRegistry.TerritoryStatus.EXPIRED));
        vm.prank(vvb);
        vintages.authorize(vintageId, TONNES, BUFFER_BPS, end);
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
    // Final monitoring
    // ------------------------------------------------------------------

    function test_monitoring_onlyAfterPeriodEnd() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.ISSUED, NONE);
        uint64 end = vintages.getVintage(vintageId).periodEnd;
        vm.warp(end - 1);
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.PeriodNotEnded.selector, end));
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        vm.warp(end);
        vm.prank(proponent);
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        assertEq(vintages.getVintage(vintageId).monitoringReportHash, HASH);
    }

    function test_monitoring_auth() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.ISSUED, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        vm.warp(vintages.getVintage(vintageId).periodEnd);
        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotProponent.selector, id, vvb));
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        vm.prank(proponent);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.submitMonitoringReport(vintageId, bytes32(0), URI);
        vm.prank(proponent);
        vintages.submitMonitoringReport(vintageId, HASH, URI);

        vm.startPrank(vvb2);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, vintageId, vvb2));
        vintages.verifyMonitoring(vintageId, TONNES);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.NotTerritoryVvb.selector, vintageId, vvb2));
        vintages.requestMonitoringRevision(vintageId, HASH);
        vm.stopPrank();
        vm.prank(vvb);
        vm.expectRevert(IVintageRegistry.EmptyHash.selector);
        vintages.requestMonitoringRevision(vintageId, bytes32(0));
    }

    function test_monitoring_actualAtOrAboveIssued_verified() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.MONITORING_SUBMITTED, NONE);
        vm.expectEmit(address(vintages));
        emit IVintageRegistry.MonitoringVerified(vintageId, vvbToken, TONNES + 50, 0);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, TONNES + 50);
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(uint256(v.status), uint256(IVintageRegistry.VintageStatus.VERIFIED));
        assertEq(v.actualTonnes, TONNES + 50);
        assertEq(v.shortfallTonnes, 0);
        assertEq(v.tonnes, TONNES, "surplus is not issued");
        assertTrue(vintages.isRetirable(vintageId));
    }

    function test_monitoring_shortfall_thenSettled() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.MONITORING_SUBMITTED, NONE);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, TONNES - 1);
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(uint256(v.status), uint256(IVintageRegistry.VintageStatus.SHORTFALL));
        assertEq(v.shortfallTonnes, 1);
        assertFalse(vintages.isRetirable(vintageId));

        vm.prank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.UnauthorizedModule.selector, vvb));
        vintages.markShortfallSettled(vintageId);

        _mockLiability((TONNES - 1) * 1e18, 0);
        vm.expectEmit(address(vintages));
        emit IVintageRegistry.ShortfallSettled(vintageId, 1);
        vm.prank(issuanceManager);
        vintages.markShortfallSettled(vintageId);
        assertTrue(vintages.isRetirable(vintageId));
    }

    function test_monitoring_zeroActual_fullShortfall() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.MONITORING_SUBMITTED, NONE);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, 0);
        assertEq(vintages.getVintage(vintageId).shortfallTonnes, TONNES);
    }

    function testFuzz_monitoring_shortfall(uint256 actual) public {
        actual = bound(actual, 0, TONNES * 3);
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.MONITORING_SUBMITTED, NONE);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, actual);
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        assertEq(v.shortfallTonnes, actual < TONNES ? TONNES - actual : 0);
        assertEq(
            uint256(v.status),
            uint256(
                actual < TONNES ? IVintageRegistry.VintageStatus.SHORTFALL : IVintageRegistry.VintageStatus.VERIFIED
            )
        );
    }

    function test_monitoring_revisionLoop() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.MONITORING_REVISION, NONE);
        bytes32 h2 = keccak256("actual-2");
        vm.prank(proponent);
        vintages.submitMonitoringReport(vintageId, h2, URI);
        assertEq(vintages.getVintage(vintageId).monitoringReportHash, h2);
        assertEq(uint256(_vStatus(vintageId)), uint256(IVintageRegistry.VintageStatus.MONITORING_SUBMITTED));
    }

    function test_pendingReportCannotReplaceAppliedDecision() public {
        uint256 id = _vintageTo(IVintageRegistry.VintageStatus.MONITORING_SUBMITTED, NONE);
        IVintageRegistry.CoverageDecision memory initial = vintages.coverageDecision(id);
        assertEq(initial.revision, 1);
        assertEq(uint8(initial.kind), uint8(IVintageRegistry.DecisionKind.ISSUANCE));
        assertEq(initial.basisHash, vintages.getVintage(id).reportHash);
        vm.prank(vvb);
        vintages.requestMonitoringRevision(id, HASH);
        bytes32 updated = keccak256("updated monitoring report");
        vm.prank(proponent);
        vintages.submitMonitoringReport(id, updated, URI);
        assertEq(keccak256(abi.encode(vintages.coverageDecision(id))), keccak256(abi.encode(initial)));
        vm.roll(block.number + 1);
        bytes32 reason = keccak256("separate reason");
        vm.prank(vvb);
        vintages.correctVolume(id, TONNES + 1, reason);
        IVintageRegistry.CoverageDecision memory correction = vintages.coverageDecision(id);
        assertEq(correction.revision, 2);
        assertEq(correction.blockNumber, block.number);
        assertEq(uint8(correction.kind), uint8(IVintageRegistry.DecisionKind.CORRECTION));
        assertEq(correction.basisHash, reason);
        assertEq(vintages.getVintage(id).monitoringReportHash, updated);
        vm.prank(vvb);
        vintages.verifyMonitoring(id, TONNES);
        IVintageRegistry.CoverageDecision memory finalRecord = vintages.coverageDecision(id);
        assertEq(finalRecord.revision, 3);
        assertEq(uint8(finalRecord.kind), uint8(IVintageRegistry.DecisionKind.MONITORING));
        assertEq(finalRecord.basisHash, updated);
    }

    function test_monitoring_byReplacementVvb() public {
        uint256 vintageId = _vintageTo(IVintageRegistry.VintageStatus.MONITORING_SUBMITTED, NONE);
        uint256 id = vintages.getVintage(vintageId).territoryId;
        vm.prank(issuanceManager);
        registry.recordIssuance(id);
        _revokeAccreditation(vvbToken, STANDARD_1);
        registry.applyVvbRevocation(id);
        vm.prank(proponent);
        registry.reassignVvb(id, vvb2Token);
        vm.prank(vvb2);
        vintages.verifyMonitoring(vintageId, TONNES);
        assertTrue(vintages.isRetirable(vintageId));
        assertEq(vintages.getVintage(vintageId).vvbTokenId, vvbToken);
        assertEq(vintages.coverageDecision(vintageId).vvbTokenId, vvb2Token);
    }

    // ------------------------------------------------------------------
    // VVB revocation
    // ------------------------------------------------------------------

    function test_reset_afterRevocation_newVvbVerifies() public {
        uint256 issued = _vintageTo(IVintageRegistry.VintageStatus.ISSUED, NONE);
        uint256 id = vintages.getVintage(issued).territoryId;
        vm.prank(issuanceManager);
        registry.recordIssuance(id);

        vm.warp(_firstStart(id) + YEAR - LEAD);
        uint256 pending = _submit(id, _firstStart(id) + YEAR);
        vm.prank(vvb);
        vintages.startVerification(pending);
        vm.prank(vvb);
        vintages.authorize(pending, TONNES, BUFFER_BPS, uint64(block.timestamp));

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
        vintages.authorize(vintageId, TONNES, BUFFER_BPS, uint64(block.timestamp));

        vintages.resetForNewVvb(vintageId);
        vm.prank(vvb2);
        vintages.startVerification(vintageId);
        vm.prank(vvb2);
        vintages.authorize(vintageId, TONNES, BUFFER_BPS, uint64(block.timestamp));
    }

    function test_unknownVintageReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VintageNotFound.selector, 1));
        vintages.getVintage(1);
        vm.expectRevert(abi.encodeWithSelector(IVintageRegistry.VintageNotFound.selector, 1));
        vintages.resetForNewVvb(1);
    }
}

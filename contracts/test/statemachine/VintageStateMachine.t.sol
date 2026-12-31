// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {VintageRegistryBase} from "../utils/VintageRegistryBase.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice Exhaustive status x action matrix for VintageRegistry on an Article 6.2 territory
///         (so that every status, including ART6_ATTESTED, is reachable). Every cell is checked
///         after the period has ended, so time never decides; only the status does.
contract VintageStateMachineTest is VintageRegistryBase {
    enum Action {
        RESUBMIT,
        START_VERIFICATION,
        REQUEST_REVISION,
        REJECT,
        AUTHORIZE,
        ATTEST,
        MARK_ISSUED,
        SUBMIT_MONITORING,
        REQUEST_MONITORING_REVISION,
        VERIFY_MONITORING,
        SETTLE_SHORTFALL,
        CORRECT_DOWN,
        CONFIRM_COVERAGE
    }

    uint256 internal constant ACTIONS = uint256(type(Action).max) + 1;
    uint256 internal constant STATUSES = uint256(type(IVintageRegistry.VintageStatus).max);

    function _allowed(IVintageRegistry.VintageStatus s, Action a)
        internal
        pure
        returns (bool, IVintageRegistry.VintageStatus)
    {
        if (s == IVintageRegistry.VintageStatus.REPORT_SUBMITTED && a == Action.START_VERIFICATION) {
            return (true, IVintageRegistry.VintageStatus.UNDER_VERIFICATION);
        }
        if (s == IVintageRegistry.VintageStatus.UNDER_VERIFICATION) {
            if (a == Action.REQUEST_REVISION) return (true, IVintageRegistry.VintageStatus.REVISION);
            if (a == Action.REJECT) return (true, IVintageRegistry.VintageStatus.REJECTED);
            if (a == Action.AUTHORIZE) return (true, IVintageRegistry.VintageStatus.AUTHORIZED);
        }
        if (s == IVintageRegistry.VintageStatus.REVISION && a == Action.RESUBMIT) {
            return (true, IVintageRegistry.VintageStatus.UNDER_VERIFICATION);
        }
        if (s == IVintageRegistry.VintageStatus.REJECTED && a == Action.RESUBMIT) {
            return (true, IVintageRegistry.VintageStatus.REPORT_SUBMITTED);
        }
        if (s == IVintageRegistry.VintageStatus.AUTHORIZED && a == Action.ATTEST) {
            return (true, IVintageRegistry.VintageStatus.ART6_ATTESTED);
        }
        if (s == IVintageRegistry.VintageStatus.ART6_ATTESTED && a == Action.MARK_ISSUED) {
            return (true, IVintageRegistry.VintageStatus.ISSUED);
        }
        if (
            (s == IVintageRegistry.VintageStatus.ISSUED || s == IVintageRegistry.VintageStatus.MONITORING_REVISION)
                && a == Action.SUBMIT_MONITORING
        ) return (true, IVintageRegistry.VintageStatus.MONITORING_SUBMITTED);
        if (s == IVintageRegistry.VintageStatus.MONITORING_SUBMITTED) {
            if (a == Action.REQUEST_MONITORING_REVISION) {
                return (true, IVintageRegistry.VintageStatus.MONITORING_REVISION);
            }
            if (a == Action.VERIFY_MONITORING) return (true, IVintageRegistry.VintageStatus.VERIFIED);
        }
        if (s == IVintageRegistry.VintageStatus.SHORTFALL && a == Action.SETTLE_SHORTFALL) {
            return (true, IVintageRegistry.VintageStatus.VERIFIED);
        }
        if (s >= IVintageRegistry.VintageStatus.ISSUED && a == Action.CORRECT_DOWN) {
            return (true, IVintageRegistry.VintageStatus.SHORTFALL);
        }
        if (s == IVintageRegistry.VintageStatus.SHORTFALL && a == Action.CONFIRM_COVERAGE) {
            return (true, IVintageRegistry.VintageStatus.VERIFIED);
        }
        return (false, s);
    }

    function test_matrix_everyStatusEveryAction() public {
        uint256 checked;
        for (uint256 si = 1; si <= STATUSES; ++si) {
            for (uint256 ai; ai < ACTIONS; ++ai) {
                uint256 snap = vm.snapshotState();
                _checkCell(IVintageRegistry.VintageStatus(si), Action(ai));
                vm.revertToState(snap);
                ++checked;
            }
        }
        assertEq(checked, STATUSES * ACTIONS);
    }

    function _checkCell(IVintageRegistry.VintageStatus s, Action a) internal {
        _mockLiability(TONNES * 1e18, 0); // mocks survive revertToState
        uint256 vintageId = _vintageTo(s, ITerritoryRegistry.Article6Mode.ARTICLE_6_2);
        assertEq(uint256(_vStatus(vintageId)), uint256(s), "driver reached wrong status");
        vm.warp(vintages.getVintage(vintageId).periodEnd);
        // the reversal has recovered the shortfall
        if (a == Action.SETTLE_SHORTFALL || a == Action.CONFIRM_COVERAGE) _mockLiability((TONNES - 100) * 1e18, 0);
        (address actor, bytes memory data) = _call(a, vintageId);
        vm.prank(actor);
        (bool ok, bytes memory ret) = address(vintages).call(data);
        (bool allowed, IVintageRegistry.VintageStatus to) = _allowed(s, a);
        string memory cell = string.concat("s=", vm.toString(uint256(s)), " a=", vm.toString(uint256(a)));
        assertEq(ok, allowed, cell);
        if (ok) {
            assertEq(uint256(_vStatus(vintageId)), uint256(to), cell);
        } else {
            bytes4 expected = (s == IVintageRegistry.VintageStatus.AUTHORIZED && a == Action.MARK_ISSUED)
                ? IVintageRegistry.Article6AttestationRequired.selector
                : IVintageRegistry.InvalidVintageStatus.selector;
            assertEq(bytes4(ret), expected, cell);
            assertEq(uint256(_vStatus(vintageId)), uint256(s), "status changed on revert");
        }
    }

    function _call(Action a, uint256 vintageId) internal view returns (address actor, bytes memory data) {
        actor = vvb;
        if (a == Action.RESUBMIT) {
            actor = proponent;
            data = abi.encodeCall(IVintageRegistry.resubmitReport, (vintageId, HASH, URI));
        } else if (a == Action.START_VERIFICATION) {
            data = abi.encodeCall(IVintageRegistry.startVerification, (vintageId));
        } else if (a == Action.REQUEST_REVISION) {
            data = abi.encodeCall(IVintageRegistry.requestRevision, (vintageId, HASH));
        } else if (a == Action.REJECT) {
            data = abi.encodeCall(IVintageRegistry.reject, (vintageId, HASH));
        } else if (a == Action.AUTHORIZE) {
            data = abi.encodeCall(IVintageRegistry.authorize, (vintageId, TONNES, BUFFER_BPS, uint64(block.timestamp)));
        } else if (a == Action.ATTEST) {
            actor = admin;
            data = abi.encodeCall(IVintageRegistry.attestArticle6, (vintageId, HASH, true));
        } else if (a == Action.MARK_ISSUED) {
            actor = issuanceManager;
            data = abi.encodeCall(IVintageRegistry.markIssued, (vintageId, token));
        } else if (a == Action.SUBMIT_MONITORING) {
            actor = proponent;
            data = abi.encodeCall(IVintageRegistry.submitMonitoringReport, (vintageId, HASH, URI));
        } else if (a == Action.REQUEST_MONITORING_REVISION) {
            data = abi.encodeCall(IVintageRegistry.requestMonitoringRevision, (vintageId, HASH));
        } else if (a == Action.VERIFY_MONITORING) {
            data = abi.encodeCall(IVintageRegistry.verifyMonitoring, (vintageId, TONNES));
        } else if (a == Action.CORRECT_DOWN) {
            data = abi.encodeCall(IVintageRegistry.correctVolume, (vintageId, TONNES - 200, HASH));
        } else if (a == Action.CONFIRM_COVERAGE) {
            actor = stranger;
            data = abi.encodeCall(IVintageRegistry.confirmCoverage, (vintageId));
        } else {
            actor = issuanceManager;
            data = abi.encodeCall(IVintageRegistry.markShortfallSettled, (vintageId));
        }
    }
}

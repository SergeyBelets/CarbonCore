// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {VintageRegistryBase} from "../utils/VintageRegistryBase.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice Exhaustive status x action matrix for VintageRegistry on an Article 6.2 territory
///         (so that every status, including ART6_ATTESTED, is reachable).
contract VintageStateMachineTest is VintageRegistryBase {
    enum Action {
        RESUBMIT,
        START_VERIFICATION,
        REQUEST_REVISION,
        REJECT,
        AUTHORIZE,
        ATTEST,
        MARK_ISSUED
    }

    uint256 internal constant ACTIONS = uint256(type(Action).max) + 1;

    function _allowed(IVintageRegistry.VintageStatus s, Action a)
        internal
        pure
        returns (bool ok, IVintageRegistry.VintageStatus to)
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
        return (false, s);
    }

    function test_matrix_everyStatusEveryAction() public {
        uint256 checked;
        for (uint256 si = 1; si <= uint256(IVintageRegistry.VintageStatus.ISSUED); ++si) {
            for (uint256 ai; ai < ACTIONS; ++ai) {
                uint256 snap = vm.snapshotState();
                _checkCell(IVintageRegistry.VintageStatus(si), Action(ai));
                vm.revertToState(snap);
                ++checked;
            }
        }
        assertEq(checked, 7 * ACTIONS);
    }

    function _checkCell(IVintageRegistry.VintageStatus s, Action a) internal {
        uint256 vintageId = _vintageTo(s, ITerritoryRegistry.Article6Mode.ARTICLE_6_2);
        assertEq(uint256(_vStatus(vintageId)), uint256(s), "driver reached wrong status");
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
            data = abi.encodeCall(IVintageRegistry.authorize, (vintageId, TONNES, BUFFER_BPS));
        } else if (a == Action.ATTEST) {
            actor = admin;
            data = abi.encodeCall(IVintageRegistry.attestArticle6, (vintageId, HASH, true));
        } else {
            actor = issuanceManager;
            data = abi.encodeCall(IVintageRegistry.markIssued, (vintageId, token));
        }
    }
}

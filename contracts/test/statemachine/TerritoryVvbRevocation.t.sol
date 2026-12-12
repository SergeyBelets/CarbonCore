// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice VVB accreditation revocation and VVB reassignment (docs/state-machine.md section 1).
contract TerritoryVvbRevocationTest is TerritoryRegistryBase {
    function _revoke() internal {
        _revokeAccreditation(vvbToken, STANDARD_1);
    }

    function _assertRevokedToRequested(uint256 id, ITerritoryRegistry.TerritoryStatus from) internal {
        _revoke();
        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.VvbRemoved(id, vvbToken);
        if (from != ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED) {
            vm.expectEmit(address(registry));
            emit ITerritoryRegistry.StatusChanged(id, from, ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED);
        }
        vm.prank(stranger);
        registry.applyVvbRevocation(id);
        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertEq(uint256(t.status), uint256(ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED));
        assertEq(t.vvbTokenId, 0);
        assertEq(t.standardId, STANDARD_1);
    }

    function test_revocation_fromVvbRequested() public {
        _assertRevokedToRequested(_toVvbRequested(), ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED);
    }

    function test_revocation_fromUnderValidation() public {
        _assertRevokedToRequested(_toUnderValidation(), ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION);
    }

    function test_revocation_fromRevision() public {
        _assertRevokedToRequested(_toRevision(), ITerritoryRegistry.TerritoryStatus.REVISION);
    }

    function test_revocation_fromValidatedWithoutIssuances() public {
        uint256 id = _toValidated();
        _assertRevokedToRequested(id, ITerritoryRegistry.TerritoryStatus.VALIDATED);
        assertTrue(registry.getTerritory(id).standardPinned);
    }

    function test_revocation_fromValidatedWithIssuances_keepsValidated() public {
        uint256 id = _toValidated();
        vm.prank(issuanceManager);
        registry.recordIssuance(id);
        _revoke();
        vm.recordLogs();
        registry.applyVvbRevocation(id);
        assertEq(vm.getRecordedLogs().length, 1, "only VvbRemoved, no StatusChanged");
        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertEq(uint256(t.status), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED));
        assertEq(t.vvbTokenId, 0);
        assertEq(t.issuedVintages, 1);

        // new VVB of the same standard takes over, territory stays VALIDATED
        vm.prank(proponent);
        registry.reassignVvb(id, vvb2Token);
        assertEq(registry.getTerritory(id).vvbTokenId, vvb2Token);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED));
    }

    function test_revocation_revertsWhenStillAccredited() public {
        uint256 id = _toUnderValidation();
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.VvbStillAccredited.selector, id, vvbToken));
        registry.applyVvbRevocation(id);
    }

    function test_revocation_revertsWithoutVvb() public {
        uint256 id = _toVvbRequested();
        _revoke();
        registry.applyVvbRevocation(id);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NoVvbAssigned.selector, id));
        registry.applyVvbRevocation(id);
    }

    function test_revocation_forbiddenStatuses() public {
        _revoke();
        ITerritoryRegistry.TerritoryStatus[7] memory forbidden = [
            ITerritoryRegistry.TerritoryStatus.DRAFT,
            ITerritoryRegistry.TerritoryStatus.SUBMITTED,
            ITerritoryRegistry.TerritoryStatus.INVOICED,
            ITerritoryRegistry.TerritoryStatus.PAID,
            ITerritoryRegistry.TerritoryStatus.ONBOARDED,
            ITerritoryRegistry.TerritoryStatus.REJECTED,
            ITerritoryRegistry.TerritoryStatus.EXPIRED
        ];
        for (uint256 i; i < forbidden.length; ++i) {
            uint256 snap = vm.snapshotState();
            // drivers need the VVB accredited to reach later statuses
            if (!roles.isAccreditedVvb(vvbToken, STANDARD_1)) _accredit(vvbToken, STANDARD_1);
            uint256 id = _driveTo(forbidden[i]);
            _revoke();
            vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.InvalidStatus.selector, id, forbidden[i]));
            registry.applyVvbRevocation(id);
            vm.revertToState(snap);
        }
    }

    function test_noVvb_blocksVvbActions_allowsWithdraw() public {
        uint256 id = _toVvbRequested();
        _revoke();
        registry.applyVvbRevocation(id);

        vm.startPrank(vvb);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NoVvbAssigned.selector, id));
        registry.acceptValidation(id);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NoVvbAssigned.selector, id));
        registry.declineValidation(id, HASH);
        vm.stopPrank();

        vm.prank(proponent);
        registry.withdrawValidationRequest(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
    }

    function test_reassign_checks() public {
        uint256 id = _toUnderValidation();

        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(
                ITerritoryRegistry.InvalidStatus.selector, id, ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION
            )
        );
        registry.reassignVvb(id, vvb2Token);

        _revoke();
        registry.applyVvbRevocation(id);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.VvbNotAccredited.selector, vvbS2Token, STANDARD_1));
        registry.reassignVvb(id, vvbS2Token);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotTokenOwner.selector, proponentToken, stranger));
        registry.reassignVvb(id, vvb2Token);

        vm.expectEmit(address(registry));
        emit ITerritoryRegistry.VvbReassigned(id, vvb2Token);
        vm.prank(proponent);
        registry.reassignVvb(id, vvb2Token);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.VvbAlreadyAssigned.selector, id, vvb2Token));
        registry.reassignVvb(id, vvbToken);

        vm.prank(vvb2);
        registry.acceptValidation(id);
        assertEq(uint256(_status(id)), uint256(ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION));
    }

    function test_reassign_validatedWithVvbAssigned_reverts() public {
        uint256 id = _toValidated();
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.VvbAlreadyAssigned.selector, id, vvbToken));
        registry.reassignVvb(id, vvb2Token);
    }

    function test_reassign_expired_reverts() public {
        uint256 id = _toValidated();
        vm.prank(issuanceManager);
        registry.recordIssuance(id);
        _revoke();
        registry.applyVvbRevocation(id);
        vm.warp(registry.getTerritory(id).validUntil + 1);
        vm.prank(proponent);
        vm.expectRevert(
            abi.encodeWithSelector(
                ITerritoryRegistry.InvalidStatus.selector, id, ITerritoryRegistry.TerritoryStatus.EXPIRED
            )
        );
        registry.reassignVvb(id, vvb2Token);
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {IRoleRegistry} from "../../src/interfaces/IRoleRegistry.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";
import {Roles} from "../../src/libraries/Roles.sol";

/// @notice Role and accreditation lifecycle: every status x action, including forbidden ones.
contract RoleRegistryStateMachineTest is TerritoryRegistryBase {
    enum Action {
        APPLY,
        APPROVE,
        REJECT,
        REVOKE
    }

    uint256 internal token;

    function setUp() public override {
        super.setUp();
        token = _profile(stranger);
    }

    // allowed[status][action]
    function _allowed(IRoleRegistry.RoleStatus s, Action a) internal pure returns (bool, IRoleRegistry.RoleStatus) {
        if (a == Action.APPLY) {
            if (
                s == IRoleRegistry.RoleStatus.NONE || s == IRoleRegistry.RoleStatus.REJECTED
                    || s == IRoleRegistry.RoleStatus.REVOKED
            ) {
                return (true, IRoleRegistry.RoleStatus.APPLIED);
            }
        } else if (a == Action.APPROVE) {
            if (s == IRoleRegistry.RoleStatus.APPLIED) return (true, IRoleRegistry.RoleStatus.APPROVED);
        } else if (a == Action.REJECT) {
            if (s == IRoleRegistry.RoleStatus.APPLIED) return (true, IRoleRegistry.RoleStatus.REJECTED);
        } else if (a == Action.REVOKE) {
            if (s == IRoleRegistry.RoleStatus.APPROVED) return (true, IRoleRegistry.RoleStatus.REVOKED);
        }
        return (false, s);
    }

    function _roleTo(IRoleRegistry.RoleStatus s) internal {
        if (s == IRoleRegistry.RoleStatus.NONE) return;
        vm.prank(stranger);
        roles.applyForRole(token, Roles.EXPERT, HASH);
        vm.startPrank(admin);
        if (s == IRoleRegistry.RoleStatus.APPROVED) roles.approveRole(token, Roles.EXPERT);
        if (s == IRoleRegistry.RoleStatus.REJECTED) roles.rejectRole(token, Roles.EXPERT, HASH);
        if (s == IRoleRegistry.RoleStatus.REVOKED) {
            roles.approveRole(token, Roles.EXPERT);
            roles.revokeRole(token, Roles.EXPERT, HASH);
        }
        vm.stopPrank();
    }

    function _accTo(IRoleRegistry.RoleStatus s) internal {
        if (s == IRoleRegistry.RoleStatus.NONE) return;
        vm.prank(stranger);
        roles.applyForAccreditation(token, STANDARD_2, HASH);
        vm.startPrank(admin);
        if (s == IRoleRegistry.RoleStatus.APPROVED) roles.approveAccreditation(token, STANDARD_2);
        if (s == IRoleRegistry.RoleStatus.REJECTED) roles.rejectAccreditation(token, STANDARD_2, HASH);
        if (s == IRoleRegistry.RoleStatus.REVOKED) {
            roles.approveAccreditation(token, STANDARD_2);
            roles.revokeAccreditation(token, STANDARD_2, HASH);
        }
        vm.stopPrank();
    }

    function test_roleMatrix() public {
        for (uint256 si; si <= uint256(IRoleRegistry.RoleStatus.REVOKED); ++si) {
            for (uint256 ai; ai <= uint256(Action.REVOKE); ++ai) {
                uint256 snap = vm.snapshotState();
                IRoleRegistry.RoleStatus s = IRoleRegistry.RoleStatus(si);
                _roleTo(s);
                assertEq(uint256(roles.roleStatus(token, Roles.EXPERT)), si);
                bytes memory data;
                address actor = admin;
                Action a = Action(ai);
                if (a == Action.APPLY) {
                    actor = stranger;
                    data = abi.encodeCall(IRoleRegistry.applyForRole, (token, Roles.EXPERT, HASH));
                } else if (a == Action.APPROVE) {
                    data = abi.encodeCall(IRoleRegistry.approveRole, (token, Roles.EXPERT));
                } else if (a == Action.REJECT) {
                    data = abi.encodeCall(IRoleRegistry.rejectRole, (token, Roles.EXPERT, HASH));
                } else {
                    data = abi.encodeCall(IRoleRegistry.revokeRole, (token, Roles.EXPERT, HASH));
                }
                vm.prank(actor);
                (bool ok, bytes memory ret) = address(roles).call(data);
                (bool allowed, IRoleRegistry.RoleStatus to) = _allowed(s, a);
                assertEq(ok, allowed, string.concat("role s=", vm.toString(si), " a=", vm.toString(ai)));
                if (ok) {
                    assertEq(uint256(roles.roleStatus(token, Roles.EXPERT)), uint256(to));
                    assertEq(roles.hasRole(token, Roles.EXPERT), to == IRoleRegistry.RoleStatus.APPROVED);
                } else {
                    assertEq(bytes4(ret), IRoleRegistry.InvalidRoleStatus.selector);
                }
                vm.revertToState(snap);
            }
        }
    }

    function test_accreditationMatrix() public {
        for (uint256 si; si <= uint256(IRoleRegistry.RoleStatus.REVOKED); ++si) {
            for (uint256 ai; ai <= uint256(Action.REVOKE); ++ai) {
                uint256 snap = vm.snapshotState();
                IRoleRegistry.RoleStatus s = IRoleRegistry.RoleStatus(si);
                _accTo(s);
                bytes memory data;
                address actor = admin;
                Action a = Action(ai);
                if (a == Action.APPLY) {
                    actor = stranger;
                    data = abi.encodeCall(IRoleRegistry.applyForAccreditation, (token, STANDARD_2, HASH));
                } else if (a == Action.APPROVE) {
                    data = abi.encodeCall(IRoleRegistry.approveAccreditation, (token, STANDARD_2));
                } else if (a == Action.REJECT) {
                    data = abi.encodeCall(IRoleRegistry.rejectAccreditation, (token, STANDARD_2, HASH));
                } else {
                    data = abi.encodeCall(IRoleRegistry.revokeAccreditation, (token, STANDARD_2, HASH));
                }
                vm.prank(actor);
                (bool ok, bytes memory ret) = address(roles).call(data);
                (bool allowed, IRoleRegistry.RoleStatus to) = _allowed(s, a);
                assertEq(ok, allowed, string.concat("acc s=", vm.toString(si), " a=", vm.toString(ai)));
                if (ok) {
                    assertEq(uint256(roles.accreditationStatus(token, STANDARD_2)), uint256(to));
                    assertEq(roles.isAccreditedVvb(token, STANDARD_2), to == IRoleRegistry.RoleStatus.APPROVED);
                } else {
                    assertEq(bytes4(ret), IRoleRegistry.InvalidAccreditationStatus.selector);
                }
                vm.revertToState(snap);
            }
        }
    }

    function test_accreditationIsPerStandard() public {
        _accTo(IRoleRegistry.RoleStatus.APPROVED);
        assertTrue(roles.isAccreditedVvb(token, STANDARD_2));
        assertFalse(roles.isAccreditedVvb(token, STANDARD_1));
    }

    function test_applyChecks() public {
        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotTokenOwner.selector, token, proponent));
        roles.applyForRole(token, Roles.EXPERT, HASH);

        bytes32 unknown = keccak256("CarbonCore.Role.GOVERNMENT");
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IRoleRegistry.UnknownRole.selector, unknown));
        roles.applyForRole(token, unknown, HASH);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IRoleRegistry.UnknownStandard.selector, STANDARD_INACTIVE));
        roles.applyForAccreditation(token, STANDARD_INACTIVE, HASH);

        vm.prank(proponent);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotTokenOwner.selector, token, proponent));
        roles.applyForAccreditation(token, STANDARD_1, HASH);
    }

    function test_decisions_adminOnly() public {
        _roleTo(IRoleRegistry.RoleStatus.NONE);
        vm.prank(stranger);
        roles.applyForRole(token, Roles.EXPERT, HASH);
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        roles.approveRole(token, Roles.EXPERT);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        roles.rejectRole(token, Roles.EXPERT, HASH);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        roles.revokeRole(token, Roles.EXPERT, HASH);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        roles.approveAccreditation(token, STANDARD_1);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        roles.rejectAccreditation(token, STANDARD_1, HASH);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        roles.revokeAccreditation(token, STANDARD_1, HASH);
        vm.stopPrank();
    }
}

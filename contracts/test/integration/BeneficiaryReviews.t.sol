// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {MarketBase} from "../utils/MarketBase.sol";
import {IRetirementRegistry} from "../../src/interfaces/IRetirementRegistry.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {Roles} from "../../src/libraries/Roles.sol";

contract BeneficiaryReviewsTest is MarketBase {
    uint256 private id;
    uint256 private vintage;
    IVintageToken private asset;
    bytes32 private source = keccak256("Registry / 42 / rev 1");

    function setUp() public override {
        super.setUp();
        (, vintage, asset) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        asset.transfer(buyer, 80 * T);
        vm.prank(buyer);
        id = retirements.retire(buyerToken, address(asset), T, "Example Org", HASH);
    }

    function test_annotationHistoryLeavesReceiptAndCoverageAlone() public {
        bytes32 original = keccak256(abi.encode(retirements.getRetirement(id)));
        assertEq(retirements.beneficiaryReview(id).revision, 0);
        vm.startPrank(vvb);
        retirements.reviewBeneficiary(id, 0, "Example Org", source);
        IRetirementRegistry.BeneficiaryReview memory r = retirements.beneficiaryReview(id);
        assertEq(uint8(r.status), uint8(IRetirementRegistry.NameStatus.VERIFIED));
        assertEq(r.sourceHash, source);
        assertEq(r.vvbTokenId, vvbToken);
        assertEq(r.reviewer, vvb);
        vm.expectRevert(abi.encodeWithSelector(IRetirementRegistry.StaleReview.selector, 0, 1));
        retirements.disputeBeneficiary(id, 0, HASH);
        retirements.disputeBeneficiary(id, 1, HASH);
        r = retirements.beneficiaryReview(id);
        assertEq(uint8(r.status), uint8(IRetirementRegistry.NameStatus.DISPUTED));
        assertEq(r.organisation, "");
        vintages.correctVolume(vintage, 915, HASH);
        bytes32 revised = keccak256("Registry / 42 / rev 2");
        retirements.reviewBeneficiary(id, 2, "Example Org Ltd", revised);
        vm.stopPrank();
        r = retirements.beneficiaryReview(id);
        assertEq(uint8(r.status), uint8(IRetirementRegistry.NameStatus.CORRECTED));
        assertEq(r.organisation, "Example Org Ltd");
        assertEq(r.revision, 3);
        assertEq(r.sourceHash, revised);
        assertEq(keccak256(abi.encode(retirements.getRetirement(id))), original);
        assertEq(retirements.retirementCount(), 1);
        assertEq(retirements.retiredAmount(vintage), T);
        assertEq(asset.totalSupply(), 999 * T);
        assertFalse(vintages.isRetirable(vintage));
    }

    function test_noSelfApprovalOrRevokedVvb() public {
        address[4] memory callers = [buyer, proponent, admin, vvb2];
        for (uint256 i; i < callers.length; ++i) {
            vm.prank(callers[i]);
            vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
            retirements.reviewBeneficiary(id, 0, "Example Org", source);
        }
        _grantRole(vvbToken, Roles.BUYER);
        vm.prank(proponent);
        asset.transfer(vvb, T);
        vm.startPrank(vvb);
        uint256 self = retirements.retire(vvbToken, address(asset), T, "VVB", HASH);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        retirements.reviewBeneficiary(self, 0, "VVB", source);
        vm.stopPrank();
        _revokeAccreditation(vvbToken, STANDARD_1);
        vm.prank(vvb);
        vm.expectRevert(IRetirementRegistry.ReviewNotAllowed.selector);
        retirements.disputeBeneficiary(id, 0, source);
        assertEq(retirements.beneficiaryReview(id).revision, 0);
    }

    function test_noMissingReceiptOrBlankSourceOrInvalidLabel() public {
        vm.startPrank(vvb);
        vm.expectRevert(abi.encodeWithSelector(IRetirementRegistry.RetirementNotFound.selector, id + 1));
        retirements.reviewBeneficiary(id + 1, 0, "Example Org", source);
        vm.expectRevert(IRetirementRegistry.EmptyHash.selector);
        retirements.disputeBeneficiary(id, 0, bytes32(0));
        vm.expectRevert(IRetirementRegistry.InvalidOrganisation.selector);
        retirements.reviewBeneficiary(id, 0, " ", source);
        vm.expectRevert(IRetirementRegistry.InvalidOrganisation.selector);
        retirements.reviewBeneficiary(id, 0, "Example\nOrg", source);
        vm.expectRevert(IRetirementRegistry.InvalidOrganisation.selector);
        retirements.reviewBeneficiary(id, 0, string(new bytes(257)), source);
        vm.stopPrank();
        assertEq(retirements.beneficiaryReview(id).revision, 0);
    }
}

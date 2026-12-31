// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {IReferenceRegistry} from "../../src/interfaces/IReferenceRegistry.sol";
import {IStandardsRegistry} from "../../src/interfaces/IStandardsRegistry.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ReferenceRegistry} from "../../src/registry/ReferenceRegistry.sol";
import {ReferenceStore} from "../../src/registry/ReferenceStore.sol";
import {ModuleBase} from "../../src/base/ModuleBase.sol";

contract ReferenceAndStandardsTest is TerritoryRegistryBase {
    // --- ReferenceRegistry ---

    function test_ref_adminOnly() public {
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        refs.setDocumentType(50, true, "x");
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        refs.setOnboardingDocumentTypes(new uint256[](0));
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        refs.setStablecoin(address(1), true);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        refs.setTreasury(address(1));
        vm.stopPrank();
    }

    function test_ref_documentTypes() public {
        vm.startPrank(admin);
        vm.expectRevert(IReferenceRegistry.ZeroId.selector);
        refs.setDocumentType(0, true, "zero");
        vm.expectEmit(address(refs));
        emit IReferenceRegistry.DocumentTypeSet(50, true, "New");
        refs.setDocumentType(50, true, "New");
        assertTrue(refs.isDocumentType(50));
        refs.setDocumentType(50, false, "New");
        assertFalse(refs.isDocumentType(50));

        uint256[] memory ids = new uint256[](2);
        ids[0] = DOC_GEOMETRY;
        ids[1] = 50;
        vm.expectRevert(abi.encodeWithSelector(IReferenceRegistry.InactiveDocumentType.selector, 50));
        refs.setOnboardingDocumentTypes(ids);
        vm.stopPrank();
        assertEq(refs.onboardingDocumentTypes().length, 2);
        assertEq(refs.onboardingDocumentTypes()[0], DOC_GEOMETRY);
    }

    function test_ref_stablecoinAndTreasury() public {
        vm.startPrank(admin);
        vm.expectRevert(IReferenceRegistry.ZeroAddress.selector);
        refs.setStablecoin(address(0), true);
        refs.setStablecoin(address(usd), false);
        assertFalse(refs.isAcceptedStablecoin(address(usd)));
        vm.expectRevert(IReferenceRegistry.ZeroAddress.selector);
        refs.setTreasury(address(0));
        address t2 = makeAddr("t2");
        vm.expectEmit(address(refs));
        emit IReferenceRegistry.TreasurySet(treasury, t2);
        refs.setTreasury(t2);
        vm.stopPrank();
        assertEq(refs.treasury(), t2);
    }

    function test_ref_treasuryUnsetReverts() public {
        ReferenceRegistry fresh =
            new ReferenceRegistry(IAddressBook(address(book)), address(forwarder), ReferenceStore(address(0)));
        vm.expectRevert(IReferenceRegistry.TreasuryNotSet.selector);
        fresh.treasury();
    }

    // --- StandardsRegistry ---

    function test_std_adminOnly() public {
        vm.startPrank(stranger);
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        standards.setStandard(9, true, "x", new uint256[](0));
        vm.expectRevert(abi.encodeWithSelector(ModuleBase.NotAdmin.selector, stranger));
        standards.setMethodology(STANDARD_1, 9, true, "x");
        vm.stopPrank();
    }

    function test_std_setStandard() public {
        uint256[] memory bad = new uint256[](1);
        bad[0] = DOC_UNKNOWN;
        vm.startPrank(admin);
        vm.expectRevert(IStandardsRegistry.ZeroId.selector);
        standards.setStandard(0, true, "zero", new uint256[](0));
        vm.expectRevert(abi.encodeWithSelector(IStandardsRegistry.InactiveDocumentType.selector, DOC_UNKNOWN));
        standards.setStandard(9, true, "bad", bad);
        standards.setStandard(9, true, "nine", new uint256[](0));
        vm.stopPrank();
        assertTrue(standards.standardExists(9));
        assertTrue(standards.isActiveStandard(9));
        assertEq(standards.requiredDocumentTypes(9).length, 0);
        assertEq(standards.requiredDocumentTypes(STANDARD_1)[0], DOC_PDD_S1);
        assertTrue(standards.standardExists(STANDARD_INACTIVE));
        assertFalse(standards.isActiveStandard(STANDARD_INACTIVE));
    }

    function test_std_methodology() public {
        vm.startPrank(admin);
        vm.expectRevert(IStandardsRegistry.ZeroId.selector);
        standards.setMethodology(STANDARD_1, 0, true, "zero");
        vm.expectRevert(abi.encodeWithSelector(IStandardsRegistry.UnknownStandard.selector, 77));
        standards.setMethodology(77, 1, true, "x");
        standards.setMethodology(STANDARD_1, METHOD_S1, false, "off");
        vm.stopPrank();
        assertFalse(standards.isActiveMethodology(STANDARD_1, METHOD_S1));
        assertFalse(standards.isActiveMethodology(STANDARD_2, METHOD_S1));
        assertTrue(standards.isActiveMethodology(STANDARD_2, METHOD_S2));
    }

    function test_std_unknownStandardRequiredDocsReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IStandardsRegistry.UnknownStandard.selector, 77));
        standards.requiredDocumentTypes(77);
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {MarketBase} from "../utils/MarketBase.sol";
import {ReferenceStore} from "../../src/registry/ReferenceStore.sol";
import {ReferenceRegistry} from "../../src/registry/ReferenceRegistry.sol";
import {VintageRegistry} from "../../src/registry/VintageRegistry.sol";
import {IssuanceManager} from "../../src/issuance/IssuanceManager.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";

contract ContinuityTest is MarketBase {
    function test_switchAndRollbackShareOneHistory() public {
        (, uint256 v, IVintageToken token_) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        token_.transfer(buyer, 80 * T);
        ReferenceRegistry next = new ReferenceRegistry(book, address(forwarder), refs.store());
        ReferenceRegistry empty = new ReferenceRegistry(book, address(forwarder), ReferenceStore(address(0)));
        vm.startPrank(admin);
        vm.expectRevert(abi.encodeWithSelector(IAddressBook.IncompatibleModule.selector, address(empty)));
        book.replaceReferenceRegistry(address(refs), address(empty));
        book.replaceReferenceRegistry(address(refs), address(next));
        next.setDocumentType(47, true, "Type 47");
        assertEq(next.treasury(), treasury);
        assertTrue(next.isAcceptedStablecoin(address(usd)));
        vm.expectRevert(abi.encodeWithSelector(ReferenceStore.InactiveRegistry.selector, address(refs)));
        refs.setDocumentType(48, true, "stale");
        book.replaceReferenceRegistry(address(next), address(refs));
        refs.setDocumentType(48, true, "Type 48");
        vm.stopPrank();
        assertTrue(refs.isDocumentType(47));
        assertTrue(refs.isDocumentType(48));
        assertEq(book.getModule(ModuleKeys.REFERENCE_REGISTRY), address(refs));
        vm.prank(buyer);
        retirements.retire(buyerToken, address(token_), 80 * T, "Acme", HASH);
        assertEq(token_.totalSupply() + retirements.retiredAmount(v), 1_000 * T);
    }

    function _pair() private returns (address reg, address mgr) {
        reg = address(new VintageRegistry(book, address(forwarder)));
        mgr = address(new IssuanceManager(book, address(forwarder), address(tokenImpl), NAME_PREFIX, SYMBOL_PREFIX));
    }

    function _blocked(address expected, address reg, address mgr) private {
        vm.startPrank(admin);
        vm.expectRevert(abi.encodeWithSelector(IAddressBook.ModuleHasHistory.selector, expected));
        book.replaceIssuanceModules(address(vintages), address(issuance), reg, mgr);
        vm.stopPrank();
        assertEq(book.getModule(ModuleKeys.VINTAGE_REGISTRY), address(vintages));
        assertEq(book.getModule(ModuleKeys.ISSUANCE_MANAGER), address(issuance));
    }

    function test_nameBetweenPreparationAndCommitClosesSwitch() public {
        (address reg, address mgr) = _pair();
        _validatedFor(ITerritoryRegistry.Article6Mode.NONE);
        assertEq(vintages.vintageCount(), 0);
        _blocked(address(issuance), reg, mgr);
    }

    function test_earlierCreditDecisionPreservedBeforeFirstVintage() public {
        vm.warp(1_798_588_800);
        (address reg, address mgr) = _pair();
        uint256 id = _toUnderValidation();
        vm.startPrank(vvb);
        registry.validate(
            id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, uint64(block.timestamp) + TERM, true, HASH
        );
        vintages.setCreditingStart(id, 1_767_225_600, HASH);
        vm.stopPrank();
        _blocked(address(vintages), reg, mgr);
        assertEq(vintages.creditingStartOf(id), 1_767_225_600);
    }

    function test_noLateSwitchOnceIssuanceExists() public {
        (address reg, address mgr) = _pair();
        _issuedVintage(1_000, 1_000);
        _blocked(address(vintages), reg, mgr);
    }

    function test_bothPointersOrNeither() public {
        (address reg, address mgr) = _pair();
        (address reg2, address mgr2) = _pair();
        vm.startPrank(admin);
        book.replaceIssuanceModules(address(vintages), address(issuance), reg, mgr);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAddressBook.StaleModule.selector, ModuleKeys.VINTAGE_REGISTRY, address(vintages), reg
            )
        );
        book.replaceIssuanceModules(address(vintages), address(issuance), reg2, mgr2);
        vm.expectRevert(abi.encodeWithSelector(IAddressBook.AlreadyRegistered.selector, ModuleKeys.ISSUANCE_MANAGER));
        book.setModule(ModuleKeys.ISSUANCE_MANAGER, mgr2);
        vm.stopPrank();
        assertEq(book.getModule(ModuleKeys.VINTAGE_REGISTRY), reg);
        assertEq(book.getModule(ModuleKeys.ISSUANCE_MANAGER), mgr);
    }

    function test_receiptPermanentCorrectionBlocksUntilConfirmed() public {
        (uint256 territory, uint256 v, IVintageToken t) = _issuedVintage(1_000, 1_000);
        vm.prank(proponent);
        t.transfer(buyer, 200 * T);
        vm.prank(buyer);
        uint256 receipt = retirements.retire(buyerToken, address(t), 100 * T, "Acme", HASH);
        bytes32 original = keccak256(abi.encode(retirements.getRetirement(receipt)));
        vm.prank(vvb);
        vintages.correctVolume(v, 600, HASH);
        assertEq(vintages.getVintage(v).shortfallTonnes, 400);
        vm.expectRevert();
        vm.prank(buyer);
        retirements.retire(buyerToken, address(t), T, "Acme", HASH);
        assertEq(retirements.retirementCount(), 1);
        vm.prank(vvb);
        issuance.reverse(territory, 360, HASH);
        assertEq(vintages.getVintage(v).shortfallTonnes, 40);
        assertFalse(vintages.isRetirable(v));
        vm.prank(vvb);
        issuance.reverse(territory, 40, HASH);
        assertEq(vintages.getVintage(v).shortfallTonnes, 0);
        assertFalse(vintages.isRetirable(v));
        vintages.confirmCoverage(v);
        assertTrue(vintages.isRetirable(v));
        vm.prank(buyer);
        retirements.retire(buyerToken, address(t), T, "Acme", HASH);
        assertEq(retirements.retirementCount(), 2);
        assertEq(keccak256(abi.encode(retirements.getRetirement(receipt))), original);
        assertEq(t.totalSupply() + retirements.retiredAmount(v), 600 * T);
    }
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {IInvoiceManager} from "../../src/interfaces/IInvoiceManager.sol";
import {Roles} from "../../src/libraries/Roles.sol";

/// @notice End-to-end with real modules only: profile -> role -> territory -> stablecoin
///         onboarding -> VVB validation -> expiry -> revalidation by another VVB.
contract OnboardingToValidationTest is TerritoryRegistryBase {
    function test_fullFlow() public {
        address owner = makeAddr("landowner");
        uint256 token = _profile(owner);
        _grantRole(token, Roles.PROPONENT);
        usd.mint(owner, FEE);

        vm.startPrank(owner);
        uint256 id = registry.createTerritory(token, GEOMETRY);
        registry.addDocument(id, DOC_GEOMETRY, HASH, URI);
        registry.addDocument(id, DOC_TITLE, HASH, URI);
        registry.submit(id);
        vm.stopPrank();

        vm.prank(admin);
        uint256 invoiceId = invoices.issueOnboardingInvoice(id, address(usd), FEE, HASH);

        vm.startPrank(owner);
        usd.approve(address(invoices), FEE);
        invoices.payWithStablecoin(invoiceId, FEE);
        assertEq(uint256(registry.statusOf(id)), uint256(ITerritoryRegistry.TerritoryStatus.ONBOARDED));
        registry.addDocument(id, DOC_PDD_S1, HASH, URI);
        registry.requestValidation(id, vvbToken, STANDARD_1);
        vm.stopPrank();

        vm.startPrank(vvb);
        registry.acceptValidation(id);
        registry.validate(
            id, METHOD_S1, ITerritoryRegistry.Article6Mode.ARTICLE_6_2, uint64(block.timestamp + 30 days), true, HASH
        );
        vm.stopPrank();
        assertEq(uint256(registry.statusOf(id)), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED));

        vm.warp(block.timestamp + 30 days + 1);
        assertEq(uint256(registry.statusOf(id)), uint256(ITerritoryRegistry.TerritoryStatus.EXPIRED));

        vm.prank(owner);
        registry.requestValidation(id, vvb2Token, STANDARD_1);
        vm.startPrank(vvb2);
        registry.acceptValidation(id);
        registry.validate(
            id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, uint64(block.timestamp + 365 days), true, HASH
        );
        vm.stopPrank();

        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        assertEq(uint256(t.status), uint256(ITerritoryRegistry.TerritoryStatus.VALIDATED));
        assertEq(t.vvbTokenId, vvb2Token);
        assertEq(t.standardId, STANDARD_1);
        assertEq(usd.balanceOf(treasury), FEE);
        assertEq(uint256(invoices.getInvoice(invoiceId).status), uint256(IInvoiceManager.InvoiceStatus.CONFIRMED));
    }
}

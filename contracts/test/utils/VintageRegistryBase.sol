// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {TerritoryRegistryBase} from "./TerritoryRegistryBase.sol";
import {VintageRegistry} from "../../src/registry/VintageRegistry.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";

abstract contract VintageRegistryBase is TerritoryRegistryBase {
    uint64 internal constant YEAR = 365 days;
    uint64 internal constant TERM = 3 * YEAR;
    uint64 internal constant LEAD = 60 days;
    uint64 internal constant OFFSET = 30 days;
    uint256 internal constant TONNES = 1_000;
    uint16 internal constant BUFFER_BPS = 1_500;
    address internal token = makeAddr("vintageToken");

    VintageRegistry internal vintages;

    function setUp() public virtual override {
        super.setUp();
        vintages = new VintageRegistry(IAddressBook(address(book)), address(forwarder));
        vm.startPrank(admin);
        book.setModule(ModuleKeys.VINTAGE_REGISTRY, address(vintages));
        refs.setIssuanceLeadTime(LEAD);
        vm.stopPrank();
    }

    /// @dev Validated territory with a 3-year term starting now.
    function _validatedFor(ITerritoryRegistry.Article6Mode mode) internal returns (uint256 id) {
        id = _toUnderValidation();
        vm.prank(vvb);
        registry.validate(id, METHOD_S1, mode, uint64(block.timestamp) + TERM, true, HASH);
    }

    /// @dev First forecast period start: OFFSET after validation (inside the lead window).
    function _firstStart(uint256 id) internal view returns (uint64) {
        return _validFrom(id) + OFFSET;
    }

    function _validFrom(uint256 id) internal view returns (uint64) {
        return registry.getTerritory(id).validFrom;
    }

    function _submit(uint256 id, uint64 start) internal returns (uint256 vintageId) {
        vm.prank(proponent);
        vintageId = vintages.submitReport(id, start, HASH, URI);
    }

    function _vStatus(uint256 vintageId) internal view returns (IVintageRegistry.VintageStatus) {
        return vintages.statusOf(vintageId);
    }

    /// @dev Drives a fresh vintage of a fresh territory with the given Article 6 mode.
    function _vintageTo(IVintageRegistry.VintageStatus s, ITerritoryRegistry.Article6Mode mode)
        internal
        returns (uint256 vintageId)
    {
        uint256 id = _validatedFor(mode);
        vintageId = _submit(id, _firstStart(id));
        if (s == IVintageRegistry.VintageStatus.REPORT_SUBMITTED) return vintageId;
        vm.prank(vvb);
        vintages.startVerification(vintageId);
        if (s == IVintageRegistry.VintageStatus.UNDER_VERIFICATION) return vintageId;
        if (s == IVintageRegistry.VintageStatus.REVISION) {
            vm.prank(vvb);
            vintages.requestRevision(vintageId, HASH);
            return vintageId;
        }
        if (s == IVintageRegistry.VintageStatus.REJECTED) {
            vm.prank(vvb);
            vintages.reject(vintageId, HASH);
            return vintageId;
        }
        vm.prank(vvb);
        vintages.authorize(vintageId, TONNES, BUFFER_BPS);
        if (s == IVintageRegistry.VintageStatus.AUTHORIZED) return vintageId;
        if (mode != ITerritoryRegistry.Article6Mode.NONE) {
            vm.prank(admin);
            vintages.attestArticle6(vintageId, HASH, true);
            if (s == IVintageRegistry.VintageStatus.ART6_ATTESTED) return vintageId;
        }
        vm.prank(issuanceManager);
        vintages.markIssued(vintageId, token);
        if (s == IVintageRegistry.VintageStatus.ISSUED) return vintageId;

        vm.warp(vintages.getVintage(vintageId).periodEnd);
        vm.prank(proponent);
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        if (s == IVintageRegistry.VintageStatus.MONITORING_SUBMITTED) return vintageId;
        vm.startPrank(vvb);
        if (s == IVintageRegistry.VintageStatus.MONITORING_REVISION) {
            vintages.requestMonitoringRevision(vintageId, HASH);
        } else if (s == IVintageRegistry.VintageStatus.SHORTFALL) {
            vintages.verifyMonitoring(vintageId, TONNES - 100);
        } else if (s == IVintageRegistry.VintageStatus.VERIFIED) {
            vintages.verifyMonitoring(vintageId, TONNES);
        } else {
            revert("unsupported vintage status");
        }
        vm.stopPrank();
    }
}

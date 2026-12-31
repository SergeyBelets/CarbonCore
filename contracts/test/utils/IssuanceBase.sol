// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {VintageRegistryBase} from "./VintageRegistryBase.sol";
import {VintageToken} from "../../src/issuance/VintageToken.sol";
import {IssuanceManager} from "../../src/issuance/IssuanceManager.sol";
import {IVintageToken} from "../../src/interfaces/IVintageToken.sol";
import {IVintageRegistry} from "../../src/interfaces/IVintageRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";

/// @dev Same fixture as VintageRegistryBase, but ISSUANCE_MANAGER is the real IssuanceManager.
abstract contract IssuanceBase is VintageRegistryBase {
    uint256 internal constant T = 1e18;
    string internal constant NAME_PREFIX = "Test";
    string internal constant SYMBOL_PREFIX = "TT";

    VintageToken internal tokenImpl;
    IssuanceManager internal issuance;
    address internal buyer = makeAddr("buyer");

    function _stubIssuance() internal pure override returns (bool) {
        return false;
    }

    function setUp() public virtual override {
        super.setUp();
        tokenImpl = new VintageToken(IAddressBook(address(book)), address(forwarder));
        issuance = new IssuanceManager(
            IAddressBook(address(book)), address(forwarder), address(tokenImpl), NAME_PREFIX, SYMBOL_PREFIX
        );
        vm.startPrank(admin);
        book.setModule(ModuleKeys.ISSUANCE_MANAGER, address(issuance));
        vm.stopPrank();
        issuanceManager = address(issuance);
    }

    /// @dev Validated territory named "Area <id>".
    function _validatedFor(ITerritoryRegistry.Article6Mode mode) internal virtual override returns (uint256 id) {
        id = super._validatedFor(mode);
        vm.prank(vvb);
        issuance.setTerritoryName(id, string.concat("Area ", vm.toString(id)));
    }

    /// @dev Authorized (and attested for 6.x) vintage on territory `id`, period starting at `start`.
    function _authorized(uint256 id, uint64 start, uint256 tonnes, uint16 bps, ITerritoryRegistry.Article6Mode mode)
        internal
        returns (uint256 vintageId)
    {
        vintageId = _submit(id, start);
        vm.startPrank(vvb);
        vintages.startVerification(vintageId);
        vintages.authorize(vintageId, tonnes, bps, uint64(block.timestamp));
        vm.stopPrank();
        if (mode != ITerritoryRegistry.Article6Mode.NONE) {
            vm.prank(admin);
            vintages.attestArticle6(vintageId, HASH, true);
        }
    }

    function _issue(uint256 vintageId) internal returns (IVintageToken token) {
        vm.prank(proponent);
        token = IVintageToken(issuance.issue(vintageId));
    }

    /// @dev Fresh territory (mode NONE) with one issued vintage.
    function _issuedVintage(uint256 tonnes, uint16 bps)
        internal
        returns (uint256 id, uint256 vintageId, IVintageToken token)
    {
        id = _validatedFor(ITerritoryRegistry.Article6Mode.NONE);
        vintageId = _authorized(id, _firstStart(id), tonnes, bps, ITerritoryRegistry.Article6Mode.NONE);
        token = _issue(vintageId);
    }

    /// @dev Final verification after the period of an issued vintage with the given actual tonnes.
    function _verify(uint256 vintageId, uint256 actualTonnes) internal {
        vm.warp(vintages.getVintage(vintageId).periodEnd);
        vm.prank(proponent);
        vintages.submitMonitoringReport(vintageId, HASH, URI);
        vm.prank(vvb);
        vintages.verifyMonitoring(vintageId, actualTonnes);
    }
}

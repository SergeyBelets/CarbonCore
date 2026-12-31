// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ExecutionControl} from "./ExecutionControl.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";

import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {ReferenceRegistry} from "../registry/ReferenceRegistry.sol";
import {VintageRegistry} from "../registry/VintageRegistry.sol";
import {IssuanceManager} from "../issuance/IssuanceManager.sol";

/// @title AddressBook
/// @notice Single on-chain registry of module addresses. The owner is the Admin Safe.
///         Modules resolve each other only through this contract, which keeps the door open
///         for future upgrades without enabling proxies today.
contract AddressBook is IAddressBook, ExecutionControl {
    constructor(address adminSafe, bool localFixture) ExecutionControl(adminSafe, localFixture) {}

    /// @inheritdoc IAddressBook
    function admin() external view returns (address) {
        return owner();
    }

    /// @inheritdoc IAddressBook
    function getModule(bytes32 key) external view returns (address module) {
        module = _modules[key];
        if (module == address(0)) revert ModuleNotSet(key);
    }

    /// @inheritdoc IAddressBook
    function setModule(bytes32 key, address module) external onlyOwner {
        if (module == address(0)) revert ZeroAddress();
        if (_modules[key] != address(0)) revert AlreadyRegistered(key);
        _set(key, module);
    }

    /// @inheritdoc IAddressBook
    function replaceReferenceRegistry(address expected, address next) external onlyOwner {
        _check(ModuleKeys.REFERENCE_REGISTRY, expected, next);
        if (address(ReferenceRegistry(expected).store()) != address(ReferenceRegistry(next).store())) {
            revert IncompatibleModule(next);
        }
        _set(ModuleKeys.REFERENCE_REGISTRY, next);
    }

    /// @inheritdoc IAddressBook
    function replaceIssuanceModules(
        address expectedRegistry,
        address expectedManager,
        address registry,
        address manager
    ) external onlyOwner {
        _check(ModuleKeys.VINTAGE_REGISTRY, expectedRegistry, registry);
        _check(ModuleKeys.ISSUANCE_MANAGER, expectedManager, manager);
        if (IssuanceManager(expectedManager).tokenImplementation() != IssuanceManager(manager).tokenImplementation()) {
            revert IncompatibleModule(manager);
        }
        // Both sides must be pristine, including names and crediting-start decisions.
        // Perform every external read before changing either pointer.
        _empty(expectedRegistry, expectedManager);
        _empty(registry, manager);
        _set(ModuleKeys.VINTAGE_REGISTRY, registry);
        _set(ModuleKeys.ISSUANCE_MANAGER, manager);
    }

    function _empty(address registry, address manager) private view {
        if (VintageRegistry(registry).vintageCount() != 0 || VintageRegistry(registry).hasHistory()) {
            revert ModuleHasHistory(registry);
        }
        if (IssuanceManager(manager).hasHistory()) revert ModuleHasHistory(manager);
    }

    function _check(bytes32 key, address expected, address next) private view {
        address current = _modules[key];
        if (current == address(0)) revert ModuleNotSet(key);
        if (current != expected) revert StaleModule(key, expected, current);
        if (
            next == current || next.code.length == 0 || address(ModuleBase(next).addressBook()) != address(this)
                || ModuleBase(next).trustedForwarder() != ModuleBase(current).trustedForwarder()
        ) {
            revert IncompatibleModule(next);
        }
    }

    function _set(bytes32 key, address module) private {
        if (key == 0 || (moduleKeyOf[module] != 0 && moduleKeyOf[module] != key)) revert InvalidModuleKey();
        if (controlled) _lock();
        moduleKeyOf[module] = key;
        ++activation[module];
        address previous = _modules[key];
        // Re-enable a replacement (including a rollback) only after the next UTC boundary.
        if (previous != address(0) && controlled) sponsorshipFrom[module] = (block.timestamp / 1 days + 1) * 1 days;
        _modules[key] = module;
        emit ModuleSet(key, previous, module);
    }
}

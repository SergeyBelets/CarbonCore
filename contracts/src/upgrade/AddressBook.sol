// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";

/// @title AddressBook
/// @notice Single on-chain registry of module addresses. The owner is the Admin Safe.
///         Modules resolve each other only through this contract, which keeps the door open
///         for future upgrades without enabling proxies today.
contract AddressBook is IAddressBook, Ownable2Step {
    mapping(bytes32 key => address module) private _modules;

    constructor(address adminSafe) Ownable(adminSafe) {}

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
        address previous = _modules[key];
        _modules[key] = module;
        emit ModuleSet(key, previous, module);
    }
}

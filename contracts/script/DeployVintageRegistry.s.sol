// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Script} from "forge-std/Script.sol";
import {AddressBook} from "../src/upgrade/AddressBook.sol";
import {IAddressBook} from "../src/interfaces/IAddressBook.sol";
import {IVintageRegistry} from "../src/interfaces/IVintageRegistry.sol";
import {ModuleKeys} from "../src/libraries/ModuleKeys.sol";
import {VintageRegistry} from "../src/registry/VintageRegistry.sol";

/// @title DeployVintageRegistry
/// @notice Replaces the VintageRegistry module of an existing deployment. Only for a registry without
///         vintages: records are not migrated, so the script reverts when the current one has any.
/// @dev    Must be sent by the Admin (AddressBook owner). Parameters come from environment variables
///         set by `deploy-vintage-registry.mjs`; missing variables revert.
contract DeployVintageRegistry is Script {
    error NotAdmin(address sender, address admin);
    error VintagesExist(uint256 count);

    function run() external {
        AddressBook book = AddressBook(vm.envAddress("CARBONCORE_ADDRESS_BOOK"));
        address forwarder = vm.envAddress("CARBONCORE_FORWARDER");
        vm.startBroadcast();
        (, address sender,) = vm.readCallers();
        address registry = replace(book, forwarder, sender);
        vm.stopBroadcast();

        string memory k = "module";
        vm.serializeUint(k, "chainId", block.chainid);
        string memory json = vm.serializeAddress(k, "vintageRegistry", registry);
        vm.writeJson(json, vm.envString("CARBONCORE_DEPLOYMENT_OUT"));
    }

    function replace(AddressBook book, address forwarder, address sender) public returns (address registry) {
        if (sender != book.owner()) revert NotAdmin(sender, book.owner());
        uint256 count = IVintageRegistry(book.getModule(ModuleKeys.VINTAGE_REGISTRY)).vintageCount();
        if (count != 0) revert VintagesExist(count);
        registry = address(new VintageRegistry(IAddressBook(address(book)), forwarder));
        book.setModule(ModuleKeys.VINTAGE_REGISTRY, registry);
    }
}

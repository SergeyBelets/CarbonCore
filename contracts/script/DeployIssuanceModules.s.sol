// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Script} from "forge-std/Script.sol";
import {AddressBook} from "../src/upgrade/AddressBook.sol";
import {IAddressBook} from "../src/interfaces/IAddressBook.sol";
import {IVintageRegistry} from "../src/interfaces/IVintageRegistry.sol";
import {ModuleKeys} from "../src/libraries/ModuleKeys.sol";
import {IssuanceManager} from "../src/issuance/IssuanceManager.sol";
import {VintageRegistry} from "../src/registry/VintageRegistry.sol";

/// @title DeployIssuanceModules
/// @notice Replaces both issuance modules on compatible deployments with no vintage, name or credit history.
/// @dev    Must be sent by the Admin (AddressBook owner). Parameters come from environment variables
///         set by `deploy-issuance-modules.mjs`; missing variables revert.
contract DeployIssuanceModules is Script {
    error NotAdmin(address sender, address admin);
    error VintagesExist(uint256 count);

    function run() external {
        AddressBook book = AddressBook(vm.envAddress("CARBONCORE_ADDRESS_BOOK"));
        address forwarder = vm.envAddress("CARBONCORE_FORWARDER");
        require(block.chainid == vm.envUint("CARBONCORE_EXPECTED_CHAIN"), "wrong chain");
        require(
            book.getModule(ModuleKeys.VINTAGE_REGISTRY) == vm.envAddress("CARBONCORE_EXPECTED_REGISTRY")
                && book.getModule(ModuleKeys.ISSUANCE_MANAGER) == vm.envAddress("CARBONCORE_EXPECTED_MANAGER"),
            "unexpected issuance pair"
        );
        vm.startBroadcast();
        (, address sender,) = vm.readCallers();
        (address registry, address manager) = replace(
            book,
            forwarder,
            sender,
            vm.envString("CARBONCORE_TOKEN_NAME_PREFIX"),
            vm.envString("CARBONCORE_TOKEN_SYMBOL_PREFIX")
        );
        vm.stopBroadcast();

        string memory k = "module";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeAddress(k, "issuanceManager", manager);
        string memory json = vm.serializeAddress(k, "vintageRegistry", registry);
        vm.writeJson(json, vm.envString("CARBONCORE_DEPLOYMENT_OUT"));
    }

    function replace(
        AddressBook book,
        address forwarder,
        address sender,
        string memory tokenNamePrefix,
        string memory tokenSymbolPrefix
    ) public returns (address registry, address manager) {
        if (sender != book.owner()) revert NotAdmin(sender, book.owner());
        address currentRegistry = book.getModule(ModuleKeys.VINTAGE_REGISTRY);
        address currentManager = book.getModule(ModuleKeys.ISSUANCE_MANAGER);
        uint256 count = IVintageRegistry(currentRegistry).vintageCount();
        if (count != 0) revert VintagesExist(count);
        IAddressBook b = IAddressBook(address(book));
        address tokenImplementation = IssuanceManager(currentManager).tokenImplementation();
        registry = address(new VintageRegistry(b, forwarder));
        manager = address(new IssuanceManager(b, forwarder, tokenImplementation, tokenNamePrefix, tokenSymbolPrefix));
        book.replaceIssuanceModules(currentRegistry, currentManager, registry, manager);
    }
}

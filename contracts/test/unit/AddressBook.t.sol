// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {AddressBook} from "../../src/upgrade/AddressBook.sol";
import {IAddressBook} from "../../src/interfaces/IAddressBook.sol";
import {ModuleKeys} from "../../src/libraries/ModuleKeys.sol";

contract AddressBookTest is Test {
    address internal admin = makeAddr("admin");
    address internal newAdmin = makeAddr("newAdmin");
    address internal module = makeAddr("module");
    AddressBook internal book;

    function setUp() public {
        book = new AddressBook(admin, true);
    }

    function test_admin() public view {
        assertEq(book.admin(), admin);
    }

    function test_getModule_unsetReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IAddressBook.ModuleNotSet.selector, ModuleKeys.TERRITORY_REGISTRY));
        book.getModule(ModuleKeys.TERRITORY_REGISTRY);
    }

    function test_setModule() public {
        vm.expectEmit(address(book));
        emit IAddressBook.ModuleSet(ModuleKeys.TERRITORY_REGISTRY, address(0), module);
        vm.prank(admin);
        book.setModule(ModuleKeys.TERRITORY_REGISTRY, module);
        assertEq(book.getModule(ModuleKeys.TERRITORY_REGISTRY), module);

        address replacement = makeAddr("replacement");
        vm.expectRevert(abi.encodeWithSelector(IAddressBook.AlreadyRegistered.selector, ModuleKeys.TERRITORY_REGISTRY));
        vm.prank(admin);
        book.setModule(ModuleKeys.TERRITORY_REGISTRY, replacement);
        assertEq(book.getModule(ModuleKeys.TERRITORY_REGISTRY), module);
    }

    function test_setModule_onlyAdmin() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        book.setModule(ModuleKeys.TERRITORY_REGISTRY, module);
    }

    function test_setModule_zeroReverts() public {
        vm.prank(admin);
        vm.expectRevert(IAddressBook.ZeroAddress.selector);
        book.setModule(ModuleKeys.TERRITORY_REGISTRY, address(0));
    }

    function test_twoStepAdminTransfer() public {
        vm.prank(admin);
        book.transferOwnership(newAdmin);
        assertEq(book.admin(), admin, "not transferred until accepted");
        vm.prank(newAdmin);
        book.acceptOwnership();
        assertEq(book.admin(), newAdmin);
    }

    function test_constructor_zeroAdminReverts() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new AddressBook(address(0), false);
    }
}

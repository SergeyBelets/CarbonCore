// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IRetirementRegistry} from "../interfaces/IRetirementRegistry.sol";
import {IIssuanceManager} from "../interfaces/IIssuanceManager.sol";
import {IVintageToken} from "../interfaces/IVintageToken.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";

/// @title RetirementRegistry
/// @notice Retirement: burns the caller's unlocked vintage tokens and records beneficiary, purpose,
///         amount, vintage and the corresponding-adjustment flag. Only VERIFIED vintages are retirable.
contract RetirementRegistry is IRetirementRegistry, ModuleBase {
    /// @custom:storage-location erc7201:carboncore.storage.RetirementRegistry
    struct RetirementRegistryStorage {
        uint256 retirementCount;
        mapping(uint256 retirementId => Retirement) retirements;
        mapping(uint256 vintageId => uint256 amount) retiredAmount;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.RetirementRegistry")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x485d85fc3b9de7eb89ef96301e7e404be308fcd36a5997bd57baf50e78c6f700;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    /// @inheritdoc IRetirementRegistry
    function retire(
        uint256 participantTokenId,
        address token,
        uint256 amount,
        string calldata beneficiary,
        bytes32 purposeHash
    ) external returns (uint256 retirementId) {
        _requireTokenOwner(participantTokenId);
        if (!IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY)).hasRole(participantTokenId, Roles.BUYER)) {
            revert MissingRole(participantTokenId, Roles.BUYER);
        }
        uint256 vintageId = IIssuanceManager(_module(ModuleKeys.ISSUANCE_MANAGER)).vintageOfToken(token);
        if (vintageId == 0) revert NotVintageToken(token);
        if (amount == 0) revert ZeroAmount();
        if (bytes(beneficiary).length == 0) revert EmptyBeneficiary();
        if (purposeHash == bytes32(0)) revert EmptyHash();

        address holder = _msgSender();
        IVintageToken.Metadata memory m = IVintageToken(token).metadata();
        RetirementRegistryStorage storage $ = _storage();
        retirementId = ++$.retirementCount;
        $.retirements[retirementId] = Retirement({
            participantTokenId: participantTokenId,
            holder: holder,
            token: token,
            vintageId: vintageId,
            territoryId: m.territoryId,
            amount: amount,
            beneficiary: beneficiary,
            purposeHash: purposeHash,
            correspondingAdjustment: m.correspondingAdjustment,
            timestamp: uint64(block.timestamp)
        });
        $.retiredAmount[vintageId] += amount;

        IVintageToken(token).burnForRetirement(holder, amount);
        emit Retired(
            retirementId,
            vintageId,
            holder,
            participantTokenId,
            token,
            amount,
            beneficiary,
            purposeHash,
            m.correspondingAdjustment
        );
    }

    /// @inheritdoc IRetirementRegistry
    function getRetirement(uint256 retirementId) external view returns (Retirement memory r) {
        r = _storage().retirements[retirementId];
        if (r.token == address(0)) revert RetirementNotFound(retirementId);
    }

    /// @inheritdoc IRetirementRegistry
    function retirementCount() external view returns (uint256) {
        return _storage().retirementCount;
    }

    /// @inheritdoc IRetirementRegistry
    function retiredAmount(uint256 vintageId) external view returns (uint256) {
        return _storage().retiredAmount[vintageId];
    }

    function _storage() private pure returns (RetirementRegistryStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

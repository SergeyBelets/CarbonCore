// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {ISponsorshipPolicy} from "../interfaces/ISponsorshipPolicy.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";

/// @title SponsorshipPolicy
/// @notice See ISponsorshipPolicy. The policy is defined by Admin; the platform relayer reads it and
///         records each sponsored call.
contract SponsorshipPolicy is ISponsorshipPolicy, ModuleBase {
    /// @custom:storage-location erc7201:carboncore.storage.SponsorshipPolicy
    struct SponsorshipPolicyStorage {
        mapping(address target => mapping(bytes4 selector => Rule)) rules;
        mapping(address relayer => bool) relayers;
        mapping(
            address target => mapping(bytes4 selector => mapping(uint256 tokenId => mapping(uint256 day => uint32)))
        ) usage;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.SponsorshipPolicy")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x9faccaab2c2c9a02c3f8d653d39e3c5cd7095cec48568b1f1e8bd87304f60a00;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    /// @inheritdoc ISponsorshipPolicy
    function setRule(address target, bytes4 selector, Rule calldata rule) external onlyAdmin {
        if (target == address(0)) revert ZeroAddress();
        if (rule.enabled && rule.dailyLimit == 0) revert ZeroLimit();
        _storage().rules[target][selector] = rule;
        emit RuleSet(target, selector, rule);
    }

    /// @inheritdoc ISponsorshipPolicy
    function setRelayer(address relayer, bool allowed) external onlyAdmin {
        if (relayer == address(0)) revert ZeroAddress();
        _storage().relayers[relayer] = allowed;
        emit RelayerSet(relayer, allowed);
    }

    /// @inheritdoc ISponsorshipPolicy
    function recordUsage(address target, bytes4 selector, uint256 tokenId) external {
        SponsorshipPolicyStorage storage $ = _storage();
        if (!$.relayers[msg.sender]) revert NotRelayer(msg.sender);
        if (!_isSponsored(target, selector, tokenId)) revert NotSponsored(target, selector, tokenId);
        uint256 day = block.timestamp / 1 days;
        uint32 used = ++$.usage[target][selector][tokenId][day];
        emit UsageRecorded(target, selector, tokenId, day, used);
    }

    /// @inheritdoc ISponsorshipPolicy
    function getRule(address target, bytes4 selector) external view returns (Rule memory) {
        return _storage().rules[target][selector];
    }

    /// @inheritdoc ISponsorshipPolicy
    function isRelayer(address relayer) external view returns (bool) {
        return _storage().relayers[relayer];
    }

    /// @inheritdoc ISponsorshipPolicy
    function usageToday(address target, bytes4 selector, uint256 tokenId) external view returns (uint32) {
        return _storage().usage[target][selector][tokenId][block.timestamp / 1 days];
    }

    /// @inheritdoc ISponsorshipPolicy
    function isSponsored(address target, bytes4 selector, uint256 tokenId) external view returns (bool) {
        return _isSponsored(target, selector, tokenId);
    }

    function _isSponsored(address target, bytes4 selector, uint256 tokenId) private view returns (bool) {
        SponsorshipPolicyStorage storage $ = _storage();
        Rule memory rule = $.rules[target][selector];
        if (!rule.enabled) return false;
        _participantNft().ownerOf(tokenId); // reverts for a nonexistent profile
        if (rule.role != bytes32(0) && !IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY)).hasRole(tokenId, rule.role)) {
            return false;
        }
        return $.usage[target][selector][tokenId][block.timestamp / 1 days] < rule.dailyLimit;
    }

    function _storage() private pure returns (SponsorshipPolicyStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

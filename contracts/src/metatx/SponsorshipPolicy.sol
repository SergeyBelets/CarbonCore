// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";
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
            bytes32 logicalModule
                => mapping(bytes4 selector => mapping(uint256 tokenId => mapping(uint256 day => uint32)))
        ) usage;
        mapping(bytes32 requestId => uint256 blockNumber) completed;
        mapping(address target => mapping(bytes4 selector => uint256)) configuredFor;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.SponsorshipPolicy")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x9faccaab2c2c9a02c3f8d653d39e3c5cd7095cec48568b1f1e8bd87304f60a00;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {}

    /// @inheritdoc ISponsorshipPolicy
    function setRule(address target, bytes4 selector, Rule calldata rule) external onlyAdmin {
        if (target == address(0)) revert ZeroAddress();
        if (rule.enabled && rule.dailyLimit == 0) revert ZeroLimit();
        if (rule.enabled && addressBook.controlled() && !addressBook.isCurrent(target)) {
            revert InvalidSponsoredRequest();
        }
        _storage().rules[target][selector] = rule;
        _storage().configuredFor[target][selector] = addressBook.activation(target);
        if (!addressBook.writesOpen()) addressBook.refreshCheckpoint();
        emit RuleSet(target, selector, rule);
    }

    /// @inheritdoc ISponsorshipPolicy
    function setRelayer(address relayer, bool allowed) external onlyAdmin {
        if (relayer == address(0)) revert ZeroAddress();
        _storage().relayers[relayer] = allowed;
        if (!addressBook.writesOpen()) addressBook.refreshCheckpoint();
        emit RelayerSet(relayer, allowed);
    }

    /// @inheritdoc ISponsorshipPolicy
    function sponsoredBlock(bytes32 requestId) external view returns (uint256) {
        return _storage().completed[requestId];
    }

    /// @inheritdoc ISponsorshipPolicy
    function executeSponsored(uint256 tokenId, ERC2771Forwarder.ForwardRequestData calldata request) external whenOpen {
        SponsorshipPolicyStorage storage $ = _storage();
        if (!$.relayers[msg.sender]) revert NotRelayer(msg.sender);
        _requireActive(ModuleKeys.SPONSORSHIP_POLICY);
        if (request.value != 0 || request.data.length < 4) revert InvalidSponsoredRequest();
        if (_participantNft().ownerOf(tokenId) != request.from) revert NotTokenOwner(tokenId, request.from);
        address target = request.to;
        bytes4 selector = bytes4(request.data[:4]);
        addressBook.checkSponsoredOperation(target, request.from, tokenId, request.data);
        if (!_isSponsored(target, selector, tokenId)) revert NotSponsored(target, selector, tokenId);
        uint256 day = block.timestamp / 1 days;
        uint32 used = ++$.usage[_quotaKey(target)][selector][tokenId][day];
        emit UsageRecorded(target, selector, tokenId, day, used);

        // OpenZeppelin consumes the signer nonce and reverts on target failure.
        // The entire call (including the counter and logs) rolls back with it.
        ERC2771Forwarder(trustedForwarder()).execute(request);
        bytes32 requestId = keccak256(abi.encode(tokenId, request));
        $.completed[requestId] = block.number;
        emit Sponsored(requestId, tokenId, request.from);
    }

    /// @inheritdoc ISponsorshipPolicy
    function getRule(address target, bytes4 selector) public view returns (Rule memory rule) {
        rule = _storage().rules[target][selector];
        if (addressBook.moduleKeyOf(target) != bytes32(0)) {
            if (
                !addressBook.isCurrent(target) || block.timestamp < addressBook.sponsorshipFrom(target)
                    || _storage().configuredFor[target][selector] != addressBook.activation(target)
            ) {
                rule.enabled = false;
            }
        } else if (addressBook.controlled()) {
            rule.enabled = false;
        }
    }

    /// The rule belongs to an active address. The daily bucket follows the logical module across switches.
    function _quotaKey(address target) private view returns (bytes32 key) {
        key = addressBook.moduleKeyOf(target);
        if (key == 0) key = keccak256(abi.encode("fixture", target));
    }

    /// @inheritdoc ISponsorshipPolicy
    function isRelayer(address relayer) external view returns (bool) {
        return _storage().relayers[relayer];
    }

    /// @inheritdoc ISponsorshipPolicy
    function usageToday(address target, bytes4 selector, uint256 tokenId) external view returns (uint32) {
        return _storage().usage[_quotaKey(target)][selector][tokenId][block.timestamp / 1 days];
    }

    /// @inheritdoc ISponsorshipPolicy
    function isSponsored(address target, bytes4 selector, uint256 tokenId) external view returns (bool) {
        return _isSponsored(target, selector, tokenId);
    }

    function _isSponsored(address target, bytes4 selector, uint256 tokenId) private view returns (bool) {
        SponsorshipPolicyStorage storage $ = _storage();
        Rule memory rule = getRule(target, selector);
        if (!rule.enabled || !addressBook.writesOpen()) return false;
        _participantNft().ownerOf(tokenId); // reverts for a nonexistent profile
        if (rule.role != bytes32(0) && !IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY)).hasRole(tokenId, rule.role)) {
            return false;
        }
        return $.usage[_quotaKey(target)][selector][tokenId][block.timestamp / 1 days] < rule.dailyLimit;
    }

    function _storage() private pure returns (SponsorshipPolicyStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

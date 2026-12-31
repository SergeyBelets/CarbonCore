// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";

/// @title ISponsorshipPolicy
/// @notice Admin-defined gas sponsorship policy, read by the relayer and the UI. A rule is set per
///         (target contract, function selector). `role` = bytes32(0) means any participant profile;
///         otherwise the profile must hold that role. `dailyLimit` = sponsored calls per profile per UTC day.
///         The relayer records each sponsored call so the limit is enforced on-chain.
interface ISponsorshipPolicy {
    struct Rule {
        bool enabled;
        bytes32 role;
        uint32 dailyLimit;
    }

    error ZeroAddress();
    error ZeroLimit();
    error InvalidSponsoredRequest();
    error NotRelayer(address caller);
    error NotSponsored(address target, bytes4 selector, uint256 tokenId);

    event Sponsored(bytes32 indexed requestId, uint256 indexed tokenId, address indexed signer);

    event RuleSet(address indexed target, bytes4 indexed selector, Rule rule);
    event RelayerSet(address indexed relayer, bool allowed);
    event UsageRecorded(
        address indexed target, bytes4 indexed selector, uint256 indexed tokenId, uint256 day, uint32 used
    );

    function setRule(address target, bytes4 selector, Rule calldata rule) external;

    function setRelayer(address relayer, bool allowed) external;

    /// @notice Charges exactly one unit on successful execution through the trusted forwarder.
    /// @dev The request ID is keccak256(abi.encode(tokenId, request)) within this policy and chain.
    function executeSponsored(uint256 tokenId, ERC2771Forwarder.ForwardRequestData calldata request) external;

    /// @notice Block of the successful Sponsored event, or zero. A missing result is not proof of failure.
    function sponsoredBlock(bytes32 requestId) external view returns (uint256);

    function getRule(address target, bytes4 selector) external view returns (Rule memory);

    function isRelayer(address relayer) external view returns (bool);

    function usageToday(address target, bytes4 selector, uint256 tokenId) external view returns (uint32);

    /// @notice True if a meta-transaction to target.selector on behalf of tokenId is sponsored right now.
    function isSponsored(address target, bytes4 selector, uint256 tokenId) external view returns (bool);
}

// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title ISponsorshipPolicy
/// @notice Admin-defined gas sponsorship policy read by the relayer and the UI.
interface ISponsorshipPolicy {
    struct Rule {
        bool enabled;
        bytes32 role;
        uint32 dailyLimit;
    }

    event RuleSet(address indexed target, bytes4 indexed selector, Rule rule);

    function setRule(address target, bytes4 selector, Rule calldata rule) external;

    function getRule(address target, bytes4 selector) external view returns (Rule memory);

    /// @notice True if a meta-transaction to target.selector on behalf of tokenId is sponsored.
    function isSponsored(address target, bytes4 selector, uint256 tokenId) external view returns (bool);
}

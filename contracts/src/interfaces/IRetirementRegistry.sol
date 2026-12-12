// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// @title IRetirementRegistry
/// @notice Burns vintage tokens and records the retirement. Certificates are generated off-chain from events.
interface IRetirementRegistry {
    event Retired(
        uint256 indexed retirementId,
        address indexed token,
        address indexed holder,
        uint256 amount,
        string beneficiary,
        bytes32 purposeHash,
        bool correspondingAdjustment
    );

    function retire(address token, uint256 amount, string calldata beneficiary, bytes32 purposeHash)
        external
        returns (uint256 retirementId);
}

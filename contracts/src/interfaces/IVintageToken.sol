// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {ITerritoryRegistry} from "./ITerritoryRegistry.sol";

/// @title IVintageToken
/// @notice ERC-20 (EIP-1167 clone) per (territory, vintage). 1 token = 1 tCO2e, decimals 18.
///         Buffer is a locked, non-transferable balance of the owner.
interface IVintageToken is IERC20, IERC20Permit {
    enum BufferStatus {
        NONE,
        LOCKED,
        RELEASED,
        CANCELLED
    }

    struct Metadata {
        uint256 territoryId;
        uint256 vintageId;
        uint64 periodStart;
        uint64 periodEnd;
        uint256 standardId;
        uint256 methodologyId;
        ITerritoryRegistry.Article6Mode article6Mode;
        bytes32 loaHash;
        bool correspondingAdjustment;
    }

    event BufferStatusChanged(address indexed holder, BufferStatus from, BufferStatus to, uint256 amount);

    function initialize(Metadata calldata metadata, string calldata name, string calldata symbol) external;

    /// @notice IssuanceManager only.
    function mint(address to, uint256 netAmount, uint256 bufferAmount) external;

    /// @notice IssuanceManager only.
    function releaseBuffer(address holder) external;

    /// @notice IssuanceManager only (reversal).
    function burnBuffer(address holder, uint256 amount) external;

    /// @notice IssuanceManager only (reversal of unsold tokens).
    function burnForReversal(address holder, uint256 amount) external;

    /// @notice RetirementRegistry only.
    function burnForRetirement(address holder, uint256 amount) external;

    function lockedBalanceOf(address holder) external view returns (uint256);

    function bufferStatus(address holder) external view returns (BufferStatus);

    function metadata() external view returns (Metadata memory);
}

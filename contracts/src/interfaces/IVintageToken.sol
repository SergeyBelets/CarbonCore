// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {ITerritoryRegistry} from "./ITerritoryRegistry.sol";

/// @title IVintageToken
/// @notice ERC-20 (EIP-1167 clone) per (territory, vintage). 1 token = 1 tCO2e, decimals 18.
///         The buffer is a locked, non-transferable balance of the address it was minted to.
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

    error AlreadyMinted();
    error InsufficientUnlockedBalance(address holder, uint256 unlocked, uint256 needed);
    error InvalidBufferStatus(BufferStatus current);
    error BufferExceeded(uint256 locked, uint256 requested);
    error NotRetirable(uint256 vintageId);
    error ZeroAddress();

    event BufferStatusChanged(address indexed holder, BufferStatus from, BufferStatus to, uint256 locked);

    /// @notice IssuanceManager only, once, right after cloning.
    function initialize(Metadata calldata metadata_, string calldata name_, string calldata symbol_) external;

    /// @notice IssuanceManager only, once. Mints netAmount free and bufferAmount locked to `to`.
    function mint(address to, uint256 netAmount, uint256 bufferAmount) external;

    /// @notice IssuanceManager only: LOCKED -> RELEASED, the buffer becomes freely transferable.
    function releaseBuffer() external;

    /// @notice IssuanceManager only (reversal): burns locked buffer; LOCKED -> CANCELLED when it reaches zero.
    function burnBuffer(uint256 amount) external;

    /// @notice IssuanceManager only (reversal of unsold tokens): burns from the holder's unlocked balance.
    function burnForReversal(address holder, uint256 amount) external;

    /// @notice RetirementRegistry only, and only while the vintage is retirable (VERIFIED).
    function burnForRetirement(address holder, uint256 amount) external;

    function bufferHolder() external view returns (address);

    function lockedBalance() external view returns (uint256);

    function lockedBalanceOf(address holder) external view returns (uint256);

    function unlockedBalanceOf(address holder) external view returns (uint256);

    function bufferStatus() external view returns (BufferStatus);

    function metadata() external view returns (Metadata memory);
}

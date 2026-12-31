// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ERC20Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import {
    ERC20PermitUpgradeable
} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC20PermitUpgradeable.sol";
import {ContextUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ContextUpgradeable.sol";
import {ERC2771Context} from "@openzeppelin/contracts/metatx/ERC2771Context.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IVintageToken} from "../interfaces/IVintageToken.sol";
import {IVintageRegistry} from "../interfaces/IVintageRegistry.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";

/// @title VintageToken
/// @notice ERC-20 per (territory, vintage), deployed by IssuanceManager as an EIP-1167 clone of this
///         implementation. 1 token = 1 tCO2e, decimals 18. Metadata is set once at initialization.
///         The buffer is a locked balance of the address it was minted to; locked tokens cannot be
///         transferred or burned except by IssuanceManager.
/// @dev The implementation's immutables (AddressBook, trusted forwarder) are shared by all clones.
contract VintageToken is IVintageToken, ERC20PermitUpgradeable, ModuleBase {
    /// @custom:storage-location erc7201:carboncore.storage.VintageToken
    struct VintageTokenStorage {
        Metadata metadata;
        bool minted;
        address bufferHolder;
        uint256 locked;
        BufferStatus bufferStatus;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.VintageToken")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0xca13809f33c4fd7485d1aa37f0c8c4477f2903fc30cc96dd0a32e09f6362d500;

    constructor(IAddressBook addressBook_, address trustedForwarder) ModuleBase(addressBook_, trustedForwarder) {
        _disableInitializers();
    }

    /// @inheritdoc IVintageToken
    function initialize(Metadata calldata metadata_, string calldata name_, string calldata symbol_)
        external
        initializer
    {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        __ERC20_init(name_, symbol_);
        __ERC20Permit_init(name_);
        _storage().metadata = metadata_;
    }

    // ------------------------------------------------------------------
    // IssuanceManager
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageToken
    function mint(address to, uint256 netAmount, uint256 bufferAmount) external {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        if (to == address(0)) revert ZeroAddress();
        VintageTokenStorage storage $ = _storage();
        if ($.minted) revert AlreadyMinted();
        $.minted = true;
        $.bufferHolder = to;
        _mint(to, netAmount + bufferAmount);
        if (bufferAmount > 0) {
            $.locked = bufferAmount;
            $.bufferStatus = BufferStatus.LOCKED;
            emit BufferStatusChanged(to, BufferStatus.NONE, BufferStatus.LOCKED, bufferAmount);
        }
    }

    /// @inheritdoc IVintageToken
    function releaseBuffer() external whenOpen {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        VintageTokenStorage storage $ = _storage();
        if ($.bufferStatus != BufferStatus.LOCKED) revert InvalidBufferStatus($.bufferStatus);
        $.locked = 0;
        $.bufferStatus = BufferStatus.RELEASED;
        emit BufferStatusChanged($.bufferHolder, BufferStatus.LOCKED, BufferStatus.RELEASED, 0);
    }

    /// @inheritdoc IVintageToken
    function burnBuffer(uint256 amount) external {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        VintageTokenStorage storage $ = _storage();
        if ($.bufferStatus != BufferStatus.LOCKED) revert InvalidBufferStatus($.bufferStatus);
        if (amount > $.locked) revert BufferExceeded($.locked, amount);
        uint256 remaining = $.locked - amount;
        $.locked = remaining;
        _burn($.bufferHolder, amount);
        if (remaining == 0) {
            $.bufferStatus = BufferStatus.CANCELLED;
            emit BufferStatusChanged($.bufferHolder, BufferStatus.LOCKED, BufferStatus.CANCELLED, 0);
        }
    }

    /// @inheritdoc IVintageToken
    function burnForReversal(address holder, uint256 amount) external {
        _requireModule(ModuleKeys.ISSUANCE_MANAGER);
        _burn(holder, amount);
    }

    // ------------------------------------------------------------------
    // RetirementRegistry
    // ------------------------------------------------------------------

    /// @inheritdoc IVintageToken
    function burnForRetirement(address holder, uint256 amount) external {
        _requireModule(ModuleKeys.RETIREMENT_REGISTRY);
        uint256 vintageId = _storage().metadata.vintageId;
        if (!IVintageRegistry(_module(ModuleKeys.VINTAGE_REGISTRY)).isRetirable(vintageId)) {
            revert NotRetirable(vintageId);
        }
        _burn(holder, amount);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function decimals() public pure override returns (uint8) {
        return 18;
    }

    /// @inheritdoc IVintageToken
    function bufferHolder() external view returns (address) {
        return _storage().bufferHolder;
    }

    /// @inheritdoc IVintageToken
    function lockedBalance() external view returns (uint256) {
        return _storage().locked;
    }

    /// @inheritdoc IVintageToken
    function lockedBalanceOf(address holder) public view returns (uint256) {
        VintageTokenStorage storage $ = _storage();
        return holder == $.bufferHolder ? $.locked : 0;
    }

    /// @inheritdoc IVintageToken
    function unlockedBalanceOf(address holder) external view returns (uint256) {
        return balanceOf(holder) - lockedBalanceOf(holder);
    }

    /// @inheritdoc IVintageToken
    function bufferStatus() external view returns (BufferStatus) {
        return _storage().bufferStatus;
    }

    /// @inheritdoc IVintageToken
    function metadata() external view returns (Metadata memory) {
        return _storage().metadata;
    }

    function nonces(address owner) public view override(ERC20PermitUpgradeable, IERC20Permit) returns (uint256) {
        return super.nonces(owner);
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    /// @dev Locked buffer can leave the holder only through burnBuffer (which unlocks first).
    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0)) {
            uint256 locked = lockedBalanceOf(from);
            uint256 balance = balanceOf(from);
            uint256 unlocked = balance > locked ? balance - locked : 0;
            if (value > unlocked) revert InsufficientUnlockedBalance(from, unlocked, value);
        }
        super._update(from, to, value);
    }

    function _msgSender() internal view override(ContextUpgradeable, ERC2771Context) returns (address) {
        return ERC2771Context._msgSender();
    }

    function _msgData() internal view override(ContextUpgradeable, ERC2771Context) returns (bytes calldata) {
        return ERC2771Context._msgData();
    }

    function _contextSuffixLength() internal view override(ContextUpgradeable, ERC2771Context) returns (uint256) {
        return ERC2771Context._contextSuffixLength();
    }

    function _storage() private pure returns (VintageTokenStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

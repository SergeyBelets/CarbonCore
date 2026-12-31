// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {ModuleBase} from "../base/ModuleBase.sol";
import {IAddressBook} from "../interfaces/IAddressBook.sol";
import {IIssuanceManager} from "../interfaces/IIssuanceManager.sol";
import {IVintageRegistry} from "../interfaces/IVintageRegistry.sol";
import {IVintageToken} from "../interfaces/IVintageToken.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {IRoleRegistry} from "../interfaces/IRoleRegistry.sol";
import {IOTCMarket} from "../interfaces/IOTCMarket.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";
import {Roles} from "../libraries/Roles.sol";
import {VintagePeriod} from "../libraries/VintagePeriod.sol";

/// @title IssuanceManager
/// @notice Issues vintage tokens, settles ex-post shortfalls, executes VVB reversals and releases buffers.
///         Issuance: tonnes x 1e18 units; buffer = ceil(tonnes x bufferBps / 10000) whole tonnes, locked
///         at the territory owner's address; the rest is minted unlocked to the same address.
///         Reversal waterfall over the territory's issued vintages (affected vintage first):
///         1) locked buffers, 2) the current owner's unlocked tokens, 3) the owner's OTC escrow.
///         Whatever cannot be recovered is reported as `unrecovered` in the Reversal event.
contract IssuanceManager is IIssuanceManager, ModuleBase {
    using Strings for uint256;

    uint256 public constant TONNE = 1e18;
    uint256 public constant BPS = 10_000;
    uint256 public constant MAX_TERRITORY_NAME_BYTES = 64;

    /// @custom:storage-location erc7201:carboncore.storage.IssuanceManager
    struct IssuanceManagerStorage {
        mapping(uint256 vintageId => address token) tokenOf;
        mapping(address token => uint256 vintageId) vintageOfToken;
        mapping(uint256 territoryId => uint256[] vintageIds) issued;
        mapping(uint256 vintageId => uint64 validUntil) validUntilAtIssue;
        string tokenNamePrefix;
        string tokenSymbolPrefix;
        mapping(uint256 territoryId => string name) territoryNames;
        mapping(bytes32 nameKey => uint256 territoryId) territoryOfName;
        bool hasNames;
    }

    // keccak256(abi.encode(uint256(keccak256("carboncore.storage.IssuanceManager")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_LOCATION = 0x0d39d379796ea67f7eb8176e0cc130aed4e21b50057c1aa4b2657d3085c81700;

    address public immutable tokenImplementation;

    struct Burned {
        uint256 buffer;
        uint256 owner;
        uint256 escrow;
        uint256 remaining;
    }

    /// @param tokenNamePrefix_ e.g. "CarbonCore" (from config); name = prefix + " " + territory name + " " + year.
    /// @param tokenSymbolPrefix_ e.g. "CCT" (from config); symbol = prefix + territory + "-V" + n.
    constructor(
        IAddressBook addressBook_,
        address trustedForwarder,
        address tokenImplementation_,
        string memory tokenNamePrefix_,
        string memory tokenSymbolPrefix_
    ) ModuleBase(addressBook_, trustedForwarder) {
        tokenImplementation = tokenImplementation_;
        IssuanceManagerStorage storage $ = _storage();
        $.tokenNamePrefix = tokenNamePrefix_;
        $.tokenSymbolPrefix = tokenSymbolPrefix_;
    }

    // ------------------------------------------------------------------
    // Territory name
    // ------------------------------------------------------------------

    /// @inheritdoc IIssuanceManager
    function setTerritoryName(uint256 territoryId, string calldata name) external whenOpen {
        ITerritoryRegistry.Territory memory t = _territoryRegistry().getTerritory(territoryId);
        _requireTerritoryVvb(territoryId, t);
        if (!t.standardPinned) revert TerritoryNotValidated(territoryId);
        IssuanceManagerStorage storage $ = _storage();
        if ($.issued[territoryId].length != 0) revert TerritoryNameFrozen(territoryId);

        bytes32 key = _nameKey(bytes(name));
        uint256 holder = $.territoryOfName[key];
        if (holder != 0 && holder != territoryId) revert TerritoryNameTaken(holder);
        bytes memory previous = bytes($.territoryNames[territoryId]);
        if (previous.length != 0) delete $.territoryOfName[_nameKey(previous)];
        $.territoryOfName[key] = territoryId;
        _requireActive(ModuleKeys.ISSUANCE_MANAGER);
        $.hasNames = true;
        $.territoryNames[territoryId] = name;
        emit TerritoryNameSet(territoryId, t.vvbTokenId, name);
    }

    // ------------------------------------------------------------------
    // Issue
    // ------------------------------------------------------------------

    /// @inheritdoc IIssuanceManager
    function issue(uint256 vintageId) external whenOpen returns (address token) {
        IVintageRegistry vintages = _vintageRegistry();
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        bool issuable = v.status == IVintageRegistry.VintageStatus.ART6_ATTESTED
            || (v.status == IVintageRegistry.VintageStatus.AUTHORIZED
                && v.article6Mode == ITerritoryRegistry.Article6Mode.NONE);
        if (!issuable) revert NotIssuable(vintageId);

        ITerritoryRegistry territories = _territoryRegistry();
        ITerritoryRegistry.Territory memory t = territories.getTerritory(v.territoryId);
        address holder = _requireProponent(v.territoryId, t.proponentTokenId);

        uint256 bufferTonnes = (v.tonnes * v.bufferBps + BPS - 1) / BPS;
        uint256 netAmount = (v.tonnes - bufferTonnes) * TONNE;
        uint256 bufferAmount = bufferTonnes * TONNE;

        token = Clones.cloneDeterministic(tokenImplementation, bytes32(vintageId));
        IssuanceManagerStorage storage $ = _storage();
        $.tokenOf[vintageId] = token;
        $.vintageOfToken[token] = vintageId;
        $.issued[v.territoryId].push(vintageId);
        $.validUntilAtIssue[vintageId] = t.validUntil;

        IVintageToken(token).initialize(_metadata(vintageId, v), _name(v), _symbol(v));
        IVintageToken(token).mint(holder, netAmount, bufferAmount);
        vintages.markIssued(vintageId, token);
        territories.recordIssuance(v.territoryId);
        emit VintageIssued(vintageId, v.territoryId, token, holder, netAmount, bufferAmount);
    }

    // ------------------------------------------------------------------
    // Reversal
    // ------------------------------------------------------------------

    /// @inheritdoc IIssuanceManager
    function settleShortfall(uint256 vintageId) external whenOpen {
        IVintageRegistry vintages = _vintageRegistry();
        IVintageRegistry.Vintage memory v = vintages.getVintage(vintageId);
        if (v.status != IVintageRegistry.VintageStatus.SHORTFALL) revert NotShortfall(vintageId);
        uint256 amount = v.shortfallTonnes * TONNE;
        Burned memory b = _waterfall(v.territoryId, vintageId, amount);
        bytes32 basis = vintages.coverageDecision(vintageId).basisHash;
        vintages.markShortfallSettled(vintageId);
        emit Reversal(v.territoryId, vintageId, amount, b.buffer, b.owner, b.escrow, b.remaining, basis);
    }

    /// @inheritdoc IIssuanceManager
    function reverse(uint256 territoryId, uint256 tonnes, bytes32 reasonHash) external whenOpen {
        ITerritoryRegistry.Territory memory t = _territoryRegistry().getTerritory(territoryId);
        _requireTerritoryVvb(territoryId, t);
        _consumeOperation(t.vvbTokenId);
        if (tonnes == 0) revert ZeroTonnes();
        if (reasonHash == bytes32(0)) revert EmptyHash();
        if (_storage().issued[territoryId].length == 0) revert NothingIssued(territoryId);
        uint256 amount = tonnes * TONNE;
        Burned memory b = _waterfall(territoryId, 0, amount);
        emit Reversal(territoryId, 0, amount, b.buffer, b.owner, b.escrow, b.remaining, reasonHash);
    }

    // ------------------------------------------------------------------
    // Buffer release
    // ------------------------------------------------------------------

    /// @inheritdoc IIssuanceManager
    function releaseBuffer(uint256 vintageId) external whenOpen {
        IssuanceManagerStorage storage $ = _storage();
        address token = $.tokenOf[vintageId];
        if (token == address(0)) revert NotIssued(vintageId);
        uint64 validUntil = $.validUntilAtIssue[vintageId];
        if (block.timestamp <= validUntil) revert ValidityNotEnded(vintageId, validUntil);
        if (_vintageRegistry().statusOf(vintageId) != IVintageRegistry.VintageStatus.VERIFIED) {
            revert NotVerified(vintageId);
        }
        IVintageToken vt = IVintageToken(token);
        uint256 amount = vt.lockedBalance();
        address holder = vt.bufferHolder();
        vt.releaseBuffer();
        emit BufferReleased(vintageId, holder, amount);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice A name may have been attested before the first vintage.
    function hasHistory() external view returns (bool) {
        return _storage().hasNames;
    }

    /// @inheritdoc IIssuanceManager
    function territoryNameOf(uint256 territoryId) external view returns (string memory) {
        return _storage().territoryNames[territoryId];
    }

    /// @inheritdoc IIssuanceManager
    function tokenOf(uint256 vintageId) external view returns (address) {
        return _storage().tokenOf[vintageId];
    }

    /// @inheritdoc IIssuanceManager
    function vintageOfToken(address token) external view returns (uint256) {
        return _storage().vintageOfToken[token];
    }

    /// @inheritdoc IIssuanceManager
    function issuedVintagesOf(uint256 territoryId) external view returns (uint256[] memory) {
        return _storage().issued[territoryId];
    }

    /// @inheritdoc IIssuanceManager
    function validUntilAtIssue(uint256 vintageId) external view returns (uint64) {
        return _storage().validUntilAtIssue[vintageId];
    }

    // ------------------------------------------------------------------
    // Internal: waterfall
    // ------------------------------------------------------------------

    /// @dev Order of vintages: `first` (if non-zero), then the rest in issuance order.
    function _waterfall(uint256 territoryId, uint256 first, uint256 amount) private returns (Burned memory b) {
        uint256[] memory order = _order(territoryId, first);
        address owner = _participantNft().ownerOf(_territoryRegistry().getTerritory(territoryId).proponentTokenId);
        b.remaining = amount;
        for (uint256 i; i < order.length && b.remaining > 0; ++i) {
            uint256 burned = _burnBuffer(order[i], b.remaining);
            b.buffer += burned;
            b.remaining -= burned;
        }
        for (uint256 i; i < order.length && b.remaining > 0; ++i) {
            uint256 burned = _burnUnlocked(order[i], owner, b.remaining);
            b.owner += burned;
            b.remaining -= burned;
        }
        if (b.remaining > 0) {
            IOTCMarket otc = IOTCMarket(_module(ModuleKeys.OTC_MARKET));
            for (uint256 i; i < order.length && b.remaining > 0; ++i) {
                IVintageToken token = IVintageToken(_storage().tokenOf[order[i]]);
                uint256 returned = otc.forceCancelForReversal(address(token), owner, b.remaining);
                if (returned > 0) {
                    token.burnForReversal(owner, returned);
                    b.escrow += returned;
                    b.remaining -= returned;
                }
            }
        }
    }

    function _order(uint256 territoryId, uint256 first) private view returns (uint256[] memory order) {
        uint256[] storage ids = _storage().issued[territoryId];
        order = new uint256[](ids.length);
        uint256 n;
        if (first != 0) order[n++] = first;
        for (uint256 i; i < ids.length; ++i) {
            if (ids[i] != first) order[n++] = ids[i];
        }
    }

    function _burnBuffer(uint256 vintageId, uint256 max) private returns (uint256 burned) {
        IVintageToken token = IVintageToken(_storage().tokenOf[vintageId]);
        if (token.bufferStatus() != IVintageToken.BufferStatus.LOCKED) return 0;
        uint256 locked = token.lockedBalance();
        burned = locked < max ? locked : max;
        if (burned > 0) token.burnBuffer(burned);
    }

    function _burnUnlocked(uint256 vintageId, address owner, uint256 max) private returns (uint256 burned) {
        IVintageToken token = IVintageToken(_storage().tokenOf[vintageId]);
        uint256 unlocked = token.unlockedBalanceOf(owner);
        burned = unlocked < max ? unlocked : max;
        if (burned > 0) token.burnForReversal(owner, burned);
    }

    // ------------------------------------------------------------------
    // Internal: access and metadata
    // ------------------------------------------------------------------

    function _requireProponent(uint256 territoryId, uint256 proponentTokenId) private view returns (address caller) {
        caller = _msgSender();
        if (_participantNft().ownerOf(proponentTokenId) != caller) revert NotProponent(territoryId, caller);
        if (!_roleRegistry().hasRole(proponentTokenId, Roles.PROPONENT)) {
            revert MissingRole(proponentTokenId, Roles.PROPONENT);
        }
    }

    function _requireTerritoryVvb(uint256 territoryId, ITerritoryRegistry.Territory memory t) private view {
        if (t.vvbTokenId == 0) revert NoVvbAssigned(territoryId);
        address caller = _msgSender();
        if (_participantNft().ownerOf(t.vvbTokenId) != caller) revert NotTerritoryVvb(territoryId, caller);
        if (!_roleRegistry().isAccreditedVvb(t.vvbTokenId, t.standardId)) {
            revert VvbNotAccredited(t.vvbTokenId, t.standardId);
        }
    }

    function _metadata(uint256 vintageId, IVintageRegistry.Vintage memory v)
        private
        pure
        returns (IVintageToken.Metadata memory)
    {
        return IVintageToken.Metadata({
            territoryId: v.territoryId,
            vintageId: vintageId,
            periodStart: v.periodStart,
            periodEnd: v.periodEnd,
            standardId: v.standardId,
            methodologyId: v.methodologyId,
            article6Mode: v.article6Mode,
            loaHash: v.loaHash,
            correspondingAdjustment: v.correspondingAdjustment
        });
    }

    function _name(IVintageRegistry.Vintage memory v) private view returns (string memory) {
        IssuanceManagerStorage storage $ = _storage();
        string memory territoryName = $.territoryNames[v.territoryId];
        if (bytes(territoryName).length == 0) revert TerritoryNameNotSet(v.territoryId);
        return string.concat($.tokenNamePrefix, " ", territoryName, " ", _vintageLabel(v.periodStart, v.periodEnd));
    }

    /// @dev periodEnd is exclusive: calendar 2026 -> "2026", 1 July 2026 - 1 July 2027 -> "2026/2027".
    function _vintageLabel(uint64 periodStart, uint64 periodEnd) private pure returns (string memory) {
        (uint256 first,,) = VintagePeriod.civilFromDays(periodStart / VintagePeriod.DAY);
        (uint256 last,,) = VintagePeriod.civilFromDays((periodEnd - 1) / VintagePeriod.DAY);
        return first == last ? first.toString() : string.concat(first.toString(), "/", last.toString());
    }

    /// @dev Validates the name and returns the uniqueness key (ASCII letters lower-cased).
    ///      The alphabet excludes other scripts, invisible and combining characters, so that two names
    ///      that look the same cannot be registered.
    function _nameKey(bytes memory name) private pure returns (bytes32) {
        uint256 length = name.length;
        if (length == 0 || length > MAX_TERRITORY_NAME_BYTES) revert InvalidTerritoryName();
        bytes memory folded = new bytes(length);
        bool afterSpace = true; // no leading space
        for (uint256 i; i < length; ++i) {
            bytes1 c = name[i];
            if (c == " ") {
                if (afterSpace) revert InvalidTerritoryName();
                afterSpace = true;
                folded[i] = c;
                continue;
            }
            afterSpace = false;
            if (c >= 0xC3 && c <= 0xC5) {
                // two-byte UTF-8: U+00C0-U+017F without the signs U+00D7 and U+00F7
                if (i + 1 == length) revert InvalidTerritoryName();
                bytes1 next = name[i + 1];
                if (next < 0x80 || next > 0xBF || (c == 0xC3 && (next == 0x97 || next == 0xB7))) {
                    revert InvalidTerritoryName();
                }
                folded[i] = c;
                folded[++i] = next;
            } else if (c >= "A" && c <= "Z") {
                folded[i] = bytes1(uint8(c) + 32);
            } else if (
                (c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "." || c == "," || c == "'" || c == "("
                    || c == ")" || c == "-"
            ) {
                folded[i] = c;
            } else {
                revert InvalidTerritoryName();
            }
        }
        if (afterSpace) revert InvalidTerritoryName(); // no trailing space
        return keccak256(folded);
    }

    /// @dev n = ordinal of the vintage among the territory's issued vintages.
    function _symbol(IVintageRegistry.Vintage memory v) private view returns (string memory) {
        IssuanceManagerStorage storage $ = _storage();
        return
            string.concat(
                $.tokenSymbolPrefix, v.territoryId.toString(), "-V", $.issued[v.territoryId].length.toString()
            );
    }

    function _vintageRegistry() private view returns (IVintageRegistry) {
        return IVintageRegistry(_module(ModuleKeys.VINTAGE_REGISTRY));
    }

    function _territoryRegistry() private view returns (ITerritoryRegistry) {
        return ITerritoryRegistry(_module(ModuleKeys.TERRITORY_REGISTRY));
    }

    function _roleRegistry() private view returns (IRoleRegistry) {
        return IRoleRegistry(_module(ModuleKeys.ROLE_REGISTRY));
    }

    function _storage() private pure returns (IssuanceManagerStorage storage $) {
        assembly {
            $.slot := STORAGE_LOCATION
        }
    }
}

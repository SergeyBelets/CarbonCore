// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IExecutionControl} from "../interfaces/IExecutionControl.sol";
import {IParticipantNFT} from "../interfaces/IParticipantNFT.sol";
import {IInvoiceManager} from "../interfaces/IInvoiceManager.sol";
import {IOTCMarket} from "../interfaces/IOTCMarket.sol";
import {IRetirementRegistry} from "../interfaces/IRetirementRegistry.sol";
import {ITerritoryRegistry} from "../interfaces/ITerritoryRegistry.sol";
import {IVintageRegistry} from "../interfaces/IVintageRegistry.sol";
import {IIssuanceManager} from "../interfaces/IIssuanceManager.sol";
import {ModuleKeys} from "../libraries/ModuleKeys.sol";

/// One authority generation and a stable, module-independent history. Source authorisation is
/// external. Neither an HTTP request ID nor an alternative payment method creates an entitlement.
abstract contract ExecutionControl is IExecutionControl, Ownable2Step {
    mapping(bytes32 key => address module) internal _modules;
    mapping(address target => bytes32 key) public moduleKeyOf;
    mapping(address target => uint256) public activation;
    mapping(address target => uint256) public sponsorshipFrom;
    mapping(bytes32 key => Grant) private _grants;
    mapping(bytes32 sourceRef => bytes32 key) public sourceOperation;

    bool public controlled;
    bool private _enabled;
    uint64 public epoch;
    uint256 public lockedAt;
    Admission private _admission;

    constructor(address adminSafe, bool localFixture) Ownable(adminSafe) {
        if (localFixture && block.chainid != 31337) revert InvalidFixture();
        if (!localFixture) _lock();
    }

    function admission() external view returns (Admission memory) {
        return _admission;
    }

    function writesOpen() public view returns (bool) {
        return !controlled || _enabled;
    }

    function isCurrent(address target) public view returns (bool) {
        bytes32 key = moduleKeyOf[target];
        return key != bytes32(0) && _modules[key] == target;
    }

    /// The local fixture can opt into enforcement once. There is no transition back.
    function lockWrites() external onlyOwner {
        _lock();
    }

    /// A policy change during a freeze makes earlier evidence obsolete. Revocations are always possible.
    function refreshCheckpoint() external {
        if (
            msg.sender != _modules[ModuleKeys.SPONSORSHIP_POLICY]
                && msg.sender != _modules[ModuleKeys.RETIREMENT_REGISTRY]
        ) {
            revert InvalidAdmission();
        }
        if (controlled && !_enabled) {
            if (_admission.registrar != address(0)) _lock();
            else lockedAt = block.number;
        }
    }

    function _lock() internal {
        controlled = true;
        _enabled = false;
        delete _admission;
        lockedAt = block.number;
        emit WritesLocked(++epoch);
    }

    function _transferOwnership(address next) internal override {
        if (controlled && owner() != next) _lock();
        super._transferOwnership(next);
    }

    function proposeAdmission(uint64 expectedEpoch, Admission calldata next) external onlyOwner {
        if (
            !controlled || _enabled || expectedEpoch != epoch || _admission.registrar != address(0)
                || next.registrar == address(0) || next.approver == address(0) || next.registrar == next.approver
                || next.registrar == msg.sender || next.approver == msg.sender || next.evidenceHash == bytes32(0)
                || next.checkpoint < lockedAt || next.checkpointHash == bytes32(0)
                || blockhash(next.checkpoint) != next.checkpointHash || pendingOwner() != address(0)
        ) {
            revert InvalidAdmission();
        }
        _admission = next;
        emit AdmissionProposed(epoch, next.registrar, next.approver, next.evidenceHash);
    }

    /// Approval is bound to the exact proposal, the rechecked block and the current generation.
    function approveAdmission(uint64 expectedEpoch, bytes32 evidenceHash) external {
        Admission memory a = _admission;
        if (
            _enabled || epoch != expectedEpoch || msg.sender != a.approver || a.evidenceHash != evidenceHash
                || blockhash(a.checkpoint) != a.checkpointHash || pendingOwner() != address(0)
        ) revert InvalidAdmission();
        _enabled = true;
        emit WritesOpened(epoch, evidenceHash, a.checkpoint);
    }

    function operation(bytes32 key) external view returns (Grant memory) {
        return _grants[key];
    }

    function operationRequired(address target, bytes4 selector) public view returns (bool) {
        return controlled && _kind(moduleKeyOf[target], selector) != 0;
    }

    /// The source reference is an independent uniqueness constraint. Different aliases of the
    /// same canonical line and part still map to the same key. Identical amounts may be different parts.
    function operationKey(Origin calldata origin, address target, bytes4 selector) public view returns (bytes32) {
        uint8 kind = _kind(moduleKeyOf[target], selector);
        if (kind == 0 || origin.objectRef == 0 || origin.line == 0 || origin.part == 0) revert InvalidGrant();
        return keccak256(abi.encode(block.chainid, address(this), origin.objectRef, kind, origin.line, origin.part));
    }

    function grantOperation(
        uint64 expectedEpoch,
        Origin calldata origin,
        address target,
        uint256 profile,
        address signer,
        bytes calldata data,
        uint64 validUntil
    ) external returns (bytes32 key) {
        if (!_enabled || expectedEpoch != epoch || msg.sender != _admission.registrar) {
            revert WritesClosed();
        }
        if (
            !isCurrent(target) || data.length < 36 || data.length % 32 != 4 || origin.sourceRef == 0
                || validUntil <= block.timestamp || signer == address(0)
        ) revert InvalidGrant();
        bytes4 selector = bytes4(data[:4]);
        key = operationKey(origin, target, selector);
        // Payment line numbers are fixed by the invoice. Do not let an alias redefine the object.
        if (
            moduleKeyOf[target] == ModuleKeys.INVOICE_MANAGER
                && (selector == IInvoiceManager.payWithStablecoin.selector
                    || selector == IInvoiceManager.claimFiatPayment.selector)
                && (origin.objectRef != bytes32(data[4:36]) || origin.line != 1)
        ) revert InvalidGrant();
        bytes32 known = sourceOperation[origin.sourceRef];
        if (known != 0 && known != key) revert GrantConflict(known);
        Grant storage g = _grants[key];
        if (g.completedBlock != 0) revert OperationCompleted(key, g.completedBlock);
        if (
            g.sourceRef != 0
                && (g.sourceRef != origin.sourceRef
                    || g.profile != profile
                    || g.dataHash != keccak256(data)
                    || g.signer != signer
                    || g.target != target)
        ) revert GrantConflict(key);
        IParticipantNFT nft = IParticipantNFT(_modules[ModuleKeys.PARTICIPANT_NFT]);
        if (profile == 0 || nft.ownerOf(profile) != signer) revert InvalidGrant();
        if (g.epoch == epoch && g.validUntil >= block.timestamp && g.ownerVersion == nft.ownershipVersion(profile)) {
            return key;
        }
        sourceOperation[origin.sourceRef] = key;
        g.sourceRef = origin.sourceRef;
        g.dataHash = keccak256(data);
        g.profile = profile;
        g.signer = signer;
        g.target = target;
        g.ownerVersion = nft.ownershipVersion(profile);
        g.epoch = epoch;
        ++g.serial;
        g.validUntil = validUntil;
        emit OperationGranted(key, g.sourceRef, target, epoch, g.serial);
    }

    function checkSponsoredOperation(address target, address signer, uint256 profile, bytes calldata data)
        external
        view
    {
        if (!writesOpen()) revert WritesClosed();
        if (controlled && !isCurrent(target)) revert InvalidGrant();
        if (operationRequired(target, bytes4(data[:4]))) _checkGrant(target, signer, profile, data);
    }

    /// Called only by the actual target. The key and grant serial precede any ERC-2771 sender suffix.
    /// No delegatecall, privileged bypass, independent debit, or second transaction is involved.
    function consumeOperation(address signer, uint256 profile, bytes calldata data) external {
        if (!controlled) return;
        if (!_enabled) revert WritesClosed();
        bytes32 key = _checkGrant(msg.sender, signer, profile, data);
        _grants[key].completedBlock = block.number;
        emit OperationConsumed(key, msg.sender, signer, profile);
    }

    function _checkGrant(address target, address signer, uint256 profile, bytes calldata data)
        private
        view
        returns (bytes32 key)
    {
        if (data.length < 100 || data.length % 32 != 4 || !isCurrent(target)) revert InvalidGrant();
        key = bytes32(data[data.length - 64:data.length - 32]);
        Grant storage g = _grants[key];
        if (g.completedBlock != 0) revert OperationCompleted(key, g.completedBlock);
        if (
            g.epoch != epoch || g.validUntil < block.timestamp || g.signer != signer || g.target != target
                || g.profile != profile || uint256(bytes32(data[data.length - 32:])) != g.serial
                || g.dataHash != keccak256(data[:data.length - 64])
                || g.ownerVersion != IParticipantNFT(_modules[ModuleKeys.PARTICIPANT_NFT]).ownershipVersion(profile)
        ) {
            revert InvalidGrant();
        }
    }

    function _kind(bytes32 m, bytes4 s) private pure returns (uint8) {
        if (m == ModuleKeys.INVOICE_MANAGER) {
            if (s == IInvoiceManager.payWithStablecoin.selector || s == IInvoiceManager.claimFiatPayment.selector) {
                return 1;
            }
            if (s == IInvoiceManager.issueExpertInvoice.selector) return 2;
        }
        if (m == ModuleKeys.RETIREMENT_REGISTRY && s == IRetirementRegistry.retire.selector) return 3;
        if (m == ModuleKeys.OTC_MARKET) {
            if (s == IOTCMarket.fill.selector) return 4;
            if (
                s == IOTCMarket.createOrder.selector || s == IOTCMarket.createOrderWithPermit.selector
                    || s == IOTCMarket.quoteRfq.selector
            ) return 5;
            if (s == IOTCMarket.createRfq.selector) return 6;
        }
        if (m == ModuleKeys.PARTICIPANT_NFT && s == IParticipantNFT.updateProfile.selector) return 7;
        if (m == ModuleKeys.TERRITORY_REGISTRY) {
            if (s == ITerritoryRegistry.createTerritory.selector) return 8;
            if (s == ITerritoryRegistry.addDocument.selector) return 9;
        }
        if (m == ModuleKeys.VINTAGE_REGISTRY) {
            if (s == IVintageRegistry.submitReport.selector) return 10;
            if (s == IVintageRegistry.startVerification.selector) return 11;
        }
        if (m == ModuleKeys.ISSUANCE_MANAGER && s == IIssuanceManager.reverse.selector) return 12;
        return 0;
    }
}

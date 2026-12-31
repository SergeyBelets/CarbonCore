// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity ^0.8.24;

/// Stable journal for a single AddressBook. Inputs are opaque commitments, never personal records.
interface IExecutionControl {
    struct Origin {
        bytes32 objectRef;
        uint64 line;
        uint64 part;
        bytes32 sourceRef;
    }

    struct Grant {
        bytes32 sourceRef;
        bytes32 dataHash;
        address signer;
        address target;
        uint256 profile;
        uint256 ownerVersion;
        uint64 epoch;
        uint64 serial;
        uint64 validUntil;
        uint256 completedBlock;
    }

    struct Admission {
        address registrar;
        address approver;
        bytes32 evidenceHash;
        uint256 checkpoint;
        bytes32 checkpointHash;
    }

    error WritesClosed();
    error InvalidAdmission();
    error InvalidGrant();
    error GrantConflict(bytes32 key);
    error OperationCompleted(bytes32 key, uint256 at);
    error InvalidFixture();
    error InvalidModuleKey();

    event WritesLocked(uint64 indexed epoch);
    event AdmissionProposed(uint64 indexed epoch, address registrar, address approver, bytes32 indexed evidenceHash);
    event WritesOpened(uint64 indexed epoch, bytes32 indexed evidenceHash, uint256 checkpoint);
    event OperationGranted(
        bytes32 indexed key, bytes32 indexed sourceRef, address indexed target, uint64 epoch, uint64 serial
    );
    event OperationConsumed(bytes32 indexed key, address indexed target, address indexed signer, uint256 profile);

    function controlled() external view returns (bool);
    function writesOpen() external view returns (bool);
    function epoch() external view returns (uint64);
    function moduleKeyOf(address target) external view returns (bytes32);
    function activation(address target) external view returns (uint256);
    function sponsorshipFrom(address target) external view returns (uint256);
    function isCurrent(address target) external view returns (bool);
    function lockWrites() external;
    function refreshCheckpoint() external;
    function proposeAdmission(uint64 expectedEpoch, Admission calldata next) external;
    function approveAdmission(uint64 expectedEpoch, bytes32 evidenceHash) external;
    function grantOperation(
        uint64 expectedEpoch,
        Origin calldata origin,
        address target,
        uint256 profile,
        address signer,
        bytes calldata data,
        uint64 validUntil
    ) external returns (bytes32 key);
    function operationKey(Origin calldata origin, address target, bytes4 selector) external view returns (bytes32);
    function operation(bytes32 key) external view returns (Grant memory);
    function operationRequired(address target, bytes4 selector) external view returns (bool);
    function consumeOperation(address signer, uint256 profile, bytes calldata data) external;
    function checkSponsoredOperation(address target, address signer, uint256 profile, bytes calldata data) external view;
}

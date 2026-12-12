// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice Exhaustive status x action matrix for TerritoryRegistry.
///         Every action is attempted from every reachable status by the actor authorised
///         for that action, so a failure can only come from the status check.
contract TerritoryStateMachineTest is TerritoryRegistryBase {
    enum Action {
        UPDATE_GEOMETRY,
        ADD_DOCUMENT,
        SUBMIT,
        WITHDRAW_SUBMISSION,
        INVOICE_ISSUED,
        PAYMENT_CLAIMED,
        ONBOARDING_CONFIRMED,
        PAYMENT_REJECTED,
        REQUEST_VALIDATION,
        WITHDRAW_VALIDATION_REQUEST,
        DECLINE_VALIDATION,
        ACCEPT_VALIDATION,
        REQUEST_REVISION,
        RESUBMIT,
        REJECT,
        VALIDATE,
        RECORD_ISSUANCE
    }

    uint256 internal constant ACTIONS = uint256(type(Action).max) + 1;
    uint256 internal constant FIRST_STATUS = uint256(ITerritoryRegistry.TerritoryStatus.DRAFT);
    uint256 internal constant LAST_STATUS = uint256(ITerritoryRegistry.TerritoryStatus.EXPIRED);

    /// @dev allowed[status] = bitmask of allowed actions.
    mapping(ITerritoryRegistry.TerritoryStatus => uint256) internal allowed;
    /// @dev expected status after an allowed action (only for status-changing actions).
    mapping(ITerritoryRegistry.TerritoryStatus => mapping(Action => ITerritoryRegistry.TerritoryStatus)) internal next;

    function setUp() public override {
        super.setUp();
        _allow(
            ITerritoryRegistry.TerritoryStatus.DRAFT, Action.UPDATE_GEOMETRY, ITerritoryRegistry.TerritoryStatus.DRAFT
        );
        _allow(ITerritoryRegistry.TerritoryStatus.DRAFT, Action.ADD_DOCUMENT, ITerritoryRegistry.TerritoryStatus.DRAFT);
        _allow(ITerritoryRegistry.TerritoryStatus.DRAFT, Action.SUBMIT, ITerritoryRegistry.TerritoryStatus.SUBMITTED);

        _allow(
            ITerritoryRegistry.TerritoryStatus.SUBMITTED,
            Action.WITHDRAW_SUBMISSION,
            ITerritoryRegistry.TerritoryStatus.DRAFT
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.SUBMITTED,
            Action.INVOICE_ISSUED,
            ITerritoryRegistry.TerritoryStatus.INVOICED
        );

        _allow(
            ITerritoryRegistry.TerritoryStatus.INVOICED,
            Action.WITHDRAW_SUBMISSION,
            ITerritoryRegistry.TerritoryStatus.DRAFT
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.INVOICED, Action.PAYMENT_CLAIMED, ITerritoryRegistry.TerritoryStatus.PAID
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.INVOICED,
            Action.ONBOARDING_CONFIRMED,
            ITerritoryRegistry.TerritoryStatus.ONBOARDED
        );

        _allow(
            ITerritoryRegistry.TerritoryStatus.PAID,
            Action.ONBOARDING_CONFIRMED,
            ITerritoryRegistry.TerritoryStatus.ONBOARDED
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.PAID,
            Action.PAYMENT_REJECTED,
            ITerritoryRegistry.TerritoryStatus.INVOICED
        );

        _allow(
            ITerritoryRegistry.TerritoryStatus.ONBOARDED,
            Action.ADD_DOCUMENT,
            ITerritoryRegistry.TerritoryStatus.ONBOARDED
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.ONBOARDED,
            Action.REQUEST_VALIDATION,
            ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED
        );

        _allow(
            ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED,
            Action.WITHDRAW_VALIDATION_REQUEST,
            ITerritoryRegistry.TerritoryStatus.ONBOARDED
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED,
            Action.DECLINE_VALIDATION,
            ITerritoryRegistry.TerritoryStatus.ONBOARDED
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED,
            Action.ACCEPT_VALIDATION,
            ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION
        );

        _allow(
            ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION,
            Action.REQUEST_REVISION,
            ITerritoryRegistry.TerritoryStatus.REVISION
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION,
            Action.REJECT,
            ITerritoryRegistry.TerritoryStatus.REJECTED
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION,
            Action.VALIDATE,
            ITerritoryRegistry.TerritoryStatus.VALIDATED
        );

        _allow(
            ITerritoryRegistry.TerritoryStatus.REVISION,
            Action.ADD_DOCUMENT,
            ITerritoryRegistry.TerritoryStatus.REVISION
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.REVISION,
            Action.RESUBMIT,
            ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION
        );

        // REJECTED: nothing.

        _allow(
            ITerritoryRegistry.TerritoryStatus.VALIDATED,
            Action.RECORD_ISSUANCE,
            ITerritoryRegistry.TerritoryStatus.VALIDATED
        );

        _allow(
            ITerritoryRegistry.TerritoryStatus.EXPIRED, Action.ADD_DOCUMENT, ITerritoryRegistry.TerritoryStatus.EXPIRED
        );
        _allow(
            ITerritoryRegistry.TerritoryStatus.EXPIRED,
            Action.REQUEST_VALIDATION,
            ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED
        );
        // Issuance after expiry is allowed when the verified period lies inside the validity term
        // (that check belongs to VintageRegistry); the territory only requires a past validation.
        _allow(
            ITerritoryRegistry.TerritoryStatus.EXPIRED,
            Action.RECORD_ISSUANCE,
            ITerritoryRegistry.TerritoryStatus.EXPIRED
        );
    }

    function _allow(ITerritoryRegistry.TerritoryStatus s, Action a, ITerritoryRegistry.TerritoryStatus to) internal {
        allowed[s] |= 1 << uint256(a);
        next[s][a] = to;
    }

    function _isAllowed(ITerritoryRegistry.TerritoryStatus s, Action a) internal view returns (bool) {
        return allowed[s] & (1 << uint256(a)) != 0;
    }

    function test_matrix_everyStatusEveryAction() public {
        uint256 checked;
        for (uint256 si = FIRST_STATUS; si <= LAST_STATUS; ++si) {
            ITerritoryRegistry.TerritoryStatus s = ITerritoryRegistry.TerritoryStatus(si);
            for (uint256 ai; ai < ACTIONS; ++ai) {
                Action a = Action(ai);
                uint256 snap = vm.snapshotState();
                uint256 id = _driveTo(s);
                assertEq(uint256(_status(id)), si, "driver reached wrong status");

                (bool ok, bytes memory ret) = _attempt(a, id);
                if (_isAllowed(s, a)) {
                    assertTrue(
                        ok,
                        string.concat("allowed action failed: status ", vm.toString(si), " action ", vm.toString(ai))
                    );
                    assertEq(uint256(_status(id)), uint256(next[s][a]), "wrong target status");
                } else {
                    assertFalse(
                        ok,
                        string.concat(
                            "forbidden action succeeded: status ", vm.toString(si), " action ", vm.toString(ai)
                        )
                    );
                    bytes4 expected = a == Action.RECORD_ISSUANCE
                        ? ITerritoryRegistry.NotValidatedYet.selector
                        : ITerritoryRegistry.InvalidStatus.selector;
                    assertEq(
                        bytes4(ret),
                        expected,
                        string.concat("unexpected revert: status ", vm.toString(si), " action ", vm.toString(ai))
                    );
                    assertEq(uint256(_status(id)), si, "status changed on revert");
                }
                ++checked;
                vm.revertToState(snap);
            }
        }
        assertEq(checked, (LAST_STATUS - FIRST_STATUS + 1) * ACTIONS);
    }

    /// @dev Calls the action as its authorised actor with valid arguments.
    function _attempt(Action a, uint256 id) internal returns (bool ok, bytes memory ret) {
        address vvbActor = vvb;
        bytes memory data;
        address actor = proponent;
        if (a == Action.UPDATE_GEOMETRY) {
            data = abi.encodeCall(ITerritoryRegistry.updateGeometry, (id, keccak256("geometry-2")));
        } else if (a == Action.ADD_DOCUMENT) {
            data = abi.encodeCall(ITerritoryRegistry.addDocument, (id, DOC_TITLE, HASH, URI));
        } else if (a == Action.SUBMIT) {
            // documents are attached first so that only the status decides
            _ensureOnboardingDocs(id);
            data = abi.encodeCall(ITerritoryRegistry.submit, (id));
        } else if (a == Action.WITHDRAW_SUBMISSION) {
            data = abi.encodeCall(ITerritoryRegistry.withdrawSubmission, (id));
        } else if (a == Action.INVOICE_ISSUED) {
            actor = address(invoices);
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingInvoiceIssued, (id));
        } else if (a == Action.PAYMENT_CLAIMED) {
            actor = address(invoices);
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingPaymentClaimed, (id));
        } else if (a == Action.ONBOARDING_CONFIRMED) {
            actor = address(invoices);
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingConfirmed, (id));
        } else if (a == Action.PAYMENT_REJECTED) {
            actor = address(invoices);
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingPaymentRejected, (id));
        } else if (a == Action.REQUEST_VALIDATION) {
            data = abi.encodeCall(ITerritoryRegistry.requestValidation, (id, vvbToken, STANDARD_1));
        } else if (a == Action.WITHDRAW_VALIDATION_REQUEST) {
            data = abi.encodeCall(ITerritoryRegistry.withdrawValidationRequest, (id));
        } else if (a == Action.DECLINE_VALIDATION) {
            actor = vvbActor;
            data = abi.encodeCall(ITerritoryRegistry.declineValidation, (id, HASH));
        } else if (a == Action.ACCEPT_VALIDATION) {
            actor = vvbActor;
            data = abi.encodeCall(ITerritoryRegistry.acceptValidation, (id));
        } else if (a == Action.REQUEST_REVISION) {
            actor = vvbActor;
            data = abi.encodeCall(ITerritoryRegistry.requestRevision, (id, HASH));
        } else if (a == Action.RESUBMIT) {
            data = abi.encodeCall(ITerritoryRegistry.resubmitForValidation, (id));
        } else if (a == Action.REJECT) {
            actor = vvbActor;
            data = abi.encodeCall(ITerritoryRegistry.reject, (id, HASH));
        } else if (a == Action.VALIDATE) {
            actor = vvbActor;
            data = abi.encodeCall(
                ITerritoryRegistry.validate,
                (id, METHOD_S1, ITerritoryRegistry.Article6Mode.NONE, uint64(block.timestamp) + VALIDITY, true, HASH)
            );
        } else if (a == Action.RECORD_ISSUANCE) {
            actor = issuanceManager;
            data = abi.encodeCall(ITerritoryRegistry.recordIssuance, (id));
        }
        vm.prank(actor);
        (ok, ret) = address(registry).call(data);
    }

    /// @dev Attaches the onboarding document set to a DRAFT territory so that SUBMIT is decided
    ///      by status alone. Territories past DRAFT already carry it from the drivers.
    function _ensureOnboardingDocs(uint256 id) internal {
        if (_status(id) != ITerritoryRegistry.TerritoryStatus.DRAFT) return;
        _addDoc(id, DOC_GEOMETRY);
        _addDoc(id, DOC_TITLE);
    }
}

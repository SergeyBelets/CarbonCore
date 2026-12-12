// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {Test} from "forge-std/Test.sol";
import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {TerritoryRegistry} from "../../src/registry/TerritoryRegistry.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @dev Random walk over all territory actions. Failed calls are expected and ignored;
///      the invariants are checked against a shadow record of pinned standards and terminal states.
contract TerritoryHandler is Test {
    TerritoryRegistry internal registry;
    address internal proponent;
    address internal vvb;
    address internal invoices;
    address internal issuanceManager;
    uint256 internal proponentToken;
    uint256 internal vvbToken;
    uint256 internal constant STANDARD = 1;
    uint256 internal constant METHOD = 100;
    uint256 internal constant DOC_A = 1;
    uint256 internal constant DOC_B = 2;
    uint256 internal constant DOC_S = 10;

    mapping(uint256 => uint256) public pinnedStandard;
    mapping(uint256 => bool) public everRejected;
    uint256 public calls;
    uint256 public pinnedHits;
    uint256 public expiredHits;

    constructor(
        TerritoryRegistry registry_,
        address proponent_,
        address vvb_,
        address invoices_,
        address issuanceManager_,
        uint256 proponentToken_,
        uint256 vvbToken_
    ) {
        registry = registry_;
        proponent = proponent_;
        vvb = vvb_;
        invoices = invoices_;
        issuanceManager = issuanceManager_;
        proponentToken = proponentToken_;
        vvbToken = vvbToken_;
    }

    function act(uint256 actionSeed, uint256 idSeed, uint256 warpSeed) external {
        ++calls;
        uint256 count = registry.territoryCount();
        uint256 action = actionSeed % 36;
        if ((action == 0 && count < 5) || count == 0) {
            vm.prank(proponent);
            registry.createTerritory(proponentToken, keccak256(abi.encode(calls)));
            return;
        }
        uint256 id = (idSeed % count) + 1;
        vm.warp(block.timestamp + (warpSeed % 20 days));
        if (action >= 18) {
            _advance(id);
            return;
        }
        bytes memory data;
        address actor = proponent;
        if (action == 1) {
            data = abi.encodeCall(ITerritoryRegistry.addDocument, (id, DOC_A, keccak256("a"), "u"));
        } else if (action == 2) {
            data = abi.encodeCall(ITerritoryRegistry.addDocument, (id, DOC_B, keccak256("b"), "u"));
        } else if (action == 3) {
            data = abi.encodeCall(ITerritoryRegistry.addDocument, (id, DOC_S, keccak256("s"), "u"));
        } else if (action == 4) {
            data = abi.encodeCall(ITerritoryRegistry.submit, (id));
        } else if (action == 5) {
            data = abi.encodeCall(ITerritoryRegistry.withdrawSubmission, (id));
        } else if (action == 6) {
            actor = invoices;
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingInvoiceIssued, (id));
        } else if (action == 7) {
            actor = invoices;
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingPaymentClaimed, (id));
        } else if (action == 8) {
            actor = invoices;
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingConfirmed, (id));
        } else if (action == 9) {
            actor = invoices;
            data = abi.encodeCall(ITerritoryRegistry.onOnboardingPaymentRejected, (id));
        } else if (action == 10) {
            data = abi.encodeCall(ITerritoryRegistry.requestValidation, (id, vvbToken, STANDARD));
        } else if (action == 11) {
            data = abi.encodeCall(ITerritoryRegistry.withdrawValidationRequest, (id));
        } else if (action == 12) {
            actor = vvb;
            data = abi.encodeCall(ITerritoryRegistry.acceptValidation, (id));
        } else if (action == 13) {
            actor = vvb;
            data = abi.encodeCall(ITerritoryRegistry.requestRevision, (id, keccak256("c")));
        } else if (action == 14) {
            data = abi.encodeCall(ITerritoryRegistry.resubmitForValidation, (id));
        } else if (action == 15) {
            actor = vvb;
            data = abi.encodeCall(ITerritoryRegistry.reject, (id, keccak256("r")));
        } else if (action == 16) {
            actor = vvb;
            data = abi.encodeCall(
                ITerritoryRegistry.validate,
                (
                    id,
                    METHOD,
                    ITerritoryRegistry.Article6Mode.NONE,
                    uint64(block.timestamp + 90 days),
                    true,
                    keccak256("v")
                )
            );
        } else {
            actor = issuanceManager;
            data = abi.encodeCall(ITerritoryRegistry.recordIssuance, (id));
        }
        _call(id, actor, data);
    }

    /// @dev Takes the next happy-path step for the current status so the walk reaches deep states.
    function _advance(uint256 id) internal {
        ITerritoryRegistry.TerritoryStatus s = registry.statusOf(id);
        if (s == ITerritoryRegistry.TerritoryStatus.DRAFT) {
            _call(id, proponent, abi.encodeCall(ITerritoryRegistry.addDocument, (id, DOC_A, keccak256("a"), "u")));
            _call(id, proponent, abi.encodeCall(ITerritoryRegistry.addDocument, (id, DOC_B, keccak256("b"), "u")));
            _call(id, proponent, abi.encodeCall(ITerritoryRegistry.submit, (id)));
        } else if (s == ITerritoryRegistry.TerritoryStatus.SUBMITTED) {
            _call(id, invoices, abi.encodeCall(ITerritoryRegistry.onOnboardingInvoiceIssued, (id)));
        } else if (s == ITerritoryRegistry.TerritoryStatus.INVOICED || s == ITerritoryRegistry.TerritoryStatus.PAID) {
            _call(id, invoices, abi.encodeCall(ITerritoryRegistry.onOnboardingConfirmed, (id)));
        } else if (s == ITerritoryRegistry.TerritoryStatus.ONBOARDED || s == ITerritoryRegistry.TerritoryStatus.EXPIRED)
        {
            _call(id, proponent, abi.encodeCall(ITerritoryRegistry.addDocument, (id, DOC_S, keccak256("s"), "u")));
            _call(id, proponent, abi.encodeCall(ITerritoryRegistry.requestValidation, (id, vvbToken, STANDARD)));
        } else if (s == ITerritoryRegistry.TerritoryStatus.VVB_REQUESTED) {
            _call(id, vvb, abi.encodeCall(ITerritoryRegistry.acceptValidation, (id)));
        } else if (s == ITerritoryRegistry.TerritoryStatus.REVISION) {
            _call(id, proponent, abi.encodeCall(ITerritoryRegistry.resubmitForValidation, (id)));
        } else if (s == ITerritoryRegistry.TerritoryStatus.UNDER_VALIDATION) {
            _call(
                id,
                vvb,
                abi.encodeCall(
                    ITerritoryRegistry.validate,
                    (
                        id,
                        METHOD,
                        ITerritoryRegistry.Article6Mode.NONE,
                        uint64(block.timestamp + 90 days),
                        true,
                        keccak256("v")
                    )
                )
            );
        } else if (s == ITerritoryRegistry.TerritoryStatus.VALIDATED) {
            _call(id, issuanceManager, abi.encodeCall(ITerritoryRegistry.recordIssuance, (id)));
        }
    }

    function _call(uint256 id, address actor, bytes memory data) internal {
        vm.prank(actor);
        (bool ok,) = address(registry).call(data);
        if (!ok) return;
        ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
        if (t.standardPinned && pinnedStandard[id] == 0) pinnedStandard[id] = t.standardId;
        if (t.status == ITerritoryRegistry.TerritoryStatus.REJECTED) everRejected[id] = true;
        if (t.standardPinned) ++pinnedHits;
        if (t.status == ITerritoryRegistry.TerritoryStatus.EXPIRED) ++expiredHits;
    }
}

contract TerritoryInvariantsTest is TerritoryRegistryBase {
    TerritoryHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new TerritoryHandler(
            registry, proponent, vvb, address(invoices), issuanceManager, proponentToken, vvbToken
        );
        targetContract(address(handler));
    }

    /// @dev A pinned standard never changes or unpins; REJECTED is terminal;
    ///      no territory is ever NONE; issuances only after validation.
    function invariant_territoryRules() public view {
        uint256 count = registry.territoryCount();
        for (uint256 id = 1; id <= count; ++id) {
            ITerritoryRegistry.Territory memory t = registry.getTerritory(id);
            assertTrue(t.status != ITerritoryRegistry.TerritoryStatus.NONE);
            uint256 pinned = handler.pinnedStandard(id);
            if (pinned != 0) {
                assertTrue(t.standardPinned, "standard unpinned");
                assertEq(t.standardId, pinned, "pinned standard changed");
            }
            if (handler.everRejected(id)) {
                assertEq(uint256(t.status), uint256(ITerritoryRegistry.TerritoryStatus.REJECTED), "left REJECTED");
            }
            if (t.issuedVintages > 0) assertTrue(t.standardPinned, "issuance without validation");
            if (t.status == ITerritoryRegistry.TerritoryStatus.VALIDATED) {
                assertGe(t.validUntil, block.timestamp, "VALIDATED past validUntil");
            }
        }
    }
}

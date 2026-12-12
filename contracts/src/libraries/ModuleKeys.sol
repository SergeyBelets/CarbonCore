// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

/// @title ModuleKeys
/// @notice AddressBook keys of CarbonCore modules.
library ModuleKeys {
    bytes32 internal constant PARTICIPANT_NFT = keccak256("CarbonCore.ParticipantNFT");
    bytes32 internal constant ROLE_REGISTRY = keccak256("CarbonCore.RoleRegistry");
    bytes32 internal constant REFERENCE_REGISTRY = keccak256("CarbonCore.ReferenceRegistry");
    bytes32 internal constant STANDARDS_REGISTRY = keccak256("CarbonCore.StandardsRegistry");
    bytes32 internal constant TERRITORY_REGISTRY = keccak256("CarbonCore.TerritoryRegistry");
    bytes32 internal constant VINTAGE_REGISTRY = keccak256("CarbonCore.VintageRegistry");
    bytes32 internal constant INVOICE_MANAGER = keccak256("CarbonCore.InvoiceManager");
    bytes32 internal constant ISSUANCE_MANAGER = keccak256("CarbonCore.IssuanceManager");
    bytes32 internal constant RETIREMENT_REGISTRY = keccak256("CarbonCore.RetirementRegistry");
    bytes32 internal constant OTC_MARKET = keccak256("CarbonCore.OTCMarket");
    bytes32 internal constant SPONSORSHIP_POLICY = keccak256("CarbonCore.SponsorshipPolicy");
}

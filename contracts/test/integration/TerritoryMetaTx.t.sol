// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";
import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice Meta-transactions through the ERC-2771 forwarder: the relayer pays gas,
///         the signer is the acting participant.
contract TerritoryMetaTxTest is TerritoryRegistryBase {
    function _request(uint256 signerPk, address from, bytes memory data)
        internal
        view
        returns (ERC2771Forwarder.ForwardRequestData memory)
    {
        return _requestFor(signerPk, from, address(registry), data);
    }

    function test_metaTx_createTerritoryAsSigner() public {
        assertTrue(registry.isTrustedForwarder(address(forwarder)));
        ERC2771Forwarder.ForwardRequestData memory req = _request(
            proponentPk, proponent, abi.encodeCall(ITerritoryRegistry.createTerritory, (proponentToken, GEOMETRY))
        );
        vm.prank(relayer);
        forwarder.execute(req);
        assertEq(registry.territoryCount(), 1);
        assertEq(registry.getTerritory(1).proponentTokenId, proponentToken);
    }

    function test_metaTx_wrongSignerRejected() public {
        (, uint256 otherPk) = makeAddrAndKey("other");
        ERC2771Forwarder.ForwardRequestData memory req = _request(
            otherPk, proponent, abi.encodeCall(ITerritoryRegistry.createTerritory, (proponentToken, GEOMETRY))
        );
        vm.prank(relayer);
        vm.expectRevert();
        forwarder.execute(req);
        assertEq(registry.territoryCount(), 0);
    }

    function test_directCallByRelayer_isNotProponent() public {
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(ITerritoryRegistry.NotTokenOwner.selector, proponentToken, relayer));
        registry.createTerritory(proponentToken, GEOMETRY);
    }
}

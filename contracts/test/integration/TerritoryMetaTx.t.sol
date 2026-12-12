// SPDX-License-Identifier: LicenseRef-CarbonCore-Proprietary
pragma solidity 0.8.33;

import {ERC2771Forwarder} from "@openzeppelin/contracts/metatx/ERC2771Forwarder.sol";
import {TerritoryRegistryBase} from "../utils/TerritoryRegistryBase.sol";
import {ITerritoryRegistry} from "../../src/interfaces/ITerritoryRegistry.sol";

/// @notice Meta-transactions through the ERC-2771 forwarder: the relayer pays gas,
///         the signer is the acting participant.
contract TerritoryMetaTxTest is TerritoryRegistryBase {
    bytes32 internal constant FORWARD_REQUEST_TYPEHASH = keccak256(
        "ForwardRequest(address from,address to,uint256 value,uint256 gas,uint256 nonce,uint48 deadline,bytes data)"
    );

    function _domainSeparator() internal view returns (bytes32) {
        (, string memory name, string memory version, uint256 chainId, address verifyingContract,,) =
            forwarder.eip712Domain();
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes(version)),
                chainId,
                verifyingContract
            )
        );
    }

    function _request(uint256 signerPk, address from, bytes memory data)
        internal
        view
        returns (ERC2771Forwarder.ForwardRequestData memory req)
    {
        bytes32 domainSeparator = _domainSeparator();
        uint48 deadline = uint48(block.timestamp + 1 hours);
        bytes32 structHash = keccak256(
            abi.encode(
                FORWARD_REQUEST_TYPEHASH,
                from,
                address(registry),
                uint256(0),
                uint256(500_000),
                forwarder.nonces(from),
                deadline,
                keccak256(data)
            )
        );
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(signerPk, keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash)));
        req = ERC2771Forwarder.ForwardRequestData({
            from: from,
            to: address(registry),
            value: 0,
            gas: 500_000,
            deadline: deadline,
            data: data,
            signature: abi.encodePacked(r, s, v)
        });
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

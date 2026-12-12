// EIP-712 definition of the OpenZeppelin ERC2771Forwarder request, shared by the relayer and the frontend.

import type { Address, Hex } from "viem";

export const forwardRequestTypes = {
  ForwardRequest: [
    { name: "from", type: "address" },
    { name: "to", type: "address" },
    { name: "value", type: "uint256" },
    { name: "gas", type: "uint256" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint48" },
    { name: "data", type: "bytes" },
  ],
} as const;

export function forwarderDomain(name: string, chainId: number, forwarder: Address) {
  return { name, version: "1", chainId, verifyingContract: forwarder } as const;
}

/// Request as sent to the relayer (JSON: integers are decimal strings).
export interface RelayRequestBody {
  request: {
    from: Address;
    to: Address;
    value: string;
    gas: string;
    deadline: string;
    data: Hex;
    signature: Hex;
  };
  /// ParticipantNFT profile the sponsored call is counted against; must be owned by `from`.
  tokenId: string;
}

export interface RelayResponseBody {
  usageTxHash: Hex;
  txHash: Hex;
}

export interface RelayErrorBody {
  error: string;
  message: string;
}

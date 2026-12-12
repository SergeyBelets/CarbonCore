// Sponsored calls: EIP-712 ForwardRequest signed in the wallet and submitted to the relayer.

import { getAccount, signTypedData } from "@wagmi/core";
import { concatHex, sliceHex, type Address, type Hex } from "viem";
import { forwardRequestTypes, forwarderDomain, type RelayErrorBody, type RelayRequestBody, type RelayResponseBody } from "../../../shared/metatx.ts";
import { contracts, publicClient } from "../contracts/contracts.ts";
import { config, network, relayerUrl } from "../env.ts";
import { wagmiConfig } from "../wallet/wallet.ts";

export async function isSponsored(target: Address, data: Hex, tokenId: bigint | null): Promise<boolean> {
  if (tokenId === null) return false;
  return publicClient.readContract({
    ...contracts.sponsorshipPolicy,
    functionName: "isSponsored",
    args: [target, sliceHex(data, 0, 4), tokenId],
  });
}

export class RelayRejected extends Error {
  readonly code: string;
  constructor(body: RelayErrorBody) {
    super(`${body.error}: ${body.message}`);
    this.code = body.error;
  }
}

export async function sendSponsored(target: Address, data: Hex, tokenId: bigint): Promise<Hex> {
  const from = getAccount(wagmiConfig).address;
  if (!from) throw new Error("Wallet is not connected");

  // Gas of the inner call exactly as the forwarder will make it (ERC-2771 appends the sender).
  const gas = await publicClient.estimateGas({ account: contracts.forwarder.address, to: target, data: concatHex([data, from]) });
  const nonce = await publicClient.readContract({ ...contracts.forwarder, functionName: "nonces", args: [from] });
  const block = await publicClient.getBlock();
  const deadline = Number(block.timestamp) + config.frontend.metaTxDeadlineSeconds;

  const signature = await signTypedData(wagmiConfig, {
    domain: forwarderDomain(config.contracts.forwarderName, network.chainId, contracts.forwarder.address),
    types: forwardRequestTypes,
    primaryType: "ForwardRequest",
    message: { from, to: target, value: 0n, gas, nonce, deadline, data },
  });

  const body: RelayRequestBody = {
    request: { from, to: target, value: "0", gas: gas.toString(), deadline: String(deadline), data, signature },
    tokenId: tokenId.toString(),
  };
  const res = await fetch(`${relayerUrl}/relay`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  const json = (await res.json()) as RelayResponseBody | RelayErrorBody;
  if (!res.ok) throw new RelayRejected(json as RelayErrorBody);
  return (json as RelayResponseBody).txHash;
}

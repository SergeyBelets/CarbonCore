// Transaction pipeline: simulate → decode custom errors → sign (direct or sponsored) → wait for receipt.
// No gas fallbacks: gas comes from the wallet / node estimate, and every failure is shown.

import { getAccount, sendTransaction } from "@wagmi/core";
import { encodeFunctionData, type Abi, type Address, type Hex, type TransactionReceipt } from "viem";
import { config } from "../env.ts";
import { isSponsored, sendSponsored } from "../metatx/relayer.ts";
import { getState } from "../state/store.ts";
import { isRightChain, wagmiConfig } from "../wallet/wallet.ts";
import { errorAbi, publicClient } from "./contracts.ts";
import { waitForIndexedBlock } from "../data/indexer.ts";

export interface Call {
  address: Address;
  abi: Abi;
  functionName: string;
  args: readonly unknown[];
}

export type Stage = "simulating" | "signing" | "pending" | "indexing" | "confirmed";

export interface TxResult {
  hash: Hex;
  receipt: TransactionReceipt;
  sponsored: boolean;
}

export function encode(call: Call): Hex {
  return encodeFunctionData({ abi: call.abi, functionName: call.functionName, args: call.args });
}

/// Who pays the gas for this call with the active profile.
export async function gasPayer(call: Call): Promise<"sponsored" | "user"> {
  return (await isSponsored(call.address, encode(call), getState().activeProfile)) ? "sponsored" : "user";
}

export async function execute(call: Call, onStage: (stage: Stage) => void): Promise<TxResult> {
  const account = getAccount(wagmiConfig).address;
  if (!account) throw new Error("Wallet is not connected");
  if (!isRightChain()) throw new Error("Wrong network");

  onStage("simulating");
  await publicClient.simulateContract({
    account,
    address: call.address,
    abi: [...call.abi, ...errorAbi],
    functionName: call.functionName,
    args: call.args,
  });

  const data = encode(call);
  const profile = getState().activeProfile;
  const sponsored = await isSponsored(call.address, data, profile);

  onStage("signing");
  const hash = sponsored && profile !== null
    ? await sendSponsored(call.address, data, profile)
    : await sendTransaction(wagmiConfig, { to: call.address, data });

  onStage("pending");
  const receipt = await publicClient.waitForTransactionReceipt({ hash, confirmations: config.frontend.confirmations });
  if (receipt.status !== "success") throw new Error(`Transaction ${hash} reverted`);
  onStage("indexing");
  await waitForIndexedBlock(receipt.blockNumber);
  onStage("confirmed");
  return { hash, receipt, sponsored };
}

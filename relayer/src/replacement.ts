// No transaction is submitted. The same account nonce must already be consumed on the canonical chain.
import { isHash, type Hex, type PublicClient } from "viem";
import type { Treasury } from "./budget.ts";

export async function accountReplacement(treasury: Treasury, client: PublicClient,
  original: Hex, mined: Hex, reference: string) {
  const snapshot = treasury.status();
  const hold = snapshot.pending.find(entry => entry.hash === original);
  if (!hold || !isHash(mined) || !isHash(original) || original === mined || snapshot.state.pause !== "UNCERTAIN") {
    throw Error("No matching unresolved hold");
  }
  const [chain, tx, receipt, tip] = await Promise.all([
    client.getChainId(), client.getTransaction({ hash: mined }), client.getTransactionReceipt({ hash: mined }),
    client.getBlockNumber({ cacheTime: 0 }),
  ]);
  if (snapshot.state.scope !== chain + ":" + tx.from.toLowerCase() || tx.from.toLowerCase() !== receipt.from.toLowerCase() ||
      tx.nonce !== hold.nonce || tx.hash !== mined || receipt.transactionHash !== mined ||
      tx.blockHash !== receipt.blockHash || tx.blockNumber !== receipt.blockNumber ||
      tip + 1n - receipt.blockNumber < BigInt(treasury.limits.confirmations)) throw Error("Invalid replacement or depth");
  const block = await client.getBlock({ blockNumber: receipt.blockNumber });
  if (block.hash !== receipt.blockHash || !block.transactions.includes(mined)) throw Error("Noncanonical receipt");
  treasury.settle(original, block.number, block.timestamp, receipt.gasUsed * receipt.effectiveGasPrice, { mined, reference });
}

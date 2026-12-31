// Used only by the local restart test. No production config, credentials or log of signed bodies.
import type { AddressInfo } from "node:net";
import { createPublicClient, createWalletClient, http } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { config } from "../../config/config.js";
import type { Deployment } from "../../config/config.d.ts";
import { keys, localChain } from "./anvil.ts";
import { assertReady, type RelayContext } from "../src/relay.ts";
import { createRelayServer } from "../src/server.ts";

const [rpc, manifest, mode] = process.argv.slice(2);
if (rpc !== "http://127.0.0.1:18545" || !manifest || !process.send) throw new Error("Local restart test only");
const chain = localChain(rpc);
const deployment: Deployment = JSON.parse(manifest);
const transport = http(rpc, { retryCount: 0 });
const client = createPublicClient({ chain, transport });
const ctx: RelayContext = {
  publicClient: client,
  walletClient: createWalletClient({ chain, transport, account: privateKeyToAccount(keys.relayer) }),
  deployment, limits: config.relayer,
};
await assertReady(ctx, chain.id);
if (mode === "interrupt") {
  ctx.publicClient = {
    ...client,
    waitForTransactionReceipt: async (args: { hash: `0x${string}` }) => {
      const receipt = await client.waitForTransactionReceipt(args);
      // The parent and a fresh worker must be able to recover without a response body.
      process.exit(receipt.status === "success" ? 0 : 1);
    },
  } as typeof client;
}
const server = createRelayServer(ctx, { allowedOrigins: [], maxBodyBytes: config.relayer.maxBodyBytes });
process.on("disconnect", () => server.close());
server.listen(0, "127.0.0.1", () => process.send?.((server.address() as AddressInfo).port));

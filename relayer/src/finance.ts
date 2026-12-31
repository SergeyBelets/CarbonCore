// Local operator access. The replacement check reads the network. No signing key or public admin API.
import { createPublicClient, http, isHash } from "viem";
import { accountReplacement } from "./replacement.ts";
import { existsSync } from "node:fs";
import { required, selectNetwork } from "../../config/config.js";
import { openControls } from "./policy.ts";

const net = selectNetwork(required(process.env.CARBONCORE_NETWORK, "CARBONCORE_NETWORK"));
const database = required(process.env.CARBONCORE_LEDGER, "CARBONCORE_LEDGER");
if (!existsSync(database)) throw Error("Existing local ledger required");
const { treasury } = openControls(required(process.env.CARBONCORE_RELAY_POLICY, "CARBONCORE_RELAY_POLICY"), database, net.deployment);
try {
  const [cmd, seq, ref, extra, rest] = process.argv.slice(2);
  if (rest) throw Error("Too many arguments");
  if ((cmd === "ack" || cmd === "reopen") && /^[1-9][0-9]*$/.test(seq) && ref && !extra) {
    treasury.acknowledge(Number(seq), ref, cmd === "reopen");
  } else if (cmd === "replacement" && isHash(seq) && isHash(ref) && extra) {
    const url = required(process.env[net.rpcUrlEnv], net.rpcUrlEnv);
    const client = createPublicClient({ transport: http(url, { retryCount: 0 }), cacheTime: 0 });
    try { await accountReplacement(treasury, client, seq, ref, extra); }
    catch { throw Error("Hold unchanged. Check replacement receipt, chain, sender, nonce, depth and scope."); }
  } else if (cmd !== "status" || seq) throw Error("Use status, ack/reopen SEQ REFERENCE or replacement ORIGINAL MINED REFERENCE");
  console.log(JSON.stringify(treasury.status(), null, 2));
} finally { treasury.close(); }

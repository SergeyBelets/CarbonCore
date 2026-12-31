// Local browser fixture only. Do not copy its output into a published build.
import { build } from "vite";
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
if (!process.argv[2]) throw new Error("Pass a dedicated local output directory");
const outDir = resolve(process.argv[2]);
mkdirSync(outDir, { recursive: true });

const formStubs = {
  "env.ts": `
    export const config = {
      moduleKeys: { sponsorshipPolicy: "CarbonCore.SponsorshipPolicy" }, roles: {}, indexer: { pollingSeconds: 12 }, documents: {},
      frontend: { confirmations: 1, indexerWaitSeconds: 60 }, relayer: { receiptWaitMs: 60000 },
    };
    config.relayer.receiptLocal = { intervalMs: 200 };
    config.relayer.receiptNetwork = { intervalMs: 1000 };
    export const deployment = { chainId: 31337, startBlock: 1, addressBook: "0x" + "12".repeat(20), sponsorshipPolicy: "0x" + "ef".repeat(20) };
    export const networkKey = "anvil", network = { chainId: 31337, name: "Anvil" };
    export const indexerStatusUrl = "/fixture", indexerUrl = "/fixture", backendUrl = "/fixture";
  `,
  "@wagmi/core": `
    export const getAccount = () => ({ address: window.scenario.address });
    export const sendTransaction = async (_config, tx) => window.scenario.send("user", tx);
    export const signMessage = () => { throw Error("No signatures in fixtures"); };
  `,
  "wallet/wallet.ts": "export const isRightChain = () => true, wagmiConfig = {};",
  "contracts/contracts.ts": `
    const address = "0x" + "ef".repeat(20);
    export const contracts = { addressBook: { address: "0x" + "12".repeat(20) }, sponsorshipPolicy: { address }, vintageRegistry: {}, issuanceManager: {}, referenceRegistry: {} };
    export const errorAbi = [], tokenAbis = {};
    export const publicClient = {
      getChainId: async () => window.scenario.mode === "wrong-chain" ? 1 : 31337,
      getBlock: async () => ({ number: 100n, hash: "0x" + "91".repeat(32), timestamp: 1000n }),
      readContract: async ({ functionName }) => {
        const s = window.scenario;
        if (functionName === "controlled" || functionName === "operationRequired") return !!s.strict;
        if (functionName === "writesOpen") return s.mode !== "locked";
        if (functionName === "epoch") return 7n;
        if (functionName === "admission") return { evidenceHash: "0x" + "fe".repeat(32) };
        if (functionName === "operation") return {
          epoch: 7n, profile: 1n, signer: s.address, target: address, validUntil: 4000n,
          dataHash: s.digest, serial: 2n, completedBlock: s.mode === "already" ? 88n : 0n,
        };
        if (functionName === "checkSponsoredOperation" && s.mode === "no-grant") throw Error("not current");
        if (functionName === "sponsoredBlock" && window.scenario.mode === "legacy") throw Error("old release");
        if (functionName === "getModule") return window.scenario.mode === "stale" ? window.scenario.address : address;
        return functionName === "store" ? address : 0n;
      },
      simulateContract: async ({ dataSuffix }) => { window.scenario.suffix = dataSuffix; },
      getGasPrice: async () => 1000000000n,
      estimateGas: async () => 21000n,
      waitForTransactionReceipt: async ({ hash }) => {
        window.scenario.receipts++;
        return { transactionHash: hash, blockNumber: 100n, status: "success" };
      },
    };
  `,
  "metatx/relayer.ts": `
    export class RelayRejected extends Error {}
    export const isSponsored = async () => window.scenario.grant();
    export const sendSponsored = async (_a, _b, _c, remember) => {
      remember("0x" + "cd".repeat(32));
      const hash = window.scenario.send("sponsored", { data: _b });
      if (window.scenario.lost) throw new Error("response unavailable");
      return hash;
    };
    export const confirmsOperation = () => window.scenario.mode !== "unrelated";
    export const recoverOperation = async () => window.scenario.hash;
    export const confirmsRequest = () => true;
    export const recoverHash = async () => {
      if (!window.scenario.canRead) throw Error("not yet");
      return window.scenario.hash;
    };
    export const explanation = async () => "";
  `,
};

const readStubs = {
"env.ts": `
 export const config={moduleKeys:{sponsorshipPolicy:"p",vintageRegistry:"v",retirementRegistry:"r"},roles:{},indexer:{pollingSeconds:60},documents:{},frontend:{confirmations:1,indexerWaitSeconds:60},relayer:{receiptWaitMs:60000}};
 export const networkKey="anvil",network={chainId:31337,name:"Anvil"},deployment={};
 export const indexerStatusUrl="/fixture",indexerUrl="/fixture",relayerUrl="/fixture",backendUrl="/fixture";
`,
"@wagmi/core": `
 export const getAccount=()=>({}),sendTransaction=()=>{throw Error("no send")},signMessage=()=>{throw Error("no signing")},signTypedData=()=>{throw Error("no signing")};
`,
"wallet/wallet.ts": "export const isRightChain=()=>true,wagmiConfig={},openConnect=()=>{},switchToConfiguredChain=()=>{};",
"contracts/contracts.ts": `
 const address="0x"+"ef".repeat(20);
 export const contracts={sponsorshipPolicy:{address},vintageRegistry:{address},issuanceManager:{address},addressBook:{address},retirementRegistry:{address},referenceRegistry:{address}};
 export const errorAbi=[],tokenAbis={vintageToken:[]};
 export const publicClient={
  getChainId:async()=>31337,
  getBlock:async(options)=>({number:100n,hash:"0x"+(options&&window.scenario.mode==="new-head"?"87":"91").repeat(32),timestamp:1799020800n}),
  readContract:async({functionName,blockNumber})=>{
   const x=window.scenario;
   if(blockNumber!==x.expected)throw Error("wrong snapshot");
   x.pins++;
   if(functionName==="getModule")return x.mode==="stale"?"0x"+"ac".repeat(20):address;
   if(x.mode==="rpc-offline"&&functionName==="getVintage")throw Error("offline");
   if(functionName in x.values)return x.values[functionName];
   throw Error("not in fixture");
  }
 };
`,
};
const reads = process.argv[3] === "reads";
const stubs = reads ? readStubs : formStubs;
const mock = {
  name: "local-form-fixture", enforce: "pre",
  resolveId(id) {
    const key = id === "./contracts.ts" ? "contracts/contracts.ts" :
      Object.keys(stubs).find((key) => id === key || id.endsWith("/" + key));
    if (key) return "\0forms:" + key;
  },
  load(id) { if (id.startsWith("\0forms:")) return stubs[id.slice(7)]; },
};
await build({
  configFile: false, mode: "anvil", plugins: [mock],
  build: {
    outDir, emptyOutDir: false,
    lib: { entry: join(here, reads ? "reads.ts" : "forms.ts"), formats: ["es"], fileName: () => "forms.js" },
  },
});
writeFileSync(join(outDir, "index.html"),
  '<!DOCTYPE html><meta charset="UTF-8"><title>Local form regression</title>' +
  '<main></main><pre id="result">running</pre><script type=module src="./forms.js"></script>');

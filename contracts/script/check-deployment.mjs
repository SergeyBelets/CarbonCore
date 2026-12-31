#!/usr/bin/env node
// Run from contracts with node script/check-deployment.mjs <network>.
import { required, selectNetwork } from "../../config/config.js";
import { inspectDeployment } from "./deployment-check.mjs";

const name = process.argv[2];
if (!name) throw new Error("Usage: node script/check-deployment.mjs <network>");
const network = selectNetwork(name);
const rpc = required(process.env[network.rpcUrlEnv], `environment variable ${network.rpcUrlEnv}`);
const state = await inspectDeployment(network, rpc);
console.log("Deployment is consistent at block", state.blockNumber, state.blockHash);
console.log("Reference store", state.store, "vintages", state.count, "name history", state.nameHistory);

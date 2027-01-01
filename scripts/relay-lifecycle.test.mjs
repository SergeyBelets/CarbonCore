// From a verified copy of the project. Test-only Anvil deployment and accounts.
// The only listener override restricts the HTTP server to this machine's loopback interface.
import assert from "node:assert/strict";
import { test } from "node:test";
import { cpSync, mkdtempSync, writeFileSync, rmSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { createRequire } from "node:module";
import { spawn, spawnSync } from "node:child_process";
import { createServer } from "node:net";
import { once } from "node:events";
import { setTimeout as delay } from "node:timers/promises";

test("a real relayer process stays locked, reports why, resumes and respects revocation on restart", { timeout: 90000 }, async t => {
  const root = process.cwd();
  mkdirSync(join(root, "contracts/deployments-out"), { recursive: true });
  const src = p => import(pathToFileURL(join(root,p)));
  const require = createRequire(join(root,"package.json"));
  const { createPublicClient, createWalletClient, createTestClient, http, zeroHash } = require("viem");
  const { privateKeyToAccount } = require("viem/accounts");
  const { keys, startNode, localChain } = await src("relayer/test/anvil.ts");
  const { AddressBookAbi, SponsorshipPolicyAbi } = await src("abi/index.ts");
  const dir = mkdtempSync(join(root, "contracts/deployments-out/loopback-cli-"));
  let child, local, exited, serviceOutput="";
  async function freePort() {
    const net = createServer().listen(0,"127.0.0.1");
    await once(net,"listening");
    const port=net.address().port;
    await new Promise(resolve=>net.close(resolve));
    return port;
  }
  const events = [];
  const timed = async (label, work) => {
    for (let n=0;n<65;n++) {
      if (child?.exitCode!=null) throw Error("Relayer process exited at " + label);
      if (await work()) return;
      await delay(175);
    }
    throw Error("Timed out at " + label);
  };
  const stop = async () => {
    if (!child || child.exitCode!==null || child.signalCode) return;
    child.kill("SIGTERM");
    await exited;
  };
  try {
    const rpcPort = await freePort();
    local = await startNode(rpcPort, undefined, true);
    assert.equal(local.rpcUrl,"http://127.0.0.1:"+rpcPort);
    const d=local.deployment;
    assert.equal(d.chainId,31337);
    const chain=localChain(local.rpcUrl), transport=http(local.rpcUrl,{retryCount:0,timeout:5000});
    const client=createPublicClient({chain,transport,cacheTime:0,pollingInterval:100});
    const clock=createTestClient({chain,transport,mode:"anvil"});
    const [admin,registrar,approver,payer]=[keys.admin,keys.deployer,keys.other,keys.relayer].map(x=>privateKeyToAccount(x));
    const book={address:d.addressBook,abi:AddressBookAbi};
    const epoch=await client.readContract({...book,functionName:"epoch"});
    const evidenceHash="0x"+"7".repeat(64);
    const file=join(dir,"test.json"),db=join(dir,"ledger.sqlite");
    const port=await freePort();
    const base="http://127.0.0.1:"+port;
    const env = { CARBONCORE_NETWORK:"anvil",CARBONCORE_ANVIL_RPC_URL:local.rpcUrl,
      CARBONCORE_RELAYER_PORT:String(port), CARBONCORE_RELAY_POLICY:file,CARBONCORE_LEDGER:db };
    for (const section of ["abi","config","shared","relayer/src"]) cpSync(join(root,section),join(dir,section),{recursive:true});
    cpSync(join(root,"relayer/package.json"),join(dir,"relayer/package.json"));
    writeFileSync(join(dir,"config/deployments.json"),JSON.stringify({anvil:d}));
    writeFileSync(file,JSON.stringify({signer:payer.address,book:d.addressBook,epoch:Number(epoch),evidenceHash,
      chainId:31337,groupLimit:3,monitorMs:1000,rpcSeats:8,rpcPerSecond:1000,weights:[4,2,3,1],
      priceCapWei:"6000000000",dailyWei:"1000000000000000000",warnBps:7000,stopBps:9000,maxPending:4,confirmations:1}));
    writeFileSync(join(dir,"loopback.mjs"),"import {Server} from 'node:net';const listen=Server.prototype.listen;Server.prototype.listen=function(port,cb){return listen.call(this,port,'127.0.0.1',cb)};");
    const tx=async(account,target,fn,args=[])=>{
      const wallet=createWalletClient({chain,transport,account});
      const hash=await wallet.writeContract({...target,functionName:fn,args});
      assert.equal((await client.waitForTransactionReceipt({hash,timeout:15000})).status,"success");
    };
    const get=async path=>{
      const res=await fetch(base+path,{signal:AbortSignal.timeout(2000),headers:{connection:"close"}});
      return { status:res.status, body:await res.json() };
    };
    const cli=(...args)=>{
      const call=spawnSync(process.execPath,["relayer/src/finance.ts",...args],{env,cwd:dir,encoding:"utf8",timeout:10000});
      assert.equal(call.status,0,"finance "+args[0]);
      return JSON.parse(call.stdout);
    };
    const launch=async()=>{
      child=spawn(process.execPath,["--import","./loopback.mjs","relayer/src/main.ts"],{cwd:dir,env:{...env,CARBONCORE_RELAYER_PRIVATE_KEY:keys.relayer},stdio:["ignore","pipe","pipe"]});
      exited=once(child,"exit");
      child.stdout.on("data",chunk=>serviceOutput+=String(chunk));
      child.stderr.on("data",chunk=>serviceOutput+=String(chunk));
      await timed("process start",async()=>{try{return (await get("/live")).status===200}catch{return false}});
    };
    const snap=async(step,expected)=>{
      const live=await get("/live"),ready=await get("/ready"),lookup=await get("/operation/"+zeroHash);
      const status=cli("status");
      const record={step,live:live.status,ready:ready.status,lookup:lookup.status,reason:ready.body.reason??"",
        held:status.heldWei,recovery:status.recovery,stop:status.state.pause};
      assert.deepEqual([record.live,record.ready,record.lookup,record.held],[200,expected,202,"0"],step);
      events.push(record);
    };
    await tx(admin,{address:d.sponsorshipPolicy,abi:SponsorshipPolicyAbi},"setRelayer",[payer.address,true]);
    await launch();
    await timed("release stop", async () => cli("status").state.pause === "RELEASE");
    await snap("locked",503);
    const ref=await client.getBlock();
    await tx(admin,book,"proposeAdmission",[epoch,{registrar:registrar.address,approver:approver.address,evidenceHash,checkpoint:ref.number,checkpointHash:ref.hash}]);
    await snap("proposed",503);
    await tx(approver,book,"approveAdmission",[epoch,evidenceHash]);
    await timed("first healthy block",async()=>cli("status").state.healthy>0);
    await snap("one healthy block",503);
    await clock.mine({blocks:1});
    await timed("second healthy block",async()=>cli("status").state.healthy===2);
    await snap("waiting for operator",503);
    const state=cli("status");
    const seq=state.current;
    assert.equal(seq,state.signals.filter(m=>m.reason===state.state.pause).at(-1).seq);
    assert.equal(cli("reopen",String(seq),"TEST-OPEN").state.pause,"");
    await snap("admitted",200);
    await stop();
    await launch();
    await snap("restarted",200);
    await tx(admin,book,"lockWrites");
    await timed("revocation",async()=>cli("status").state.pause==="RELEASE");
    await snap("revoked",503);
    await stop();
    await launch();
    await snap("old policy after restart",503);
    assert.equal(await client.getTransactionCount({address:payer.address}),0);
    assert.match(serviceOutput,/relay-budget/);
    assert.deepEqual(events.map(x=>x.reason), ["RELEASE","RELEASE","RELEASE","RELEASE","","","RELEASE","RELEASE"]);
    assert.deepEqual(events.map(x=>x.recovery), ["OBSERVE","OBSERVE","OBSERVE","OPERATOR","OPEN","OPEN","OBSERVE","OBSERVE"]);
    t.diagnostic("loopback-lifecycle " + JSON.stringify(events));
  } finally {
    await stop();
    if (local) local.stop();
    rmSync(dir,{recursive:true,force:true,maxRetries:3});
  }
});

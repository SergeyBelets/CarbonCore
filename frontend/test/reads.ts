// Real certificate, label, recovery and quota functions. Preset RPC, unavailable index and no wallet.
import { keccak256, stringToHex } from "viem";
import { certificatePage } from "../src/pages/explorer.ts";
import { quotaMessage, RelayRejected, recoverHash } from "../src/metatx/relayer.ts";
import { initState } from "../src/state/store.ts";
import { t } from "../src/i18n/i18n.ts";
const report=document.querySelector("#result")!;
const mount=document.querySelector("main")!;
const rows:any[]=[];
const unit=10n**18n;
const token=("0x"+"7a".repeat(20)),hash=("0x"+"ab".repeat(32)),ticket=("0x"+"cd".repeat(32));
const assert=(ok:unknown,label:string)=>{if(!ok)throw Error(label)};
const marker="Example\u202e Org\u200b";
const visible="Example[U+202E] Org[U+200B]";
const pause=()=>new Promise(r=>setTimeout(r,5));
async function run(){
 for(const locale of ["en","fr"] as const){
  initState(locale);
  const keys=["declared","checked","corrected","disputed"];
  let calls=0;
  window.fetch=async()=>{calls++;return new Response("offline",{status:503})};
  const render=async(status:number,kind:string,mode="ok")=>{
    mount.replaceChildren();
    const meta={status,mode,kind,pins:0,expected:100n,values:{
      retirementCount:1n,getRetirement:{token,holder:token,amount:unit,beneficiary:marker,vintageId:1n,territoryId:1n,purposeHash:hash,timestamp:1781888400n,correspondingAdjustment:false},
      getVintage:{token,territoryId:1n,actualTonnes:kind==="gap"?900n:1000n,verifiedThrough:1781888400n},
      beneficiaryReview:{status,revision:mode==="bad-review"?0n:BigInt(status),organisation:"Revised Org",vvbTokenId:mode==="holder"?0n:7n,reviewer:token,sourceHash:hash},
      registryVersion:mode==="obsolete"?4n:3n,
      reviewSource:mode==="unavailable"?undefined:{version:3n,registry:hash,attestor:token,revoked:mode==="revoked",
        basis:{receipt:1n,revision:BigInt(status),reviewer:7n,beneficiaryId:ticket,
          nameHash:mode==="different-name"?ticket:keccak256(stringToHex("Revised Org")),
          validUntil:mode==="expired"?1799020800n:1800000000n}},
      totalSupply:999n*unit,retiredAmount:unit,isRetirable:kind==="covered"||mode==="inconsistent",
      coverageDecision:{revision:1n,basisHash:hash,vvbTokenId:7n,kind:3,blockNumber:mode==="late-basis"?101n:88n},
      lockedBalance:0n,bufferStatus:1
    }};
    (window as any).scenario=meta;
    await certificatePage(mount as HTMLElement,["1"]);
    for(let i=0;i<80;i++){
      if(mount.querySelector(".certificate,.live-data .notice"))break;
      await pause();
    }
    const content=mount.textContent!;
    const title=locale+" "+kind+" "+mode+" "+status;
    const unavailable=["stale","new-head","inconsistent","late-basis","bad-review","rpc-offline"].includes(mode);
    if(unavailable){
      assert(!mount.querySelector(".certificate"),"stale card "+title);
      assert(content.includes(t("read.unknown"))&&!!mount.querySelector(".notice button"),"no retry "+title);
    }else{
      assert(!!mount.querySelector(".certificate"),"no card "+title+" "+content.slice(0,164));
      assert(content.includes(t("read.permanent"))&&content.includes(visible)&&!content.includes("\u202e"),"label "+title);
      assert(!!mount.querySelector("bdi.organisation"),"bidi "+title);
      const expired=["obsolete","expired","unavailable","different-name"].includes(mode);
      const key=mode==="revoked"?"read.revoked":expired?"read.noBasis":"read."+keys[status];
      assert(content.includes(t(key as any)),"name status "+title);
      if(expired||mode==="revoked")assert(!content.includes(t("read.checked")),"old source looked current");
      if(mode==="holder")assert(content.includes(t("read.holderDispute")),"wrong identity in dispute");
      if(mode==="ok"&&(status===1||status===2))assert(content.includes(ticket)&&content.includes(t("read.basisVersion")),"source missing");
      assert(content.includes("Revised Org")===(status===2),"new name "+title);
      assert(content.includes(t("read.waitTx")),"missing tx "+title);
      assert(content.includes(t("certificate.covered"))===(kind==="covered"),"covered "+title);
      assert(content.includes(t("read.lock"))===(kind==="lock"),"lock "+title);
      assert(content.includes(t("read.blocked"))===(kind==="gap"),"gap "+title);
      if(kind==="gap")assert(content.includes(t("certificate.shortfall",{tonnes:"100"})),"gap size "+title);
      assert(meta.pins>=10,"block pinning "+title);
    }
    rows.push({locale,group:"certificate",status,kind,mode,result:unavailable?"UNCONFIRMED":"SHOWN"});
  };
  for(let status=0;status<4;status++)for(const kind of ["gap","lock","covered"])await render(status,kind);
  for(const mode of ["stale","new-head","inconsistent","late-basis","bad-review","rpc-offline"])await render(1,"gap",mode);
  for(const mode of ["obsolete","expired","unavailable","different-name","revoked"])await render(1,"gap",mode);
  await render(3,"gap","holder");
  mount.replaceChildren();
  assert(calls>0,"index offline fixture");
  for(const [key,q] of [
    ["midnight",{reason:"DAILY_LIMIT",used:1,limit:1,resetAt:1799020800}],
    ["leap",{reason:"DAILY_LIMIT",used:12,limit:10,resetAt:Date.UTC(2028,1,29)/1000}],
    ["no-time",{reason:"DAILY_LIMIT",used:3,limit:3}],
    ["role",{reason:"ROLE_REQUIRED"}],["disabled",{reason:"DISABLED"}],["unknown",undefined]
  ] as const){
    const text=quotaMessage(q as any);assert(text.length>0,"empty quota");
    const hasTime=key==="midnight"||key==="leap";
    assert(text.includes("UTC")===hasTime,"time "+key);
    if(key==="midnight")assert(text.includes("2027-01-04 00:00:00")&&text.includes("1/1"),"reset");
    if(key==="leap")assert(text.includes("2028-02-29 00:00:00")&&text.includes("12/10"),"leap");
    rows.push({locale,group:"quota",mode:key,result:hasTime?"UTC":"NO_PROMISE",text});
  }
  for(const [error,key] of [["BUSY","tx.busy"],["NOT_READY","tx.noRelay"]]){
    const message=new RelayRejected({error} as any).message;
    assert(message===t(key as any)&&!message.includes("UTC"),error);
    rows.push({locale,group:"quota",mode:error,result:"NO_PROMISE",text:message});
  }
  for(const [mode,status,over] of [
    ["found",200,{}],["unknown",202,{}],["offline",503,{}],["other-id",200,{requestId:hash}],
    ["different-usage",200,{usageTxHash:ticket}],["missing-hash",200,{txHash:null}],["missing-id",200,{requestId:null}]
  ] as const){
    const used: Array<[string, string, RequestCache | undefined]> = [];
    window.fetch=async(url,o)=>{
      used.push([String(url),o?.method??"GET",o?.cache]);
      return new Response(JSON.stringify({requestId:ticket,txHash:hash,usageTxHash:hash,...over}),{status});
    };
    let answer="";
    try{answer=await recoverHash(ticket as any)}catch{answer="UNKNOWN";}
    assert(answer===(mode==="found"?hash:"UNKNOWN"),"recovery "+mode);
    assert(JSON.stringify(used)===JSON.stringify([["/fixture/result/"+ticket,"GET","no-store"]]),"method "+mode);
    rows.push({locale,group:"result",mode,result:answer==="UNKNOWN"?"UNKNOWN":"ONE_HASH",sends:0});
  }
 }
 mount.textContent="PASS "+rows.length;
 report.textContent=JSON.stringify(rows);
}
run().catch(e=>{mount.textContent="FAIL "+rows.length;report.textContent=String(e.stack)});

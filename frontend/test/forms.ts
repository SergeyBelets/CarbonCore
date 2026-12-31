// Real action forms and transaction pipeline with an in-page wallet, RPC and index fixture.
import { renderAction } from "../src/ui/actions.ts";
import { initState, setState } from "../src/state/store.ts";
import { verifyDocument } from "../src/documents/documents.ts";
import { config } from "../src/env.ts";
import { t } from "../src/i18n/i18n.ts";
import { keccak256, stringToHex, toHex, concatHex, encodeFunctionData, type Address, type Hex } from "viem";
import { IssuanceManagerAbi, RetirementRegistryAbi } from "../../abi/index.ts";

const report = document.querySelector("#result")!;
const mount = document.querySelector("main")!;
const rows: object[] = [];
const clock = Date.now.bind(Date);
let offset = 0;
Date.now = () => clock() + offset;

function check(ok: unknown, detail: string) {
  if (!ok) throw new Error(detail);
}

async function run() {
  for (const locale of ["en", "fr"]) {
    initState(locale);
    setState({ activeProfile: 1n, chainId: 31337 });
    for (const payer of ["user", "sponsored", "change", "reverse"]) {
      const cases = payer === "change" || payer === "reverse" ? ["cancel", "accept"] :
        ["ok", "503", "timeout", ...(payer === "sponsored" ? ["lost", "legacy", "stale", "wrong-chain"] : [])];
      for (const mode of cases) {
        const address = ("0x" + (rows.length + 1).toString(16).padStart(40, "0")) as Address;
        const hash = "0x" + "ab".repeat(32);
        const prompts: string[] = [];
        const sent: string[] = [];
        let checks = 0;
        const scenario = {
          address, hash, mode, receipts: 0, canRead: false, lost: mode === "lost",
          grant: () => payer === "change" ? ++checks === 1 : payer === "reverse" ? ++checks > 1 : payer === "sponsored",
          send: (who: string) => { sent.push(who); return hash; },
        };
        Object.assign(window, { scenario });
        window.confirm = (question) => { prompts.push(String(question)); return mode !== "cancel"; };
        window.fetch = async () => {
          if (!scenario.canRead && mode === "503") return new Response("unavailable", { status: 503 });
          const timeout = !scenario.canRead && mode === "timeout";
          if (timeout) offset += (config.frontend.indexerWaitSeconds + 1) * 1000;
          return Response.json({ registry: { id: 31337, block: { number: timeout ? 99 : 100 } } });
        };
        const form = renderAction({
          label: "nav.profile", address: () => address, fn: "localReady",
          abi: [{ type: "function", name: "localReady", stateMutability: "nonpayable", inputs: [], outputs: [] }],
        });
        mount.replaceChildren(form);
        const submit = form.querySelector("button")!;
        const status = form.querySelector(".tx-status")!;
        async function send() {
          form.requestSubmit();
          for (let i = 0; i < 500 && submit.disabled; i++) await new Promise((resolve) => setTimeout(resolve, 10));
          check(!submit.disabled, "form did not settle");
        }
        await send();
        if (["legacy", "stale", "wrong-chain"].includes(mode)) {
          check(sent.length === 0 && prompts.length === 0, "wallet touched on an incompatible deployment");
          check(status.textContent === t(mode === "legacy" ? "read.incompatible" : "read.chainMismatch"), "release status");
          rows.push({ locale, payer, mode, prompts: 0, sends: 0 });
          continue;
        }
        const paid = payer === "user" || payer === "change";
        check(prompts.length === (paid || payer === "reverse" ? 1 : 0), "consent count");
        if (paid) check(prompts[0].includes("0.000021 ETH") && prompts[0].includes("31337"), "fee or network missing");
        if (payer === "change" || payer === "reverse") check(prompts[0].includes(t("tx.payerChanged")), "missing change");
        const cancelled = mode === "cancel";
        check(sent.length === (cancelled ? 0 : 1), "unexpected number of sends");
        if (!cancelled) check(sent[0] === (paid ? "user" : "sponsored"), "unexpected payer");
        const initial = status.textContent;
        const pending = ["503", "timeout", "lost"].includes(mode);
        if (pending) {
          check(submit.textContent === t("tx.checkOnly"), "no read-only option");
          if (mode === "lost") check(form.querySelector("a[href^='#/result/']"), "missing request ID");
          else check(initial?.includes(hash) && initial.includes(t("tx.awaitIndex")), "hash or confirmation missing");
          scenario.canRead = true;
          await send();
          check(sent.length === 1, "read-only check reached wallet");
        }
        check(cancelled ? initial === t("tx.cancelled") : status.classList.contains("ok"), "wrong final status");
        rows.push({ locale, payer, mode, prompts: prompts.length, sends: sent.length, pending, initial });
      }
    }
    for (const mode of ["locked", "old-index", "no-grant", "already", "direct-grant", "relay-grant", "unrelated"]) {
      const address = ("0x" + "ab".repeat(20)) as Address;
      const target = ("0x" + "ef".repeat(20)) as Address;
      const key = ("0x" + "12".repeat(32)) as Hex;
      const base = [{ type: "function", name: "localReady", stateMutability: "nonpayable", inputs: [], outputs: [] }] as const;
      const raw = encodeFunctionData({ abi: base, functionName: "localReady" });
      let preparations = 0;
      const sent: Hex[] = [];
      const scenario = {
        strict: true, mode, address, digest: keccak256(raw), hash: "0x" + "ab".repeat(32), receipts: 0,
        grant: () => mode === "relay-grant", suffix: "",
        send: (_payer: string, tx: { data: Hex }) => { sent.push(tx.data); return "0x" + "ab".repeat(32); },
      };
      Object.assign(window, { scenario });
      window.confirm = () => true;
      window.prompt = () => key;
      const blockHash = "0x" + "91".repeat(32);
      window.fetch = async (_, init) => init?.method === "POST" ? Response.json({ data: {
        writeGate: { id: "0x" + "12".repeat(20), epoch: mode === "old-index" ? "6" : "7", open: true,
          evidence: "0x" + "fe".repeat(32), height: "99", blockHash },
        moduleSlots: { items: [{ id: keccak256(stringToHex(config.moduleKeys.sponsorshipPolicy)), current: target,
          fromBlock: "1", blockHash }] },
      } }) : Response.json({ registry: { id: 31337, block: { number: 100 } } });
      const form = renderAction({ label: "nav.profile", address: () => target, fn: "localReady", abi: base,
        prepare: async () => { preparations++; return []; } });
      mount.replaceChildren(form);
      const submit = form.querySelector("button")!;
      const submitOnce = async () => {
        form.requestSubmit();
        for (let i = 0; i < 500 && submit.disabled; i++) await new Promise(resolve => setTimeout(resolve, 10));
        check(!submit.disabled, "form stuck");
      };
      await submitOnce();
      if (["locked", "old-index", "no-grant"].includes(mode)) {
        const message = mode === "locked" ? "tx.locked" : mode === "old-index" ? "tx.unsynced" : "tx.invalidGrant";
        check(form.querySelector(".tx-status")?.textContent === t(message), "wrong reason " + mode);
        check(!preparations && !sent.length, "approval before verified grant");
      } else {
        check(form.querySelector("a[href^='#/operation/']"), "missing operation link");
        if (mode === "already") {
          check(!preparations && !sent.length, "already completed reached approval");
          await submitOnce();
          check(!sent.length && scenario.receipts === 1, "read-only recovery");
        } else {
          check(sent.length === 1 && sent[0] === concatHex([raw, key, toHex(2, { size: 32 })]), "wrong grant payload");
          check(scenario.suffix === concatHex([key, toHex(2, { size: 32 })]), "simulation differed from send");
        }
        check(!!form.querySelector(".tx-status.ok") === (mode !== "unrelated"), "event mismatch " + mode);
      }
      rows.push({ locale, mode, sends: sent.length, preparations });
    }

    // Render the actual ABI-backed VVB forms. A wallet fixture checks the encoded call.
    const source = ("0x" + "e1".repeat(32)) as Hex;
    const cases = [
      { fn: "setTerritoryName", abi: IssuanceManagerAbi, inputs: ["2", "Río Redondo"], args: [2n, "Río Redondo"] },
      { fn: "reviewBeneficiary", abi: RetirementRegistryAbi, inputs: ["1", "0", "Example Org", source], args: [1n, 0n, "Example Org", source] },
      { fn: "disputeBeneficiary", abi: RetirementRegistryAbi, inputs: ["1", "1", source], args: [1n, 1n, source] },
    ] as const;
    for (const c of cases) {
      const address = ("0x" + "45".repeat(20)) as Address;
      let sent = 0;
      const scenario = {
        address, receipts: 0, grant: () => false,
        send: (payer: string, tx: { data: Hex; to: Address }) => {
          check(payer === "user" && tx.to === address, "unexpected recipient");
          check(tx.data === encodeFunctionData({ abi: c.abi, functionName: c.fn, args: c.args } as never), "unexpected ABI");
          sent++;
          return "0x" + "a1".repeat(32);
        },
      };
      Object.assign(window, { scenario });
      window.confirm = () => true;
      window.fetch = async () => Response.json({ registry: { id: 31337, block: { number: 100 } } });
      const form = renderAction({ label: "action." + c.fn, address: () => address, fn: c.fn, abi: c.abi });
      mount.replaceChildren(form);
      const fields = form.querySelectorAll("input");
      check(fields.length === c.inputs.length, "field count " + c.fn);
      fields.forEach((field, i) => { field.value = c.inputs[i]!; });
      const submit = form.querySelector("button")!;
      check(submit.textContent === t("action." + c.fn), "button language " + c.fn);
      form.requestSubmit();
      for (let i = 0; i < 500 && submit.disabled; i++) await new Promise((resolve) => setTimeout(resolve, 10));
      check(sent === 1 && scenario.receipts === 1 && !!form.querySelector(".tx-status.ok"), "submission " + c.fn);
      rows.push({ locale, mode: c.fn, sends: sent });
    }
    window.fetch = async () => new Response("missing", { status: 404 });
    let outcome = "";
    try { await verifyDocument("local", "0x"); } catch (e) { outcome = (e as Error).message; }
    check(outcome === t("error.missing"), "incorrect document error language");
    rows.push({ locale, mode: "document 404", outcome });
  }
  mount.textContent = "PASS " + rows.length;
  report.textContent = JSON.stringify(rows);
}
run().catch((error) => { mount.textContent = "FAIL " + rows.length; report.textContent = String(error.stack); });

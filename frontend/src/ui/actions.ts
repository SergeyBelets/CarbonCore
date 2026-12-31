// Contract actions rendered as forms from the ABI. Each page declares which functions a role may call
// and how the inputs are entered (field hints); the pipeline then simulates, signs and waits.

import type { Abi, AbiFunction, AbiParameter, Address } from "viem";
import { erc20Abi, getAbiItem, parseUnits, keccak256, stringToHex, isAddress } from "viem";
import { publicClient } from "../contracts/contracts.ts";
import { describeError } from "../contracts/errors.ts";
import { authorize, execute, Pending, resume, type Progress, type Trace, type Call, type Stage } from "../contracts/pipeline.ts";
import { uploadDocument } from "../documents/documents.ts";
import { gql, type Page } from "../data/indexer.ts";
import { t } from "../i18n/i18n.ts";
import { config } from "../env.ts";
import { getState } from "../state/store.ts";
import { isRightChain } from "../wallet/wallet.ts";
import { h, shortHex } from "./dom.ts";
import { notify } from "./toast.ts";

export type FieldHint =
  | { kind: "profile" }
  | { kind: "fixed"; value: () => unknown }
  | { kind: "tokens" }
  | { kind: "stable"; stablecoinField: string }
  | { kind: "document"; uriField?: string; documentKind?: "public" | "kyc" }
  | { kind: "date" }
  | { kind: "days" }
  | { kind: "percentBps" }
  | { kind: "enum"; options: [number, string][] }
  | { kind: "stablecoin" }
  | { kind: "stablecoinOrNone" }
  | { kind: "vintageToken" }
  | { kind: "role"; allowAny?: boolean }
  | { kind: "text" };

export interface Action {
  /// i18n key of the button / title.
  label: string;
  address: () => Address;
  abi: Abi;
  fn: string;
  fields?: Record<string, FieldHint>;
  /// Calls that must succeed first (e.g. ERC-20 approve), computed from the final arguments.
  prepare?: (args: unknown[]) => Promise<Call[]>;
  onDone?: () => void;
}

interface FieldState {
  path: string;
  param: AbiParameter;
  hint: FieldHint | undefined;
  read: () => Promise<unknown>;
  element: HTMLElement | null;
}

const ROLE_OPTIONS = () => [
  [keccak256(stringToHex(config.roles.proponent)), t("role.proponent")],
  [keccak256(stringToHex(config.roles.expert)), t("role.expert")],
  [keccak256(stringToHex(config.roles.buyer)), t("role.buyer")],
] as const;

const ZERO32 = `0x${"0".repeat(64)}`;
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000";

interface StablecoinRow { id: Address; symbol: string; decimals: number; accepted: boolean }
interface TokenRow { id: Address; vintageId: string; territoryId: string }

async function stablecoins(): Promise<StablecoinRow[]> {
  return (await gql<{ stablecoins: Page<StablecoinRow> }>("{ stablecoins(where:{accepted:true}) { items { id symbol decimals accepted } } }")).stablecoins.items;
}

async function vintageTokens(): Promise<TokenRow[]> {
  return (await gql<{ vintageTokens: Page<TokenRow> }>('{ vintageTokens(orderBy:"vintageId", orderDirection:"desc") { items { id vintageId territoryId } } }')).vintageTokens.items;
}

function fieldLabel(path: string): string {
  return t(`field.${path.split(".").pop()!.replace(/_$/, "")}`);
}

function requireValue(path: string, value: string): string {
  if (value.trim() === "") throw new Error(t("error.fieldRequired", { field: fieldLabel(path) }));
  return value.trim();
}

/// Decimals of the stablecoin chosen in another field of the same form.
async function decimalsOf(token: unknown): Promise<number> {
  if (typeof token !== "string" || !isAddress(token)) throw new Error(t("error.chooseStablecoin"));
  return publicClient.readContract({ address: token, abi: erc20Abi, functionName: "decimals" });
}

function select(options: readonly (readonly [string | number, string])[]): HTMLSelectElement {
  return h("select", {}, ...options.map(([value, label]) => h("option", { value: String(value) }, label)));
}

function buildField(path: string, param: AbiParameter, hint: FieldHint | undefined, fields: Map<string, FieldState>): FieldState {
  const label = fieldLabel(path);
  const wrap = (input: HTMLElement) => h("label", { class: "field" }, h("span", {}, label), input);

  if (hint?.kind === "profile") {
    return {
      path, param, hint, element: null,
      read: async () => {
        const profile = getState().activeProfile;
        if (profile === null) throw new Error(t("error.noProfile"));
        return profile;
      },
    };
  }
  if (hint?.kind === "fixed") return { path, param, hint, element: null, read: async () => hint.value() };

  if (hint?.kind === "document") {
    const file = h("input", { type: "file" }) as HTMLInputElement;
    const manual = h("input", { type: "text", placeholder: t("form.orHash") }) as HTMLInputElement;
    const state: FieldState = {
      path, param, hint,
      element: h("label", { class: "field" }, h("span", {}, label), file, manual),
      read: async () => {
        const chosen = file.files?.[0];
        if (chosen) {
          const uploaded = await uploadDocument(chosen, hint.documentKind ?? "public");
          if (hint.uriField) uploadedUris.set(hint.uriField, uploaded.uri);
          return uploaded.sha256;
        }
        const value = requireValue(path, manual.value);
        if (!/^0x[0-9a-fA-F]{64}$/.test(value)) throw new Error(t("error.invalidHash", { field: label }));
        return value;
      },
    };
    return state;
  }

  if (hint?.kind === "enum") {
    const s = select(hint.options.map(([v, key]) => [v, t(key)] as const));
    return { path, param, hint, element: wrap(s), read: async () => Number(s.value) };
  }
  if (hint?.kind === "role") {
    const options: [string, string][] = ROLE_OPTIONS().map(([v, l]) => [v, l]);
    if (hint.allowAny) options.unshift([ZERO32, t("role.any")]);
    const s = select(options);
    return { path, param, hint, element: wrap(s), read: async () => s.value };
  }
  if (hint?.kind === "stablecoin" || hint?.kind === "stablecoinOrNone") {
    const s = select([]);
    if (hint.kind === "stablecoinOrNone") s.append(h("option", { value: ZERO_ADDRESS }, t("form.none")));
    void stablecoins().then((rows) => rows.forEach((r) => s.append(h("option", { value: r.id }, `${r.symbol} ${shortHex(r.id)}`))));
    return { path, param, hint, element: wrap(s), read: async () => requireValue(path, s.value) };
  }
  if (hint?.kind === "vintageToken") {
    const s = select([]);
    void vintageTokens().then((rows) => rows.forEach((r) => s.append(h("option", { value: r.id }, t("form.vintageOption", { vintage: r.vintageId, territory: r.territoryId })))));
    return { path, param, hint, element: wrap(s), read: async () => requireValue(path, s.value) };
  }

  if (param.type === "bool") {
    const box = h("input", { type: "checkbox" }) as HTMLInputElement;
    return { path, param, hint, element: h("label", { class: "field checkbox" }, box, h("span", {}, label)), read: async () => box.checked };
  }

  const input = h("input", { type: hint?.kind === "date" ? "date" : "text" }) as HTMLInputElement;
  const element = wrap(input);
  const read = async (): Promise<unknown> => {
    // A uri filled by a document upload in the same form.
    if (uploadedUris.has(path.split(".").pop()!) && input.value.trim() === "") return uploadedUris.get(path.split(".").pop()!);
    const raw = param.type === "string" ? input.value : requireValue(path, input.value);
    switch (hint?.kind) {
      case "tokens":
        return parseUnits(raw, 18);
      case "stable":
        return parseUnits(raw, await decimalsOf(await fields.get(hint.stablecoinField)!.read()));
      case "date": {
        const ms = Date.parse(`${raw}T00:00:00Z`);
        if (Number.isNaN(ms)) throw new Error(t("error.invalidDate"));
        return BigInt(ms / 1000);
      }
      case "days":
        return BigInt(raw) * 86400n;
      case "percentBps": {
        const bps = Math.round(Number(raw) * 100);
        if (!Number.isFinite(bps)) throw new Error(t("error.invalidNumber", { field: label }));
        return bps;
      }
    }
    if (param.type.endsWith("[]")) return raw === "" ? [] : raw.split(",").map((x) => BigInt(x.trim()));
    if (param.type.startsWith("uint") || param.type.startsWith("int")) {
      if (!/^-?\d+$/.test(raw)) throw new Error(t("error.invalidNumber", { field: label }));
      return BigInt(raw);
    }
    if (param.type === "address" && !isAddress(raw)) throw new Error(t("error.invalidAddress", { field: label }));
    if (param.type === "string") {
      if (raw.trim() === "") throw new Error(t("error.fieldRequired", { field: label }));
      return raw.trim();
    }
    return raw;
  };
  return { path, param, hint, element, read };
}

// URIs produced by document uploads during the current submission, keyed by field name.
const uploadedUris = new Map<string, string>();

function collect(params: readonly AbiParameter[], prefix: string, hints: Record<string, FieldHint>, out: Map<string, FieldState>): void {
  for (const p of params) {
    const name = p.name!;
    const path = prefix ? `${prefix}.${name}` : name;
    if (p.type === "tuple" && "components" in p) collect(p.components, path, hints, out);
    else out.set(name, buildField(path, p, hints[name], out));
  }
}

async function readArgs(params: readonly AbiParameter[], fields: Map<string, FieldState>): Promise<unknown[]> {
  const args: unknown[] = [];
  for (const p of params) {
    if (p.type === "tuple" && "components" in p) {
      const obj: Record<string, unknown> = {};
      for (const c of p.components) obj[c.name!] = await fields.get(c.name!)!.read();
      args.push(obj);
    } else {
      args.push(await fields.get(p.name!)!.read());
    }
  }
  return args;
}

const stageKey: Record<Stage, string> = {
  simulating: "tx.simulating",
  signing: "tx.signing",
  pending: "tx.pending",
  indexing: "tx.indexing",
  confirmed: "tx.confirmed",
};

export function renderAction(action: Action): HTMLFormElement {
  const item = getAbiItem({ abi: action.abi, name: action.fn }) as AbiFunction | undefined;
  if (!item || item.type !== "function") throw new Error(`ABI has no function ${action.fn}`);
  const fields = new Map<string, FieldState>();
  collect(item.inputs, "", action.fields ?? {}, fields);

  const status = h("div", { class: "tx-status" });
  const records = h("div", { class: "tx-records" });
  const payer = h("div", { class: "gas-payer" });
  const button = h("button", { type: "submit" }, t(action.label)) as HTMLButtonElement;
  const form = h("form", { class: "action" }, h("h4", {}, t(action.label)), ...[...fields.values()].map((f) => f.element).filter((e): e is HTMLElement => e !== null), payer, button, status, records);

  const call = (args: unknown[]): Call => ({ address: action.address(), abi: action.abi, functionName: action.fn, args });

  let recovery: { trace: Trace; preparation: boolean } | null = null;
  let preparation = false;
  const rows = new Map<string, HTMLElement>();
  const progress: Progress = {
    stage: (stage) => { status.textContent = t(stageKey[stage]); },
    payer: (text) => { payer.textContent = text; },
    trace: (trace) => {
      const row = rows.get(trace.key) ?? h("div", {});
      if (!rows.has(trace.key)) {
        rows.set(trace.key, row);
        records.append(row);
      }
      row.replaceChildren();
      if (trace.operation) {
        row.append(h("a", { href: "#/operation/" + trace.operation, title: trace.operation },
          t("tx.operation") + " " + shortHex(trace.operation)), " ");
      }
      if (trace.requestId) {
        row.append(h("a", { href: "#/result/" + trace.requestId, title: trace.requestId },
          t("tx.track") + " " + shortHex(trace.requestId)), " ");
      }
      if (trace.hash) row.append(h("code", { title: trace.hash }, trace.hash));
    },
  };
  form.addEventListener("submit", (event) => {
    event.preventDefault();
    if (button.disabled) return;
    void (async () => {
      button.disabled = true;
      status.className = "tx-status";
      try {
        let result;
        if (recovery) {
          preparation = recovery.preparation;
          result = await resume(recovery.trace, progress);
          recovery = null;
        } else {
          preparation = false;
          if (!isRightChain()) throw new Error(t("error.wrongNetwork"));
          uploadedUris.clear();
          const args = await readArgs(item.inputs, fields);
          const main = action.prepare ? await authorize(call(args), progress) : call(args);
          for (const pre of (await action.prepare?.(args)) ?? []) {
            preparation = true;
            status.textContent = t("tx.preparing", { fn: pre.functionName });
            await execute(pre, progress, main);
          }
          preparation = false;
          result = await execute(main, progress);
        }
        status.className = "tx-status ok";
        status.replaceChildren(t("tx.done"), " ", h("code", { title: result.hash }, shortHex(result.hash)));
        // A recovered approval must never submit the main action automatically.
        if (!preparation) {
          notify(h("span", {}, h("strong", {}, t(action.label)), " · ", t("tx.done"), " ",
            h("code", { title: result.hash }, result.hash)), "ok");
          action.onDone?.();
        }
      } catch (error) {
        recovery = error instanceof Pending ? { trace: error.trace, preparation } : null;
        status.className = recovery ? "tx-status notice" : "tx-status error";
        status.textContent = describeError(error);
        const trace = recovery?.trace;
        if (trace?.hash) status.append(" ", h("code", { title: trace.hash }, trace.hash));
      } finally {
        button.textContent = t(recovery ? "tx.checkOnly" : action.label);
        button.disabled = false;
      }
    })();
  });
  return form;
}

/// ERC-20 approve of `amount` to `spender` when the current allowance is lower.
export async function approveIfNeeded(token: Address, spender: Address, amount: bigint): Promise<Call[]> {
  const owner = getState().account;
  if (!owner) throw new Error(t("error.notConnected"));
  const allowance = await publicClient.readContract({ address: token, abi: erc20Abi, functionName: "allowance", args: [owner, spender] });
  return allowance >= amount ? [] : [{ address: token, abi: erc20Abi, functionName: "approve", args: [spender, amount] }];
}

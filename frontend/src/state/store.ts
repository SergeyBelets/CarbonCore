// In-memory application state. Nothing is persisted: account change, chain change or disconnect
// resets everything (see wallet/wallet.ts).

import type { Address } from "viem";

export interface Profile {
  tokenId: bigint;
  profileUri: string;
}

export interface AppState {
  account: Address | null;
  chainId: number | null;
  profiles: Profile[] | null;
  activeProfile: bigint | null;
  locale: string;
}

type Listener = (state: AppState) => void;

const listeners = new Set<Listener>();
let state: AppState;

export function initState(locale: string): void {
  state = { account: null, chainId: null, profiles: null, activeProfile: null, locale };
}

export function getState(): AppState {
  return state;
}

export function setState(patch: Partial<AppState>): void {
  state = { ...state, ...patch };
  for (const l of listeners) l(state);
}

/// Clears everything tied to the wallet session (keeps only the UI language).
export function resetSession(account: Address | null, chainId: number | null): void {
  setState({ account, chainId, profiles: null, activeProfile: null });
}

export function subscribe(listener: Listener): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

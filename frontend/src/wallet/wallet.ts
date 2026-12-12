// Wallet connection: Reown AppKit on wagmi/viem. EIP-6963 discovery covers MetaMask, Rabby,
// Coinbase Wallet, Trust, OKX, Brave; WalletConnect v2 covers mobile wallets, Ledger Live and Safe.

import { createAppKit } from "@reown/appkit";
import { defineChain } from "@reown/appkit/networks";
import { WagmiAdapter } from "@reown/appkit-adapter-wagmi";
import { getAccount, switchChain, watchAccount, type Config } from "@wagmi/core";
import { http } from "viem";
import { config, network, rpcUrl, walletConnectProjectId } from "../env.ts";
import { getState, resetSession } from "../state/store.ts";

export const chain = defineChain({
  id: network.chainId,
  caipNetworkId: `eip155:${network.chainId}`,
  chainNamespace: "eip155",
  name: network.name,
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [rpcUrl] } },
  ...(network.explorerUrl ? { blockExplorers: { default: { name: "Explorer", url: network.explorerUrl } } } : {}),
});

const adapter = new WagmiAdapter({
  networks: [chain],
  projectId: walletConnectProjectId,
  transports: { [chain.id]: http(rpcUrl) },
});

export const wagmiConfig: Config = adapter.wagmiConfig;

export const appKit = createAppKit({
  adapters: [adapter],
  networks: [chain],
  defaultNetwork: chain,
  projectId: walletConnectProjectId,
  allowUnsupportedChain: true, // our own guard blocks every action on a wrong chain and offers the switch
  metadata: {
    name: config.project.name,
    description: config.project.name,
    url: window.location.origin,
    icons: [`${window.location.origin}/img/logo.png`],
  },
  features: { analytics: false, email: false, socials: false, swaps: false, onramp: false, history: false, send: false },
});

export function openConnect(): void {
  void appKit.open();
}

export function disconnect(): void {
  void appKit.disconnect();
}

export function isRightChain(): boolean {
  return getState().chainId === network.chainId;
}

export async function switchToConfiguredChain(): Promise<void> {
  await switchChain(wagmiConfig, { chainId: network.chainId });
}

/// Any change of account or chain (including disconnect) resets the whole session state.
export function watchWallet(): void {
  const current = getAccount(wagmiConfig);
  resetSession(current.address ?? null, current.chainId ?? null);
  watchAccount(wagmiConfig, {
    onChange(next, prev) {
      if (next.address !== prev.address || next.chainId !== prev.chainId || next.status !== prev.status) {
        resetSession(next.status === "connected" ? (next.address ?? null) : null, next.status === "connected" ? (next.chainId ?? null) : null);
      }
    },
  });
}

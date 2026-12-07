import type { Abi } from "viem";
import abiJson from "./abi.json";

/** Pyth FX.Index.USD/BRL (24/7 index, BRL per USD). */
export const USDBRL_FEED_ID =
  "0x0fcfcd5f0639484be5779af095c4eb311a89e6bff7941b11aa62ed718d52d4ff" as const;

/** Pyth Core contract per chain (same ABI as IPythMinimal). */
export const PYTH_ADDRESS = {
  arbitrumSepolia: "0x4374e5a8b9C22271E9EB878A2AA31DE97DF15DAF",
  robinhoodTestnet: "0x8250f4aF4B972684F7b336503E2D6dFeDeB1487a",
} as const;

/** Paxos test USDG per chain (6 decimals). Faucet: https://faucet.paxos.com */
export const USDG_ADDRESS = {
  arbitrumSepolia: "0xFFC95faa3d63Cde504a05B567C600B78C0b41892",
  robinhoodTestnet: "0x7E955252E15c84f5768B83c41a71F9eba181802F",
} as const;

/** RealRail deployment address per chain — set after deploy. */
export const REALRAIL_ADDRESS = {
  arbitrumSepolia: "0x10F56A2556a5663070AC752Fae28B1BDB97fc074", // deployed 7 Des 2026, tx 0x8dd013da6c32fb3d564ef743b6a8694b9f51a511fbeb8b725b62bea64df1a4d0
  robinhoodTestnet: "0x0000000000000000000000000000000000000000", // TODO: deploy (chain not funded yet)
} as const;

export const REALRAIL_ABI = abiJson as unknown as Abi;

/** Hermes price service (public). Note: from some networks the price endpoints
 *  return 401; the pay flow then falls back to the stored on-chain price. */
export const HERMES_URL = "https://hermes.pyth.network";

export const STATUS_LABEL = ["OPEN", "PAID_ESCROW", "RELEASED", "REFUNDED", "DISPUTED"] as const;

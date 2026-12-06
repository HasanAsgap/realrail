"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import {
  createPublicClient,
  createWalletClient,
  custom,
  formatUnits,
  http,
  parseUnits,
} from "viem";
import type { Chain, EIP1193Provider } from "viem";
import { arbitrumSepolia } from "viem/chains";
import {
  HERMES_URL,
  PYTH_ADDRESS,
  REALRAIL_ABI,
  REALRAIL_ADDRESS,
  STATUS_LABEL,
  USDBRL_FEED_ID,
  USDG_ADDRESS,
} from "../lib/contract";

/** Robinhood Chain Testnet (Orbit chain). RPC URL is the public one listed in
 *  HackQuest resources; re-verify before relying on it in production. */
const robinhoodTestnet: Chain = {
  id: 46630,
  name: "Robinhood Chain Testnet",
  nativeCurrency: { name: "ETH", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: ["https://testnet.chain.robinhood.com"] } },
  blockExplorers: {
    default: { name: "Explorer", url: "https://explorer.testnet.chain.robinhood.com" },
  },
};

type ChainKey = "arbitrumSepolia" | "robinhoodTestnet";
const CHAINS: Record<ChainKey, Chain> = { arbitrumSepolia, robinhoodTestnet };

const PYTH_MIN_ABI = [
  {
    inputs: [{ name: "updateData", type: "bytes[]" }],
    name: "getUpdateFee",
    outputs: [{ name: "fee", type: "uint256" }],
    stateMutability: "view",
    type: "function",
  },
] as const;

const ERC20_MIN_ABI = [
  {
    inputs: [
      { name: "spender", type: "address" },
      { name: "amount", type: "uint256" },
    ],
    name: "approve",
    outputs: [{ name: "", type: "bool" }],
    stateMutability: "nonpayable",
    type: "function",
  },
  {
    inputs: [
      { name: "owner", type: "address" },
      { name: "spender", type: "address" },
    ],
    name: "allowance",
    outputs: [{ name: "", type: "uint256" }],
    stateMutability: "view",
    type: "function",
  },
] as const;

interface InvoiceView {
  id: number;
  merchant: string;
  payer: string;
  amountBRL: bigint;
  usdgDue: bigint;
  status: number;
  createdAt: bigint;
  paidAt: bigint;
  memo: string;
}

const ZERO = "0x0000000000000000000000000000000000000000";

export default function Home() {
  const [chainKey, setChainKey] = useState<ChainKey>("arbitrumSepolia");
  const [account, setAccount] = useState<string | null>(null);
  const [invoices, setInvoices] = useState<InvoiceView[]>([]);
  const [amountBRL, setAmountBRL] = useState("100");
  const [memo, setMemo] = useState("Website build - 50% upfront");
  const [quote, setQuote] = useState<string>("");
  const [status, setStatus] = useState<string>("");
  const [busy, setBusy] = useState(false);

  const chain = CHAINS[chainKey];
  const railAddress = REALRAIL_ADDRESS[chainKey] as `0x${string}`;
  const deployed = railAddress !== ZERO;

  const publicClient = useMemo(
    () =>
      createPublicClient({
        chain,
        transport: http(),
      }),
    [chain],
  );

  const walletClient = useCallback(() => {
    const eth = (window as unknown as { ethereum?: EIP1193Provider }).ethereum;
    if (!eth) throw new Error("No injected wallet found. Install MetaMask.");
    return createWalletClient({ chain, transport: custom(eth) });
  }, [chain]);

  const refreshInvoices = useCallback(async () => {
    if (!deployed) return;
    try {
      const next = (await publicClient.readContract({
        address: railAddress,
        abi: REALRAIL_ABI,
        functionName: "nextInvoiceId",
      })) as bigint;
      const rows: InvoiceView[] = [];
      for (let i = 0; i < Number(next); i++) {
        const inv = (await publicClient.readContract({
          address: railAddress,
          abi: REALRAIL_ABI,
          functionName: "invoices",
          args: [BigInt(i)],
        })) as [string, string, bigint, bigint, number, bigint, bigint, string];
        rows.push({
          id: i,
          merchant: inv[0],
          payer: inv[1],
          amountBRL: inv[2],
          usdgDue: inv[3],
          status: inv[4],
          createdAt: inv[5],
          paidAt: inv[6],
          memo: inv[7],
        });
      }
      setInvoices(rows.reverse());
    } catch (e) {
      setStatus(`Could not read invoices: ${(e as Error).message}`);
    }
  }, [deployed, publicClient, railAddress]);

  useEffect(() => {
    refreshInvoices();
  }, [refreshInvoices]);

  const connect = async () => {
    try {
      const wc = walletClient();
      const [addr] = await wc.requestAddresses();
      setAccount(addr);
      setStatus(`Connected: ${addr}`);
    } catch (e) {
      setStatus(`Connect failed: ${(e as Error).message}`);
    }
  };

  const doQuote = async () => {
    if (!deployed) return setStatus("Contract not deployed on this chain yet.");
    try {
      const centavos = BigInt(Math.round(parseFloat(amountBRL) * 100));
      const res = (await publicClient.readContract({
        address: railAddress,
        abi: REALRAIL_ABI,
        functionName: "quoteUsdg",
        args: [centavos],
      })) as [bigint, bigint, bigint, number];
      setQuote(
        `R$${amountBRL} = ${formatUnits(res[0], 6)} USDG (fee ${formatUnits(res[1], 6)} USDG) @ ${formatUnits(res[2], 8)} BRL/USD`,
      );
    } catch (e) {
      setStatus(`Quote failed (price may be stale): ${(e as Error).message}`);
    }
  };

  const createInvoice = async () => {
    if (!account) return setStatus("Connect a wallet first.");
    setBusy(true);
    try {
      const wc = walletClient();
      const centavos = BigInt(Math.round(parseFloat(amountBRL) * 100));
      const hash = await wc.writeContract({
        account: account as `0x${string}`,
        address: railAddress,
        abi: REALRAIL_ABI,
        functionName: "createInvoice",
        args: [centavos, memo],
      });
      setStatus(`Invoice created: ${hash}`);
      await refreshInvoices();
    } catch (e) {
      setStatus(`Create failed: ${(e as Error).message}`);
    } finally {
      setBusy(false);
    }
  };

  /** Fetch a fresh signed Pyth price update (VAA) from Hermes. Returns [] when
   *  Hermes is unreachable — the contract then uses the stored on-chain price. */
  const fetchPriceUpdate = async (): Promise<`0x${string}`[]> => {
    try {
      const res = await fetch(
        `${HERMES_URL}/v2/updates/price/latest?ids[]=${USDBRL_FEED_ID}`,
      );
      if (!res.ok) return [];
      const data = await res.json();
      const vaa = data?.parsed?.[0]?.vaa as string | undefined;
      if (!vaa) return [];
      const bin = Uint8Array.from(atob(vaa), (c) => c.charCodeAt(0));
      return [
        ("0x" +
          Array.from(bin)
            .map((b) => b.toString(16).padStart(2, "0"))
            .join("")) as `0x${string}`,
      ];
    } catch {
      return [];
    }
  };

  const payInvoice = async (inv: InvoiceView) => {
    if (!account) return setStatus("Connect a wallet first.");
    setBusy(true);
    try {
      const wc = walletClient();
      const updateData = await fetchPriceUpdate();
      let fee = 0n;
      if (updateData.length > 0) {
        fee = (await publicClient.readContract({
          address: PYTH_ADDRESS[chainKey] as `0x${string}`,
          abi: PYTH_MIN_ABI,
          functionName: "getUpdateFee",
          args: [updateData],
        })) as bigint;
      }
      // Approve first (idempotent if allowance already covers it).
      const allowance = (await publicClient.readContract({
        address: USDG_ADDRESS[chainKey] as `0x${string}`,
        abi: ERC20_MIN_ABI,
        functionName: "allowance",
        args: [account as `0x${string}`, railAddress],
      })) as bigint;
      if (allowance < inv.usdgDue) {
        const approveHash = await wc.writeContract({
          account: account as `0x${string}`,
          address: USDG_ADDRESS[chainKey] as `0x${string}`,
          abi: ERC20_MIN_ABI,
          functionName: "approve",
          args: [railAddress, inv.usdgDue],
        });
        setStatus(`USDG approved: ${approveHash}`);
      }
      const hash = await wc.writeContract({
        account: account as `0x${string}`,
        address: railAddress,
        abi: REALRAIL_ABI,
        functionName: "payInvoice",
        args: [BigInt(inv.id), updateData],
        value: fee,
      });
      setStatus(`Paid invoice #${inv.id}: ${hash}`);
      await refreshInvoices();
    } catch (e) {
      setStatus(`Pay failed: ${(e as Error).message}`);
    } finally {
      setBusy(false);
    }
  };

  const callSimple = async (fn: "confirmDelivery" | "refundInvoice" | "releaseAfterWindow", id: number) => {
    if (!account) return setStatus("Connect a wallet first.");
    setBusy(true);
    try {
      const wc = walletClient();
      const hash = await wc.writeContract({
        account: account as `0x${string}`,
        address: railAddress,
        abi: REALRAIL_ABI,
        functionName: fn,
        args: [BigInt(id)],
      });
      setStatus(`${fn} #${id}: ${hash}`);
      await refreshInvoices();
    } catch (e) {
      setStatus(`${fn} failed: ${(e as Error).message}`);
    } finally {
      setBusy(false);
    }
  };

  const fmtBRL = (centavos: bigint) => `R$${(Number(centavos) / 100).toFixed(2)}`;
  const short = (a: string) => `${a.slice(0, 6)}…${a.slice(-4)}`;

  return (
    <main style={{ maxWidth: 860, margin: "0 auto", padding: 24 }}>
      <h1 style={{ fontSize: 28, marginBottom: 4 }}>RealRail</h1>
      <p style={{ color: "#9fb2c3", marginTop: 0 }}>
        BRL invoices, settled in Paxos USDG on Arbitrum at the live Pyth USD/BRL rate.
        Testnet demo — no real money. Arbitrum Open House São Paulo 2027.
      </p>

      <div style={{ display: "flex", gap: 12, alignItems: "center", flexWrap: "wrap" }}>
        <select
          value={chainKey}
          onChange={(e) => setChainKey(e.target.value as ChainKey)}
          style={{ padding: 8, background: "#16202b", color: "#e8eef4", border: "1px solid #2a3a4a" }}
        >
          <option value="arbitrumSepolia">Arbitrum Sepolia (421614)</option>
          <option value="robinhoodTestnet">Robinhood Chain Testnet (46630)</option>
        </select>
        <button
          onClick={connect}
          style={{ padding: "8px 16px", background: "#1d9bf0", color: "#fff", border: 0, cursor: "pointer" }}
        >
          {account ? short(account) : "Connect wallet"}
        </button>
        <button
          onClick={refreshInvoices}
          style={{ padding: "8px 16px", background: "#16202b", color: "#e8eef4", border: "1px solid #2a3a4a", cursor: "pointer" }}
        >
          Refresh
        </button>
      </div>

      {!deployed && (
        <p style={{ background: "#3a2b00", padding: 12, borderRadius: 6 }}>
          Contract not deployed on this chain yet. Deployment address will be published here after the
          testnet deploy. Faucets: test USDG at faucet.paxos.com, test ETH at arbitrum.faucet.dev.
        </p>
      )}

      <section style={{ marginTop: 24, background: "#111a24", padding: 16, borderRadius: 8 }}>
        <h2 style={{ marginTop: 0 }}>Create invoice (merchant)</h2>
        <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
          <input
            value={amountBRL}
            onChange={(e) => setAmountBRL(e.target.value)}
            placeholder="Amount in BRL"
            style={{ padding: 8, width: 140, background: "#0b0f14", color: "#e8eef4", border: "1px solid #2a3a4a" }}
          />
          <input
            value={memo}
            onChange={(e) => setMemo(e.target.value)}
            placeholder="Memo"
            style={{ padding: 8, flex: 1, minWidth: 220, background: "#0b0f14", color: "#e8eef4", border: "1px solid #2a3a4a" }}
          />
          <button
            onClick={doQuote}
            disabled={!deployed}
            style={{ padding: "8px 16px", background: "#16202b", color: "#e8eef4", border: "1px solid #2a3a4a", cursor: "pointer" }}
          >
            Quote
          </button>
          <button
            onClick={createInvoice}
            disabled={busy || !deployed}
            style={{ padding: "8px 16px", background: "#1d9bf0", color: "#fff", border: 0, cursor: "pointer" }}
          >
            Create invoice
          </button>
        </div>
        {quote && <p style={{ color: "#7ee2a8" }}>{quote}</p>}
      </section>

      <section style={{ marginTop: 24 }}>
        <h2>Invoices</h2>
        {invoices.length === 0 && <p style={{ color: "#9fb2c3" }}>No invoices yet on this chain.</p>}
        {invoices.map((inv) => (
          <div key={inv.id} style={{ background: "#111a24", padding: 14, borderRadius: 8, marginBottom: 10 }}>
            <div style={{ display: "flex", justifyContent: "space-between", flexWrap: "wrap" }}>
              <strong>
                #{inv.id} — {fmtBRL(inv.amountBRL)}
                {inv.usdgDue > 0n && ` (${formatUnits(inv.usdgDue, 6)} USDG)`}
              </strong>
              <span>{STATUS_LABEL[inv.status]}</span>
            </div>
            <div style={{ color: "#9fb2c3", fontSize: 13, marginTop: 4 }}>
              {inv.memo} · merchant {short(inv.merchant)}
              {inv.payer !== ZERO && ` · payer ${short(inv.payer)}`}
            </div>
            <div style={{ display: "flex", gap: 8, marginTop: 10, flexWrap: "wrap" }}>
              {inv.status === 0 && (
                <button
                  onClick={() => payInvoice(inv)}
                  disabled={busy || !deployed}
                  style={{ padding: "6px 12px", background: "#1d9bf0", color: "#fff", border: 0, cursor: "pointer" }}
                >
                  Pay in USDG
                </button>
              )}
              {inv.status === 1 && account?.toLowerCase() === inv.payer.toLowerCase() && (
                <button
                  onClick={() => callSimple("confirmDelivery", inv.id)}
                  disabled={busy}
                  style={{ padding: "6px 12px", background: "#1d9bf0", color: "#fff", border: 0, cursor: "pointer" }}
                >
                  Confirm delivery
                </button>
              )}
              {inv.status === 1 && account?.toLowerCase() === inv.merchant.toLowerCase() && (
                <button
                  onClick={() => callSimple("refundInvoice", inv.id)}
                  disabled={busy}
                  style={{ padding: "6px 12px", background: "#16202b", color: "#e8eef4", border: "1px solid #2a3a4a", cursor: "pointer" }}
                >
                  Refund payer
                </button>
              )}
              {inv.status === 1 && (
                <button
                  onClick={() => callSimple("releaseAfterWindow", inv.id)}
                  disabled={busy}
                  style={{ padding: "6px 12px", background: "#16202b", color: "#e8eef4", border: "1px solid #2a3a4a", cursor: "pointer" }}
                >
                  Release after window
                </button>
              )}
            </div>
          </div>
        ))}
      </section>

      {status && (
        <p style={{ background: "#16202b", padding: 12, borderRadius: 6, wordBreak: "break-all" }}>{status}</p>
      )}

      <footer style={{ color: "#6b7f92", fontSize: 12, marginTop: 32 }}>
        RealRail v0.1 · Contract: {deployed ? railAddress : "not deployed yet"} · USDG:{" "}
        {USDG_ADDRESS[chainKey]} · Pyth FX.Index.USD/BRL · Fee 0.30% · Source:{" "}
        <a href="https://github.com/HasanAsgap/realrail" style={{ color: "#1d9bf0" }}>
          github.com/HasanAsgap/realrail
        </a>
      </footer>
    </main>
  );
}

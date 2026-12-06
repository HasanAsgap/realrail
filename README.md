# RealRail — BRL-denominated settlement on Arbitrum with USDG

**Arbitrum Open House São Paulo — Online Buildathon 2027** (Feb 8–28, 2027; submit by Mar 1, 2027 09:59 WIB).

A Brazilian merchant issues an invoice in **BRL** (centavos). A buyer pays in **Paxos USDG** on Arbitrum; the contract converts at the live **Pyth USD/BRL** rate, escrows the funds, and releases them on delivery confirmation — or automatically after the dispute window. One small protocol fee (0.30%).

## Why this wins

- **Real problem, regional fit**: Brazilian merchants and freelancers receiving international payments lose 3–7% to FX spreads and wire fees and wait 2–5 days. Pix is instant domestically but does not settle cross-border in stablecoins. RealRail is Pix-speed settlement for cross-border BRL invoices.
- **USDG-native**: settlement in Paxos USDG — extra consideration per the official judging criteria.
- **Real oracle, real guards**: Pyth `FX.Index.USD/BRL` 24/7 index feed (price = BRL per USD). Fresh-pull path (signed price update attached to the payment) plus stored-price fallback, both bounded by staleness, range ([1, 100] BRL/USD) and confidence (≤ 2.5%) checks.
- **Dual-chain**: deploys identically on **Arbitrum Sepolia** and **Robinhood Chain Testnet** (both have a reserved prize slot per the official terms).
- **Solo-buildable, $0**: Foundry, public RPCs, public faucets, Vercel free tier.

## Contracts

| Chain | Pyth Core | USDG (Paxos test) |
| --- | --- | --- |
| Arbitrum Sepolia (421614) | `0x4374e5a8b9C22271E9EB878A2AA31DE97DF15DAF` | `0xFFC95faa3d63Cde504a05B567C600B78C0b41892` |
| Robinhood Chain Testnet (46630) | `0x8250f4aF4B972684F7b336503E2D6dFeDeB1487a` | `0x7E955252E15c84f5768B83c41a71F9eba181802F` |

Pyth feed: `FX.Index.USD/BRL` (24/7) — `0x0fcfcd5f0639484be5779af095c4eb311a89e6bff7941b11aa62ed718d52d4ff`.

Test USDG: [Paxos faucet](https://faucet.paxos.com). Test ETH: [Arbitrum faucet](https://arbitrum.faucet.dev/) · [Robinhood faucet](https://faucet.testnet.chain.robinhood.com/).

## Development

```bash
forge build
forge test        # 22 tests
```

Deploy (needs `PYTH_ADDRESS`, `USDG_ADDRESS` env + a funded deployer key):

```bash
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --verify
```

## How it works

1. Merchant calls `createInvoice(amountBRLCentavos, memo)` — e.g. R$100.00 = `10000`.
2. Buyer calls `quoteUsdg(amountBRL)` (view) to see the USDG due at the current rate.
3. Buyer approves USDG, then calls `payInvoice(id, priceUpdateData)` — with a fresh signed Pyth update (recommended) or empty data (stored price, reverts if stale). Funds escrow in the contract.
4. Buyer confirms delivery via `confirmDelivery(id)` → merchant gets `usdgDue − fee`, fee recipient gets the fee. Or anyone triggers `releaseAfterWindow(id)` after the dispute window (default 1 day). Merchant may `refundInvoice(id)` any time while escrowed. Either side may `raiseDispute(id)`; the owner arbitrates via `resolveDispute(id, payMerchant)`.

## Status

- [x] Concept + rival dissection (see `../hidden_files/` in the goal workspace)
- [x] Contract + 22/22 tests
- [ ] Testnet deploy (needs faucet ETH + test USDG — pending)
- [x] Front-end (Next.js, `web/`) — production build VERIFIED 7 Des 2026 (exit 0, BUILD_ID kp4EwBk69w1GrT_zE-tC8, static export 2 pages)
- [ ] Demo video + HackQuest submission (window opens Feb 8, 2027)

## License

MIT

# SettleSafe — Escrowed Invoice Payments in tUSD8

**Aevum Builder Challenge #1 · Track: Invoice Payments**

SettleSafe lets a freelancer or small merchant invoice a client in **tUSD8** (QDay's test stablecoin) without either side having to trust the other:

- The **seller** creates an invoice on-chain: buyer, amount, a description of the work, a neutral **arbiter**, and three deadlines.
- The **buyer** funds the invoice by depositing the exact amount into the SettleSafe escrow contract — the money is locked by the contract, *not* sent to the seller.
- The **seller** marks the work delivered, which starts a review window.
- The **buyer** releases the payment — or, if the buyer simply goes silent, the seller can **claim automatically** once the review window expires (silence = acceptance, like real trade terms).
- If the seller never delivers, the buyer **reclaims the full deposit** after the delivery deadline.
- Either side can **raise a dispute** while money is locked; only the named arbiter can resolve it, and the arbiter can only choose "pay the seller" or "refund the buyer" — never redirect funds elsewhere.

Everything settles in tUSD8 on **QDay Aevum Testnet** (chain ID 44005).

---

## Why this exists

Stablecoin invoicing today forces a bad choice: deliver first and risk not getting paid, or demand prepayment and ask the client to trust you blind. Bank escrow solves this but is slow, expensive, and practically closed to cross-border micro-invoices. SettleSafe is that escrow, as one auditable smart contract: neutral custody, deadlines that unwind every state, and a dispute path with a human arbiter — the trust properties of trade escrow at stablecoin speed and cost.

## Architecture

```
┌────────────┐   createInvoice    ┌──────────────────────┐
│   Seller   │ ─────────────────▶ │                      │
└────────────┘                    │  SettleSafeEscrow    │      ┌────────────┐
┌────────────┐   approve + fund   │  (Aevum Testnet)     │ ───▶ │   tUSD8    │
│   Buyer    │ ─────────────────▶ │  holds deposits in   │      │  ERC-20    │
└────────────┘                    │  escrow until a      │      │ 0x4565…3483│
┌────────────┐   resolveDispute   │  terminal transition │      └────────────┘
│  Arbiter   │ ─────────────────▶ │                      │
└────────────┘                    └──────────────────────┘
        ▲                                   ▲
        └──── static web demo (app/) ───────┘
              ethers.js in the browser, no backend
```

- **`src/SettleSafeEscrow.sol`** — the whole product: one contract, no external dependencies (a hand-rolled minimal ERC-20 interface + reentrancy lock). State machine per invoice:
  `Created → Funded → Delivered → Released`, with `Refunded`, `Cancelled`, and `Disputed → Resolved` branches. Every transition checks the caller, the state, and the relevant deadline; payouts always move the full amount to exactly one of {seller, buyer}.
- **`app/`** — a static demo UI (HTML/CSS/vanilla JS + vendored ethers.js v6, see `NOTICE`). It reads live contract state from the Aevum RPC and, with a wallet connected, drives every transition. No backend, no build step, no CDN.
- **`test/`** — Foundry tests (27) against a 6-decimal mock tUSD8: happy paths, auto-claim, timeout refund, cancel/expiry, disputes both ways, and unauthorized-access reverts for every role-gated function.
- **`script/`** — `deploy.sh` (forge create) and `live-flow.sh` (the full on-chain proof run).

### Safety & trust controls (by design)

- Checks-effects-interactions + a reentrancy lock on every money-moving function.
- Exact-amount funding: the contract pulls precisely the invoiced amount from the buyer, after their explicit ERC-20 approval.
- Confirmation of payee: amount, description, and both parties are committed on-chain at creation, so the funding screen shows the buyer exactly what they are paying for — a swapped address or edited amount would be a different invoice.
- The arbiter is constrained to a binary outcome and must differ from both parties at creation.
- No admin keys, no upgradeability, no fee skim: the contract can only ever hold funds and release them to the invoice's buyer or seller.

## Quick start

### Contracts

```bash
export PATH="$HOME/workspace/tools:$PATH"   # or use your own Foundry install
forge build
forge test        # 27 tests, all passing
```

### Demo UI

With Docker:

```bash
docker compose up          # serves the demo on http://localhost:8080
```

Without Docker (any static server works):

```bash
python3 -m http.server 8080 --directory app
# open http://localhost:8080
```

Then connect a wallet on **QDay Aevum Testnet** (chain 44005, RPC `https://rpc-test.qday.info`). The demo can add the network for you (EIP-3085). Get test funds from the [QDay faucet](https://faucet.qday.info) (5 tQDAY gas + tUSD8 per claim). To point the demo at a different deployment, pass `?escrow=0x…` in the URL or edit `app/config.js`.

### Deploy to Aevum Testnet

```bash
PRIVATE_KEY=0x<testnet-deployer-key> ./script/deploy.sh
# → prints the SettleSafeEscrow address; put it in app/config.js
```

### Live end-to-end proof

```bash
ESCROW=0x<deployed> SELLER_KEY=0x… BUYER_KEY=0x… ARBITER_KEY=0x… ./script/live-flow.sh
# Flow A: create → fund → deliver → release
# Flow B: create → fund → delivery window lapses → refund to buyer
```

## Deployment & on-chain proof

> **Status (2026-12-08): DEPLOYED and proven live on Aevum testnet.** The QDay
> on-chain faucet contract (0xE5074CBbd046AFb491EB8692abD6cF7ECCC6dEE5) is
> still `paused` with a zero balance, so the demo wallets were funded through
> the QDay Discord `/faucet` instead (1 tQDAY + 5 tUSD8 to the buyer, then
> tQDAY redistributed to the seller and arbiter for gas). Deployment and all
> proof flows below were executed on 2026-12-08; every hash links to the
> Aevum testnet explorer.

Demo actors (fresh throwaway testnet keys, generated for this challenge only):

| Role | Address |
|---|---|
| Seller / deployer | `0x734F632DbBbF84C0516dcA85318FB633B7A983e4` |
| Buyer | `0x013db2E38722292dc0eb6FBDcE29aDf730785a79` |
| Arbiter | `0x8dA508C7c954E79AC1133c1d068B3D5B885a301c` |

| Item | Address / tx |
|---|---|
| SettleSafeEscrow | [`0xAd92634cCf79c917e6Ef6C4Cd9A9F09AFA80721d`](https://explorer-test.qday.info/address/0xAd92634cCf79c917e6Ef6C4Cd9A9F09AFA80721d) — deploy tx [`0xd7a69f93…50eec`](https://explorer-test.qday.info/tx/0xd7a69f9315fefc8ac454a2171696a70557d6493c73c4298888fbbce5bd350eec) |
| tUSD8 (official) | `0x456569838f1d43009A91ebA4263147Afd7233483` |
| Flow A (invoice 0, 2.5 tUSD8, create/fund/deliver/release) | create [`0xa9c19968…7f6e7`](https://explorer-test.qday.info/tx/0xa9c19968fad4f4b39b1ed8fa3f9c1d574c434faa6d439529c7bfacf724c7f6e7) · fund [`0x177329b1…388bf`](https://explorer-test.qday.info/tx/0x177329b19025ebb671bef7c0534ddcf0dbcc10f42d016a3278a1482b520388bf) · deliver [`0x4d7fc3d4…0fd1c`](https://explorer-test.qday.info/tx/0x4d7fc3d45f0b108d9d0cf275d1d5bcc1ea032f0e2703ed1d8850ec324ec0fd1c) · release [`0xb4ccf5e8…3a215`](https://explorer-test.qday.info/tx/0xb4ccf5e833a84f295999821092dfe36b21a4cd1d04524732dec685dc6c03a215) — final status **Released** |
| Flow B (invoice 1, 1.25 tUSD8, refund path) | create [`0xbfda8747…fe0b4`](https://explorer-test.qday.info/tx/0xbfda87479a9bb9d40ba12969de0e12672522af3ec15120db558d047c1affe0b4) · fund [`0xd302aad0…fff34`](https://explorer-test.qday.info/tx/0xd302aad057ef15542c19191577bbb2614932c90693706d5e8fecba65d88fff34) — funded and escrowed; its delivery deadline is anchored to the 24 h pay window, so `refundAfterDeadline` unlocks ~2026-12-09 15:20 WIB. The completed refund proof is Flow B2 below. |
| Flow B2 (invoice 3, 1.0 tUSD8, short windows, refund completed) | create [`0x1b3b2797…90eb`](https://explorer-test.qday.info/tx/0x1b3b27977a5545c4779659e09786a3e1834cb556c3354f369f940b8f76d590eb) · fund [`0xab55e986…faa7d`](https://explorer-test.qday.info/tx/0xab55e986266f49847ed51be6d646fbf69126b781034299cd2be3236c0e3faa7d) · refund [`0x8a9c54aa…0cc7b`](https://explorer-test.qday.info/tx/0x8a9c54aa3451d772bc876288235c33c0fd4022a8484720c754140aa728b0cc7b) — final status **Refunded** |
| Flow C (invoice 2, 0.5 tUSD8, dispute path) | create [`0x4d3aea21…904de0`](https://explorer-test.qday.info/tx/0x4d3aea215cc8421ffb461fd113fc057cb363ad0a1c7da86c02a0253548904de0) · fund [`0xb940ac8b…6f8d8`](https://explorer-test.qday.info/tx/0xb940ac8b07386f3f78b9ac8b75a90799188629dc190b8cfdd9093b60dba6f8d8) · dispute [`0x4d94d4ab…23794`](https://explorer-test.qday.info/tx/0x4d94d4ab6016722c89bcdecf20eb0d5de5761ac30e632901c983b1495de23794) · arbiter resolves (refund) [`0x26f5d34f…60cd`](https://explorer-test.qday.info/tx/0x26f5d34f5b5364464667b8645066804a9752fb62362c8aa5b976ce84c45e60cd) — final status **Refunded** |

Network: QDay Aevum Testnet · chain ID 44005 · RPC https://rpc-test.qday.info · Explorer https://explorer-test.qday.info

## Tech used

Solidity 0.8.24 · Foundry (forge/cast) · vanilla JS + ethers.js v6 (vendored) · Docker (python:3.12-alpine static server) · tUSD8 ERC-20 on Aevum Testnet.

## License

MIT — see `LICENSE`. Third-party components and their licenses are listed in `NOTICE`.

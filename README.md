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

> **Status (2026-11-19): deployment pending testnet funding.** The QDay on-chain
> faucet contract (0xE5074CBbd046AFb491EB8692abD6cF7ECCC6dEE5) is currently
> `paused` with a zero balance (the owner paused it on 2026-10-20), so claims
> revert with `EnforcedPause`. The remaining funding routes (web faucet at
> faucet.qday.info, the QDay Discord `/faucet`, or the community faucet) all
> need a browser/captcha or a Discord account. As soon as the three demo
> addresses below hold tQDAY + tUSD8, `script/deploy.sh` and
> `script/live-flow.sh` produce the deployment and proof hashes, which belong
> in this section.

Demo actors (fresh throwaway testnet keys, generated for this challenge only):

| Role | Address |
|---|---|
| Seller / deployer | `0x734F632DbBbF84C0516dcA85318FB633B7A983e4` |
| Buyer | `0x013db2E38722292dc0eb6FBDcE29aDf730785a79` |
| Arbiter | `0x8dA508C7c954E79AC1133c1d068B3D5B885a301c` |

| Item | Address / tx |
|---|---|
| SettleSafeEscrow | _pending funding_ |
| tUSD8 (official) | `0x456569838f1d43009A91ebA4263147Afd7233483` |
| Flow A txs (create/fund/deliver/release) | _pending funding_ |
| Flow B txs (create/fund/refund) | _pending funding_ |

Network: QDay Aevum Testnet · chain ID 44005 · RPC https://rpc-test.qday.info · Explorer https://explorer-test.qday.info

## Tech used

Solidity 0.8.24 · Foundry (forge/cast) · vanilla JS + ethers.js v6 (vendored) · Docker (python:3.12-alpine static server) · tUSD8 ERC-20 on Aevum Testnet.

## License

MIT — see `LICENSE`. Third-party components and their licenses are listed in `NOTICE`.

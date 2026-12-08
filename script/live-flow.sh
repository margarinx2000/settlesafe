#!/usr/bin/env bash
# Run the full SettleSafe flow on Aevum Testnet and print every tx hash.
#
# Flow A (happy path):  create -> fund -> deliver -> release
# Flow B (refund path): create -> fund -> wait out delivery window -> refund
#
# NOTE on Flow B timing: the contract sets deliverDeadline =
# payDeadline + deliverWindow (both anchored at creation), so a refund only
# unlocks after payWindow + deliverWindow seconds. The shipped Flow B uses
# payWindow=86400, so its refund unlocks ~24 h after creation — the 100 s
# sleep below is NOT enough for that invoice. For a same-session refund
# proof, create the invoice with short windows instead (e.g. payWindow=180,
# deliverWindow=120, fund immediately, wait ~5 min, then refund). That is
# exactly what "Flow B2" in the README deployment table did on 2026-12-08.
#
# Required env:
#   ESCROW        deployed SettleSafeEscrow address
#   SELLER_KEY    seller private key (creates invoices, marks delivered)
#   BUYER_KEY     buyer private key  (funds, releases)
# Optional env:
#   ARBITER       arbiter address (default: derived from ARBITER_KEY if set,
#                 else the seller's second account — must differ from both)
#   ARBITER_KEY   arbiter private key (only its address is used here)
#   RPC_URL       default https://rpc-test.qday.info
#   AMOUNT_A      tUSD8 base units for flow A (default 2500000 = 2.5 tUSD8)
#   AMOUNT_B      tUSD8 base units for flow B (default 1250000 = 1.25 tUSD8)
set -euo pipefail
RPC_URL="${RPC_URL:-https://rpc-test.qday.info}"
TUSD8="${TUSD8:-0x456569838f1d43009A91ebA4263147Afd7233483}"
: "${ESCROW:?set ESCROW}"
: "${SELLER_KEY:?set SELLER_KEY}"
: "${BUYER_KEY:?set BUYER_KEY}"
export PATH="$HOME/workspace/tools:$PATH"

SELLER=$(cast wallet address --private-key "$SELLER_KEY")
BUYER=$(cast wallet address --private-key "$BUYER_KEY")
if [ -n "${ARBITER_KEY:-}" ]; then ARBITER=$(cast wallet address --private-key "$ARBITER_KEY"); fi
: "${ARBITER:?set ARBITER or ARBITER_KEY}"
AMOUNT_A="${AMOUNT_A:-2500000}"
AMOUNT_B="${AMOUNT_B:-1250000}"

echo "seller=$SELLER buyer=$BUYER arbiter=$ARBITER escrow=$ESCROW"

send() { # send <key> <to> <sig> [args...] -> prints tx hash
  local key="$1"; shift
  cast send --rpc-url "$RPC_URL" --private-key "$key" --legacy "$@" --json | python3 -c "import json,sys; print(json.load(sys.stdin)['transactionHash'])"
}

echo "--- Flow A: create -> fund -> deliver -> release"
TX=$(send "$SELLER_KEY" "$ESCROW" "createInvoice(address,address,uint256,string,uint64,uint64,uint32)" "$BUYER" "$ARBITER" "$AMOUNT_A" "SettleSafe live proof A — website design invoice" 86400 172800 259200)
echo "createInvoice: $TX"
ID_A=$(cast call "$ESCROW" "invoiceCount()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
ID_A=$((ID_A - 1))
echo "invoice id A: $ID_A"
TX=$(send "$BUYER_KEY" "$TUSD8" "approve(address,uint256)" "$ESCROW" "$AMOUNT_A"); echo "approve: $TX"
TX=$(send "$BUYER_KEY" "$ESCROW" "fundInvoice(uint256)" "$ID_A"); echo "fundInvoice: $TX"
TX=$(send "$SELLER_KEY" "$ESCROW" "markDelivered(uint256)" "$ID_A"); echo "markDelivered: $TX"
TX=$(send "$BUYER_KEY" "$ESCROW" "release(uint256)" "$ID_A"); echo "release: $TX"

echo "--- Flow B: create -> fund -> (delivery window 90s) -> refundAfterDeadline"
TX=$(send "$SELLER_KEY" "$ESCROW" "createInvoice(address,address,uint256,string,uint64,uint64,uint32)" "$BUYER" "$ARBITER" "$AMOUNT_B" "SettleSafe live proof B — refund path invoice" 86400 90 259200)
echo "createInvoice: $TX"
ID_B=$(cast call "$ESCROW" "invoiceCount()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
ID_B=$((ID_B - 1))
echo "invoice id B: $ID_B"
TX=$(send "$BUYER_KEY" "$TUSD8" "approve(address,uint256)" "$ESCROW" "$AMOUNT_B"); echo "approve: $TX"
TX=$(send "$BUYER_KEY" "$ESCROW" "fundInvoice(uint256)" "$ID_B"); echo "fundInvoice: $TX"
echo "waiting 100s for the delivery window to lapse..."
sleep 100
TX=$(send "$BUYER_KEY" "$ESCROW" "refundAfterDeadline(uint256)" "$ID_B"); echo "refundAfterDeadline: $TX"
echo "done."

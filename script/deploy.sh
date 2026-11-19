#!/usr/bin/env bash
# Deploy SettleSafeEscrow to Aevum Testnet and print the address.
# Usage:
#   PRIVATE_KEY=0x... ./script/deploy.sh
# RPC_URL defaults to the public Aevum RPC; set it to a local relay if your
# network needs one.
set -euo pipefail
RPC_URL="${RPC_URL:-https://rpc-test.qday.info}"
TUSD8="${TUSD8:-0x456569838f1d43009A91ebA4263147Afd7233483}"
: "${PRIVATE_KEY:?set PRIVATE_KEY (testnet deployer key)}"
export PATH="$HOME/workspace/tools:$PATH"
forge create src/SettleSafeEscrow.sol:SettleSafeEscrow \
  --rpc-url "$RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --constructor-args "$TUSD8"

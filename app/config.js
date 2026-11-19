// SettleSafe demo configuration — Aevum Testnet (QDay).
// ESCROW_ADDRESS is filled in after deployment (see README "Deployments").
// You can also override it per-visit with ?escrow=0x... in the URL.
window.SETTLESAFE_CONFIG = {
  chainId: 44005,
  chainName: "QDay Aevum Testnet",
  rpcUrl: "https://rpc-test.qday.info",
  explorerUrl: "https://explorer-test.qday.info",
  nativeSymbol: "tQDAY",
  tusd8Address: "0x456569838f1d43009A91ebA4263147Afd7233483",
  escrowAddress: "0x0000000000000000000000000000000000000000" // TODO: set after deploy
};

/* SettleSafe demo — talks directly to the SettleSafeEscrow contract on
 * Aevum Testnet from the browser. No backend, no CDN: ethers v6 is vendored
 * under vendor/. Read-only browsing works without a wallet; actions need an
 * EIP-1193 wallet (MetaMask etc.) connected to chain 44005. */
(function () {
  "use strict";
  const CFG = window.SETTLESAFE_CONFIG;
  const params = new URLSearchParams(location.search);
  const ESCROW = params.get("escrow") || CFG.escrowAddress;
  const ZERO = "0x0000000000000000000000000000000000000000";

  const ERC20_ABI = [
    "function balanceOf(address) view returns (uint256)",
    "function allowance(address,address) view returns (uint256)",
    "function approve(address,uint256) returns (bool)",
    "function decimals() view returns (uint8)"
  ];
  const ESCROW_ABI = [
    "function createInvoice(address,address,uint256,string,uint64,uint64,uint32) returns (uint256)",
    "function fundInvoice(uint256)",
    "function cancelInvoice(uint256)",
    "function markDelivered(uint256)",
    "function release(uint256)",
    "function claimAfterReview(uint256)",
    "function refundAfterDeadline(uint256)",
    "function raiseDispute(uint256)",
    "function resolveDispute(uint256,bool)",
    "function invoiceCount() view returns (uint256)",
    "function totalEscrowed() view returns (uint256)",
    "function getInvoice(uint256) view returns (tuple(address seller,address buyer,address arbiter,uint256 amount,uint64 payDeadline,uint64 deliverDeadline,uint64 reviewDeadline,uint32 reviewWindow,uint8 status,uint8 statusBeforeDispute,string description))"
  ];
  const STATUSES = ["Created", "Funded", "Delivered", "Released", "Refunded", "Cancelled", "Disputed"];

  const $ = (id) => document.getElementById(id);
  let readProvider, walletProvider, signer, account = null;
  let escrowRead, tokenRead, escrowWrite, tokenWrite;

  function banner(msg, isErr) {
    const b = $("banner");
    if (!msg) { b.classList.add("hidden"); return; }
    b.textContent = msg;
    b.classList.toggle("err", !!isErr);
    b.classList.remove("hidden");
  }
  function txLink(hash) {
    return CFG.explorerUrl + "/tx/" + hash;
  }
  function addrLink(a) {
    return CFG.explorerUrl + "/address/" + a;
  }
  function short(a) { return a ? a.slice(0, 6) + "…" + a.slice(-4) : ""; }
  function fmtTusd8(v) { return ethers.formatUnits(v, 6); }
  function fmtTime(ts) {
    if (!ts || Number(ts) === 0) return "—";
    return new Date(Number(ts) * 1000).toLocaleString();
  }
  function countdown(ts) {
    const now = Math.floor(Date.now() / 1000);
    const d = Number(ts) - now;
    if (d <= 0) return "passed";
    const h = Math.floor(d / 3600), m = Math.floor((d % 3600) / 60);
    return "in " + (h >= 24 ? Math.floor(h / 24) + "d " + (h % 24) + "h" : h + "h " + m + "m");
  }

  async function init() {
    readProvider = new ethers.JsonRpcProvider(CFG.rpcUrl);
    tokenRead = new ethers.Contract(CFG.tusd8Address, ERC20_ABI, readProvider);
    $("escrowAddr").textContent = ESCROW;
    $("escrowLink").href = addrLink(ESCROW);
    if (ESCROW === ZERO) {
      banner("The escrow address in config.js is not set yet — set it after deployment (or pass ?escrow=0x…). Browsing is disabled until then.", true);
      return;
    }
    escrowRead = new ethers.Contract(ESCROW, ESCROW_ABI, readProvider);
    await refreshList();
  }

  async function connect() {
    if (!window.ethereum) {
      banner("No wallet found. Install MetaMask (or any EIP-1193 wallet) to create and act on invoices. You can still browse invoices read-only.", true);
      return;
    }
    walletProvider = new ethers.BrowserProvider(window.ethereum);
    const net = await walletProvider.getNetwork();
    if (Number(net.chainId) !== CFG.chainId) {
      try {
        await window.ethereum.request({
          method: "wallet_switchEthereumChain",
          params: [{ chainId: "0x" + CFG.chainId.toString(16) }]
        });
      } catch (e) {
        // Chain not added yet — add it (EIP-3085).
        await window.ethereum.request({
          method: "wallet_addEthereumChain",
          params: [{
            chainId: "0x" + CFG.chainId.toString(16),
            chainName: CFG.chainName,
            rpcUrls: [CFG.rpcUrl],
            blockExplorerUrls: [CFG.explorerUrl],
            nativeCurrency: { name: CFG.nativeSymbol, symbol: CFG.nativeSymbol, decimals: 18 }
          }]
        });
      }
      walletProvider = new ethers.BrowserProvider(window.ethereum);
    }
    signer = await walletProvider.getSigner();
    account = (await signer.getAddress()).toLowerCase();
    escrowWrite = new ethers.Contract(ESCROW, ESCROW_ABI, signer);
    tokenWrite = new ethers.Contract(CFG.tusd8Address, ERC20_ABI, signer);
    $("connectBtn").textContent = short(account);
    await refreshBalances();
    banner("");
    const id = $("lookupId").value;
    if (id !== "") loadInvoice(Number(id));
  }

  async function refreshBalances() {
    if (!account) return;
    const [gas, tok] = await Promise.all([
      readProvider.getBalance(account),
      tokenRead.balanceOf(account)
    ]);
    $("balances").textContent =
      ethers.formatEther(gas) + " " + CFG.nativeSymbol + " · " + fmtTusd8(tok) + " tUSD8";
  }

  async function send(fn, outEl, doneMsg) {
    try {
      outEl.innerHTML = "Sending transaction…";
      const tx = await fn();
      outEl.innerHTML = 'Waiting for confirmation: <a target="_blank" rel="noopener" href="' + txLink(tx.hash) + '">' + tx.hash + "</a>";
      await tx.wait();
      outEl.innerHTML = doneMsg + ' · <a target="_blank" rel="noopener" href="' + txLink(tx.hash) + '">tx</a>';
      await refreshBalances();
      await refreshList();
      const id = $("lookupId").value;
      if (id !== "") loadInvoice(Number(id));
    } catch (e) {
      outEl.innerHTML = "Error: " + (e.shortMessage || e.message || String(e));
    }
  }

  // ---------------------------------------------------------------
  // Create invoice (seller)
  // ---------------------------------------------------------------
  $("createBtn").addEventListener("click", async () => {
    const out = $("createOut");
    if (!signer) { out.textContent = "Connect your wallet first."; return; }
    const buyer = $("fBuyer").value.trim();
    const arbiter = $("fArbiter").value.trim();
    const amountStr = $("fAmount").value.trim();
    const desc = $("fDesc").value.trim();
    if (!ethers.isAddress(buyer) || !ethers.isAddress(arbiter)) { out.textContent = "Buyer and arbiter must be valid addresses."; return; }
    if (!amountStr || Number(amountStr) <= 0) { out.textContent = "Enter an amount above zero."; return; }
    const amount = ethers.parseUnits(amountStr, 6);
    const pay = BigInt(Math.round(Number($("fPayH").value || 24) * 3600));
    const del = BigInt(Math.round(Number($("fDelH").value || 48) * 3600));
    const rev = Math.round(Number($("fRevH").value || 72) * 3600);
    await send(
      () => escrowWrite.createInvoice(buyer, arbiter, amount, desc, pay, del, rev),
      out,
      "Invoice created. Share its ID (see Recent invoices) with the buyer so they can fund it."
    );
  });

  // ---------------------------------------------------------------
  // Invoice view + role-aware actions
  // ---------------------------------------------------------------
  async function loadInvoice(id) {
    const box = $("invoiceBox");
    if (!escrowRead) { box.innerHTML = "<p class='hint'>Escrow not configured.</p>"; return; }
    let inv;
    try {
      inv = await escrowRead.getInvoice(id);
    } catch (e) {
      box.innerHTML = "<p class='hint'>Invoice #" + id + " does not exist yet.</p>";
      return;
    }
    const status = STATUSES[Number(inv.status)];
    const me = account || "";
    const isSeller = me === inv.seller.toLowerCase();
    const isBuyer = me === inv.buyer.toLowerCase();
    const isArbiter = me === inv.arbiter.toLowerCase();
    const now = Math.floor(Date.now() / 1000);

    const steps = ["Created", "Funded", "Delivered", "Released"];
    const stepIdx = { Created: 0, Funded: 1, Delivered: 2, Released: 3 }[status];
    let stepsHtml = "";
    if (stepIdx !== undefined) {
      stepsHtml = "<div class='steps'>" + steps.map((s, i) =>
        "<span class='step " + (i < stepIdx ? "done" : i === stepIdx ? "now" : "") + "'>" + s + "</span>").join("") + "</div>";
    }

    let actions = "";
    const btn = (idAttr, label, cls) => "<button id='" + idAttr + "' class='" + (cls || "") + "'>" + label + "</button>";
    if (!signer) actions = "<p class='hint'>Connect a wallet to act on this invoice.</p>";
    else if (status === "Created" && isBuyer && now <= Number(inv.payDeadline)) actions = btn("aFund", "Approve + fund " + fmtTusd8(inv.amount) + " tUSD8", "primary");
    else if (status === "Created" && (isBuyer || isSeller)) actions = btn("aCancel", "Cancel invoice", "danger");
    else if (status === "Funded" && isSeller && now <= Number(inv.deliverDeadline)) actions = btn("aDeliver", "Mark delivered", "primary") + btn("aDispute", "Raise dispute", "danger");
    else if (status === "Funded" && isBuyer) actions = btn("aRelease", "Release to seller", "good") + btn("aDispute", "Raise dispute", "danger") + (now > Number(inv.deliverDeadline) ? btn("aRefund", "Refund (delivery deadline passed)") : "");
    else if (status === "Funded" && now > Number(inv.deliverDeadline)) actions = btn("aRefund", "Trigger refund to buyer");
    else if (status === "Delivered" && isBuyer) actions = btn("aRelease", "Release to seller", "good") + btn("aDispute", "Raise dispute", "danger");
    else if (status === "Delivered" && isSeller) actions = (now > Number(inv.reviewDeadline) ? btn("aClaim", "Claim (review window over)", "good") : "") + btn("aDispute", "Raise dispute", "danger");
    else if (status === "Disputed" && isArbiter) actions = btn("aResolveSeller", "Resolve: pay seller", "good") + btn("aResolveBuyer", "Resolve: refund buyer", "danger");
    else if (status === "Disputed") actions = "<p class='hint'>Frozen — waiting for the arbiter.</p>";

    box.innerHTML =
      "<div><span class='status " + status + "'>" + status + "</span> <strong>Invoice #" + id + "</strong></div>" +
      stepsHtml +
      "<dl class='kv'>" +
      "<dt>Amount</dt><dd><strong>" + fmtTusd8(inv.amount) + " tUSD8</strong></dd>" +
      "<dt>Description</dt><dd>" + escapeHtml(inv.description) + "</dd>" +
      "<dt>Seller</dt><dd><a target='_blank' rel='noopener' href='" + addrLink(inv.seller) + "'>" + inv.seller + "</a>" + (isSeller ? " (you)" : "") + "</dd>" +
      "<dt>Buyer</dt><dd><a target='_blank' rel='noopener' href='" + addrLink(inv.buyer) + "'>" + inv.buyer + "</a>" + (isBuyer ? " (you)" : "") + "</dd>" +
      "<dt>Arbiter</dt><dd><a target='_blank' rel='noopener' href='" + addrLink(inv.arbiter) + "'>" + inv.arbiter + "</a>" + (isArbiter ? " (you)" : "") + "</dd>" +
      "<dt>Pay by</dt><dd>" + fmtTime(inv.payDeadline) + " (" + countdown(inv.payDeadline) + ")</dd>" +
      "<dt>Deliver by</dt><dd>" + fmtTime(inv.deliverDeadline) + " (" + countdown(inv.deliverDeadline) + ")</dd>" +
      (Number(inv.reviewDeadline) > 0 ? "<dt>Review until</dt><dd>" + fmtTime(inv.reviewDeadline) + " (" + countdown(inv.reviewDeadline) + ")</dd>" : "") +
      "</dl>" +
      "<div class='actions'>" + actions + "</div><div id='invOut' class='out'></div>";

    const out = () => $("invOut");
    const wire = (idAttr, fn, msg) => { const el = $(idAttr); if (el) el.addEventListener("click", () => send(fn, out(), msg)); };
    wire("aFund", async () => {
      const allowance = await tokenRead.allowance(inv.buyer, ESCROW);
      if (allowance < inv.amount) {
        const ap = await tokenWrite.approve(ESCROW, inv.amount);
        await ap.wait();
      }
      return escrowWrite.fundInvoice(id);
    }, "Invoice funded — the tUSD8 is now locked in escrow.");
    wire("aCancel", () => escrowWrite.cancelInvoice(id), "Invoice cancelled.");
    wire("aDeliver", () => escrowWrite.markDelivered(id), "Marked delivered — the buyer's review window is running.");
    wire("aRelease", () => escrowWrite.release(id), "Released — the seller has been paid.");
    wire("aClaim", () => escrowWrite.claimAfterReview(id), "Claimed — you have been paid.");
    wire("aRefund", () => escrowWrite.refundAfterDeadline(id), "Refunded — the buyer got the deposit back.");
    wire("aDispute", () => escrowWrite.raiseDispute(id), "Dispute raised — the invoice is frozen for the arbiter.");
    wire("aResolveSeller", () => escrowWrite.resolveDispute(id, true), "Resolved — seller paid.");
    wire("aResolveBuyer", () => escrowWrite.resolveDispute(id, false), "Resolved — buyer refunded.");
  }

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  async function refreshList() {
    const box = $("listBox");
    if (!escrowRead) { box.innerHTML = "<p class='hint'>Escrow not configured.</p>"; return; }
    try {
      const count = Number(await escrowRead.invoiceCount());
      const escrowed = await escrowRead.totalEscrowed();
      if (count === 0) {
        box.innerHTML = "<p class='hint'>No invoices yet. Total escrowed: 0 tUSD8.</p>";
        return;
      }
      let html = "<p class='hint'>" + count + " invoice(s) · total escrowed now: <strong>" + fmtTusd8(escrowed) + " tUSD8</strong></p>";
      const from = Math.max(0, count - 10);
      for (let i = count - 1; i >= from; i--) {
        const inv = await escrowRead.getInvoice(i);
        html += "<div class='item' data-id='" + i + "'>#" + i + " · <span class='status " + STATUSES[Number(inv.status)] + "'>" +
          STATUSES[Number(inv.status)] + "</span> · " + fmtTusd8(inv.amount) + " tUSD8 · " + escapeHtml(inv.description) + "</div>";
      }
      box.innerHTML = html;
      box.querySelectorAll(".item").forEach((el) => el.addEventListener("click", () => {
        $("lookupId").value = el.getAttribute("data-id");
        loadInvoice(Number(el.getAttribute("data-id")));
      }));
    } catch (e) {
      box.innerHTML = "<p class='hint'>Could not load invoices: " + (e.shortMessage || e.message) + "</p>";
    }
  }

  $("connectBtn").addEventListener("click", connect);
  $("loadBtn").addEventListener("click", () => loadInvoice(Number($("lookupId").value)));
  $("refreshBtn").addEventListener("click", () => { loadInvoice(Number($("lookupId").value)); refreshList(); });

  init().then(() => {
    const id = $("lookupId").value;
    if (id !== "" && ESCROW !== ZERO) loadInvoice(Number(id));
  });
})();

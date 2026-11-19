// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal ERC-20 interface — all SettleSafe needs from tUSD8.
interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @title SettleSafeEscrow
/// @notice Escrowed invoice payments in tUSD8 on Aevum Testnet.
///
/// A seller creates an invoice naming the buyer, the amount, an arbiter and
/// three time windows. The buyer funds the invoice by depositing the exact
/// amount into this contract — the money never goes straight to the seller.
/// After the seller marks the work delivered, the buyer releases the funds;
/// if the buyer stays silent past the review window, the seller can claim
/// automatically. If the seller never delivers, the buyer reclaims the full
/// deposit after the delivery deadline. Either party can raise a dispute
/// while money is locked, and only the named arbiter can resolve it.
///
/// Safety properties:
///  - Funds move only on explicit state transitions, always in full.
///  - Every money-moving function is behind a reentrancy lock and follows
///    checks-effects-interactions.
///  - Deadlines are enforced on every transition; expired invoices can
///    always be unwound by the party the funds belong to.
///  - The arbiter can only choose between the two outcomes (pay the seller
///    or refund the buyer) — it can never redirect funds elsewhere.
contract SettleSafeEscrow {
    enum Status {
        Created, // invoice issued, waiting for the buyer to fund it
        Funded, // buyer's tUSD8 is locked in this contract
        Delivered, // seller marked the work delivered; review window running
        Released, // terminal: seller was paid
        Refunded, // terminal: buyer got the deposit back
        Cancelled, // terminal: closed before funding (or expired unfunded)
        Disputed // frozen pending the arbiter's decision
    }

    struct Invoice {
        address seller;
        address buyer;
        address arbiter;
        uint256 amount; // in tUSD8 base units (6 decimals)
        uint64 payDeadline; // fund at or before this timestamp
        uint64 deliverDeadline; // seller must deliver at or before this
        uint64 reviewDeadline; // set on delivery: buyer reviews until this
        uint32 reviewWindow; // seconds the buyer gets after delivery
        Status status;
        Status statusBeforeDispute; // Funded or Delivered, for the record
        string description;
    }

    IERC20 public immutable token;
    uint256 public invoiceCount;
    mapping(uint256 => Invoice) private _invoices;

    bool private _locked;

    event InvoiceCreated(
        uint256 indexed id, address indexed seller, address indexed buyer, address arbiter, uint256 amount
    );
    event InvoiceFunded(uint256 indexed id, address indexed buyer, uint256 amount);
    event InvoiceCancelled(uint256 indexed id, address indexed by);
    event InvoiceDelivered(uint256 indexed id, uint64 reviewDeadline);
    event InvoiceReleased(uint256 indexed id, address indexed seller, uint256 amount);
    event InvoiceRefunded(uint256 indexed id, address indexed buyer, uint256 amount);
    event DisputeRaised(uint256 indexed id, address indexed by);
    event DisputeResolved(uint256 indexed id, bool releasedToSeller);

    modifier nonReentrant() {
        require(!_locked, "SettleSafe: reentrant call");
        _locked = true;
        _;
        _locked = false;
    }

    constructor(address tokenAddress) {
        require(tokenAddress != address(0), "SettleSafe: token is zero address");
        token = IERC20(tokenAddress);
    }

    // ------------------------------------------------------------------
    // Lifecycle
    // ------------------------------------------------------------------

    /// @notice Create an invoice. The caller is the seller (payee).
    /// @param buyer The client who will fund and later release the payment.
    /// @param arbiter Neutral third party who can resolve a dispute. Must
    ///        differ from both seller and buyer so it is actually neutral.
    /// @param amount Invoice amount in tUSD8 base units (6 decimals).
    /// @param description What the invoice is for — committed on-chain so the
    ///        buyer sees exactly what they are funding (confirmation of payee).
    /// @param payWindow Seconds the buyer has to fund the invoice.
    /// @param deliverWindow Seconds after funding the seller has to deliver.
    /// @param reviewWindow Seconds after delivery the buyer has to review
    ///        before the seller may claim automatically.
    function createInvoice(
        address buyer,
        address arbiter,
        uint256 amount,
        string calldata description,
        uint64 payWindow,
        uint64 deliverWindow,
        uint32 reviewWindow
    ) external returns (uint256 id) {
        require(buyer != address(0), "SettleSafe: buyer is zero address");
        require(buyer != msg.sender, "SettleSafe: buyer cannot be the seller");
        require(arbiter != address(0), "SettleSafe: arbiter is zero address");
        require(arbiter != msg.sender && arbiter != buyer, "SettleSafe: arbiter must be neutral");
        require(amount > 0, "SettleSafe: amount is zero");
        require(payWindow > 0 && deliverWindow > 0 && reviewWindow > 0, "SettleSafe: windows must be positive");

        id = invoiceCount++;
        Invoice storage inv = _invoices[id];
        inv.seller = msg.sender;
        inv.buyer = buyer;
        inv.arbiter = arbiter;
        inv.amount = amount;
        inv.payDeadline = uint64(block.timestamp) + payWindow;
        inv.deliverDeadline = inv.payDeadline + deliverWindow;
        inv.reviewWindow = reviewWindow;
        inv.status = Status.Created;
        inv.description = description;

        emit InvoiceCreated(id, msg.sender, buyer, arbiter, amount);
    }

    /// @notice Fund an invoice: pulls exactly `amount` tUSD8 from the buyer
    /// into escrow. The buyer must have approved this contract first.
    function fundInvoice(uint256 id) external nonReentrant {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Created, "SettleSafe: not awaiting funding");
        require(msg.sender == inv.buyer, "SettleSafe: only the buyer can fund");
        require(block.timestamp <= inv.payDeadline, "SettleSafe: payment deadline passed");

        inv.status = Status.Funded;
        require(token.transferFrom(msg.sender, address(this), inv.amount), "SettleSafe: transfer failed");
        emit InvoiceFunded(id, msg.sender, inv.amount);
    }

    /// @notice Cancel an unfunded invoice. Either party may cancel; after the
    /// payment deadline anyone may close it as expired (no funds move).
    function cancelInvoice(uint256 id) external {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Created, "SettleSafe: not cancellable");
        bool isParty = msg.sender == inv.seller || msg.sender == inv.buyer;
        require(isParty || block.timestamp > inv.payDeadline, "SettleSafe: only a party, or after expiry");

        inv.status = Status.Cancelled;
        emit InvoiceCancelled(id, msg.sender);
    }

    /// @notice Seller marks the work delivered. Starts the buyer's review
    /// window; after it expires the seller can claim without the buyer.
    function markDelivered(uint256 id) external {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Funded, "SettleSafe: not funded");
        require(msg.sender == inv.seller, "SettleSafe: only the seller can deliver");
        require(block.timestamp <= inv.deliverDeadline, "SettleSafe: delivery deadline passed");

        inv.status = Status.Delivered;
        inv.reviewDeadline = uint64(block.timestamp) + inv.reviewWindow;
        emit InvoiceDelivered(id, inv.reviewDeadline);
    }

    /// @notice Buyer confirms the work and releases the escrow to the seller.
    /// Allowed from Funded (buyer is satisfied early) or Delivered.
    function release(uint256 id) external nonReentrant {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Funded || inv.status == Status.Delivered, "SettleSafe: nothing to release");
        require(msg.sender == inv.buyer, "SettleSafe: only the buyer can release");

        inv.status = Status.Released;
        _pay(inv.seller, inv.amount);
        emit InvoiceReleased(id, inv.seller, inv.amount);
    }

    /// @notice Seller claims the payment after the buyer let the review
    /// window expire without acting — silence is acceptance, as in trade
    /// terms. The buyer had the full window to release or dispute.
    function claimAfterReview(uint256 id) external nonReentrant {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Delivered, "SettleSafe: not delivered");
        require(msg.sender == inv.seller, "SettleSafe: only the seller can claim");
        require(block.timestamp > inv.reviewDeadline, "SettleSafe: review window still open");

        inv.status = Status.Released;
        _pay(inv.seller, inv.amount);
        emit InvoiceReleased(id, inv.seller, inv.amount);
    }

    /// @notice Buyer reclaims the full deposit when the seller never
    /// delivered by the delivery deadline. Callable by anyone once due —
    /// the money can only ever go back to the buyer.
    function refundAfterDeadline(uint256 id) external nonReentrant {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Funded, "SettleSafe: not funded");
        require(block.timestamp > inv.deliverDeadline, "SettleSafe: delivery window still open");

        inv.status = Status.Refunded;
        _pay(inv.buyer, inv.amount);
        emit InvoiceRefunded(id, inv.buyer, inv.amount);
    }

    // ------------------------------------------------------------------
    // Disputes
    // ------------------------------------------------------------------

    /// @notice Freeze a funded or delivered invoice for the arbiter. Either
    /// party may raise a dispute; while disputed, no other transition runs.
    function raiseDispute(uint256 id) external {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Funded || inv.status == Status.Delivered, "SettleSafe: nothing to dispute");
        require(msg.sender == inv.buyer || msg.sender == inv.seller, "SettleSafe: only a party can dispute");

        inv.statusBeforeDispute = inv.status;
        inv.status = Status.Disputed;
        emit DisputeRaised(id, msg.sender);
    }

    /// @notice Arbiter decides: pay the seller or refund the buyer. Those
    /// are the only two outcomes — the arbiter cannot take or redirect funds.
    function resolveDispute(uint256 id, bool releaseToSeller) external nonReentrant {
        Invoice storage inv = _invoices[id];
        require(inv.status == Status.Disputed, "SettleSafe: not disputed");
        require(msg.sender == inv.arbiter, "SettleSafe: only the arbiter can resolve");

        if (releaseToSeller) {
            inv.status = Status.Released;
            _pay(inv.seller, inv.amount);
            emit InvoiceReleased(id, inv.seller, inv.amount);
        } else {
            inv.status = Status.Refunded;
            _pay(inv.buyer, inv.amount);
            emit InvoiceRefunded(id, inv.buyer, inv.amount);
        }
        emit DisputeResolved(id, releaseToSeller);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function getInvoice(uint256 id) external view returns (Invoice memory) {
        require(id < invoiceCount, "SettleSafe: no such invoice");
        return _invoices[id];
    }

    /// @notice tUSD8 currently locked in escrow across all open invoices is
    /// simply this contract's token balance.
    function totalEscrowed() external view returns (uint256) {
        return token.balanceOf(address(this));
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _pay(address to, uint256 amount) internal {
        require(token.transfer(to, amount), "SettleSafe: payout failed");
    }
}

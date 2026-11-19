// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SettleSafeEscrow} from "../src/SettleSafeEscrow.sol";
import {MockTUSD8} from "./MockTUSD8.sol";

/// @notice Minimal cheatcode surface (avoids a forge-std dependency).
interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectRevert() external;
}

/// @notice Behavioural tests for SettleSafeEscrow. Plain assertions: a failed
/// require() fails the test. Run with `forge test`.
contract SettleSafeEscrowTest {
    Vm private constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    address private constant SELLER = address(0x5E11);
    address private constant BUYER = address(0xB04E);
    address private constant ARBITER = address(0xA2B1);
    address private constant STRANGER = address(0x57AA);

    uint256 private constant AMOUNT = 250 * 1e6; // 250 tUSD8
    uint64 private constant PAY_WINDOW = 1 days;
    uint64 private constant DELIVER_WINDOW = 2 days;
    uint32 private constant REVIEW_WINDOW = 3 days;

    MockTUSD8 private token;
    SettleSafeEscrow private escrow;

    function setUp() public {
        token = new MockTUSD8();
        escrow = new SettleSafeEscrow(address(token));
        token.mint(BUYER, 1_000 * 1e6);
    }

    // --------------------------------------------------------------
    // helpers
    // --------------------------------------------------------------

    function _create() internal returns (uint256 id) {
        vm.prank(SELLER);
        id = escrow.createInvoice(BUYER, ARBITER, AMOUNT, "Logo design package", PAY_WINDOW, DELIVER_WINDOW, REVIEW_WINDOW);
    }

    function _createAndFund() internal returns (uint256 id) {
        id = _create();
        vm.prank(BUYER);
        token.approve(address(escrow), AMOUNT);
        vm.prank(BUYER);
        escrow.fundInvoice(id);
    }

    function _createFundDeliver() internal returns (uint256 id) {
        id = _createAndFund();
        vm.prank(SELLER);
        escrow.markDelivered(id);
    }

    function assertEq(uint256 a, uint256 b, string memory what) internal pure {
        require(a == b, what);
    }

    function assertEqAddr(address a, address b, string memory what) internal pure {
        require(a == b, what);
    }

    function assertStatus(uint256 id, SettleSafeEscrow.Status want, string memory what) internal view {
        SettleSafeEscrow.Invoice memory inv = escrow.getInvoice(id);
        require(inv.status == want, what);
    }

    // --------------------------------------------------------------
    // happy paths
    // --------------------------------------------------------------

    function testCreateStoresTerms() public {
        uint256 id = _create();
        SettleSafeEscrow.Invoice memory inv = escrow.getInvoice(id);
        assertEqAddr(inv.seller, SELLER, "seller stored");
        assertEqAddr(inv.buyer, BUYER, "buyer stored");
        assertEqAddr(inv.arbiter, ARBITER, "arbiter stored");
        assertEq(inv.amount, AMOUNT, "amount stored");
        assertStatus(id, SettleSafeEscrow.Status.Created, "starts Created");
        assertEq(escrow.invoiceCount(), 1, "count increments");
    }

    function testFundLocksExactAmount() public {
        uint256 id = _createAndFund();
        assertStatus(id, SettleSafeEscrow.Status.Funded, "funded");
        assertEq(token.balanceOf(address(escrow)), AMOUNT, "escrow holds the deposit");
        assertEq(token.balanceOf(BUYER), 1_000 * 1e6 - AMOUNT, "buyer debited exactly");
        assertEq(escrow.totalEscrowed(), AMOUNT, "totalEscrowed matches");
    }

    function testHappyPathReleaseAfterDelivery() public {
        uint256 id = _createFundDeliver();
        vm.prank(BUYER);
        escrow.release(id);
        assertStatus(id, SettleSafeEscrow.Status.Released, "released");
        assertEq(token.balanceOf(SELLER), AMOUNT, "seller paid in full");
        assertEq(token.balanceOf(address(escrow)), 0, "escrow empty");
    }

    function testBuyerCanReleaseEarlyFromFunded() public {
        uint256 id = _createAndFund();
        vm.prank(BUYER);
        escrow.release(id);
        assertStatus(id, SettleSafeEscrow.Status.Released, "released early");
        assertEq(token.balanceOf(SELLER), AMOUNT, "seller paid");
    }

    function testSellerClaimsAfterReviewWindow() public {
        uint256 id = _createFundDeliver();
        SettleSafeEscrow.Invoice memory inv = escrow.getInvoice(id);
        vm.warp(inv.reviewDeadline + 1);
        vm.prank(SELLER);
        escrow.claimAfterReview(id);
        assertStatus(id, SettleSafeEscrow.Status.Released, "auto-released");
        assertEq(token.balanceOf(SELLER), AMOUNT, "seller paid after silence");
    }

    // --------------------------------------------------------------
    // refund / timeout paths
    // --------------------------------------------------------------

    function testRefundWhenSellerNeverDelivers() public {
        uint256 id = _createAndFund();
        SettleSafeEscrow.Invoice memory inv = escrow.getInvoice(id);
        vm.warp(inv.deliverDeadline + 1);
        // anyone may trigger it; the money can only go back to the buyer
        vm.prank(STRANGER);
        escrow.refundAfterDeadline(id);
        assertStatus(id, SettleSafeEscrow.Status.Refunded, "refunded");
        assertEq(token.balanceOf(BUYER), 1_000 * 1e6, "buyer made whole");
        assertEq(token.balanceOf(address(escrow)), 0, "escrow empty");
    }

    function testCancelBeforeFundingByEitherParty() public {
        uint256 id = _create();
        vm.prank(BUYER);
        escrow.cancelInvoice(id);
        assertStatus(id, SettleSafeEscrow.Status.Cancelled, "cancelled by buyer");
    }

    function testExpiredUnfundedInvoiceCanBeClosedByAnyone() public {
        uint256 id = _create();
        SettleSafeEscrow.Invoice memory inv = escrow.getInvoice(id);
        vm.warp(inv.payDeadline + 1);
        vm.prank(STRANGER);
        escrow.cancelInvoice(id);
        assertStatus(id, SettleSafeEscrow.Status.Cancelled, "expired invoice closed");
    }

    // --------------------------------------------------------------
    // disputes
    // --------------------------------------------------------------

    function testDisputeResolvedToSeller() public {
        uint256 id = _createFundDeliver();
        vm.prank(BUYER);
        escrow.raiseDispute(id);
        assertStatus(id, SettleSafeEscrow.Status.Disputed, "disputed");
        vm.prank(ARBITER);
        escrow.resolveDispute(id, true);
        assertStatus(id, SettleSafeEscrow.Status.Released, "arbiter released");
        assertEq(token.balanceOf(SELLER), AMOUNT, "seller paid by arbiter");
    }

    function testDisputeResolvedToBuyer() public {
        uint256 id = _createAndFund();
        vm.prank(SELLER);
        escrow.raiseDispute(id);
        vm.prank(ARBITER);
        escrow.resolveDispute(id, false);
        assertStatus(id, SettleSafeEscrow.Status.Refunded, "arbiter refunded");
        assertEq(token.balanceOf(BUYER), 1_000 * 1e6, "buyer refunded by arbiter");
    }

    // --------------------------------------------------------------
    // unauthorized access / invalid transitions
    // --------------------------------------------------------------

    function testStrangerCannotFund() public {
        uint256 id = _create();
        token.mint(STRANGER, AMOUNT);
        vm.prank(STRANGER);
        token.approve(address(escrow), AMOUNT);
        vm.prank(STRANGER);
        vm.expectRevert();
        escrow.fundInvoice(id);
    }

    function testSellerCannotFundOwnInvoice() public {
        uint256 id = _create();
        token.mint(SELLER, AMOUNT);
        vm.prank(SELLER);
        token.approve(address(escrow), AMOUNT);
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.fundInvoice(id);
    }

    function testFundAfterPayDeadlineReverts() public {
        uint256 id = _create();
        SettleSafeEscrow.Invoice memory inv = escrow.getInvoice(id);
        vm.warp(inv.payDeadline + 1);
        vm.prank(BUYER);
        token.approve(address(escrow), AMOUNT);
        vm.prank(BUYER);
        vm.expectRevert();
        escrow.fundInvoice(id);
    }

    function testFundTwiceReverts() public {
        uint256 id = _createAndFund();
        vm.prank(BUYER);
        token.approve(address(escrow), AMOUNT);
        vm.prank(BUYER);
        vm.expectRevert();
        escrow.fundInvoice(id);
    }

    function testStrangerCannotRelease() public {
        uint256 id = _createFundDeliver();
        vm.prank(STRANGER);
        vm.expectRevert();
        escrow.release(id);
    }

    function testSellerCannotRelease() public {
        uint256 id = _createFundDeliver();
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.release(id);
    }

    function testBuyerCannotMarkDelivered() public {
        uint256 id = _createAndFund();
        vm.prank(BUYER);
        vm.expectRevert();
        escrow.markDelivered(id);
    }

    function testClaimBeforeReviewEndsReverts() public {
        uint256 id = _createFundDeliver();
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.claimAfterReview(id);
    }

    function testRefundBeforeDeliveryDeadlineReverts() public {
        uint256 id = _createAndFund();
        vm.prank(BUYER);
        vm.expectRevert();
        escrow.refundAfterDeadline(id);
    }

    function testDeliverAfterDeadlineReverts() public {
        uint256 id = _createAndFund();
        SettleSafeEscrow.Invoice memory inv = escrow.getInvoice(id);
        vm.warp(inv.deliverDeadline + 1);
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.markDelivered(id);
    }

    function testNonArbiterCannotResolveDispute() public {
        uint256 id = _createFundDeliver();
        vm.prank(BUYER);
        escrow.raiseDispute(id);
        vm.prank(BUYER);
        vm.expectRevert();
        escrow.resolveDispute(id, true);
    }

    function testStrangerCannotRaiseDispute() public {
        uint256 id = _createAndFund();
        vm.prank(STRANGER);
        vm.expectRevert();
        escrow.raiseDispute(id);
    }

    function testDisputeFreezesRelease() public {
        uint256 id = _createFundDeliver();
        vm.prank(SELLER);
        escrow.raiseDispute(id);
        vm.prank(BUYER);
        vm.expectRevert();
        escrow.release(id);
    }

    function testCancelFundedInvoiceReverts() public {
        uint256 id = _createAndFund();
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.cancelInvoice(id);
    }

    function testCreateRejectsSelfAsBuyer() public {
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.createInvoice(SELLER, ARBITER, AMOUNT, "x", PAY_WINDOW, DELIVER_WINDOW, REVIEW_WINDOW);
    }

    function testCreateRejectsNonNeutralArbiter() public {
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.createInvoice(BUYER, BUYER, AMOUNT, "x", PAY_WINDOW, DELIVER_WINDOW, REVIEW_WINDOW);
    }

    function testCreateRejectsZeroAmount() public {
        vm.prank(SELLER);
        vm.expectRevert();
        escrow.createInvoice(BUYER, ARBITER, 0, "x", PAY_WINDOW, DELIVER_WINDOW, REVIEW_WINDOW);
    }
}

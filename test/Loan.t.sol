// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Test} from 'forge-std/Test.sol';
import {StableEUR} from '../src/utils/StableEUR.sol';
import {Loan} from '../src/loans/Loan.sol';
import {LoanFactory} from '../src/loans/LoanFactory.sol';

/// @notice Happy-path walkthrough of the PAM share-token Loan, including a
///         mid-loan trade to prove the distribution accumulator is correct.
contract LoanTest is Test {
    StableEUR stableEUR;
    LoanFactory factory;

    address owner = address(this); // lender; receives the shares
    address borrower = makeAddr('borrower');
    address buyer = makeAddr('buyer'); // buys 40% of the shares mid-loan

    uint256 constant PRINCIPAL = 1_000e18; // 1000 EUR -> 1000 shares
    uint256 constant COUPON = 50e18; // per-period coupon
    uint256 constant FINAL = COUPON + PRINCIPAL; // PAM: last period repays principal
    uint256 constant TOTAL_REPAID = COUPON + COUPON + FINAL; // 1150
    bytes32 constant TERMS = keccak256('terms-doc');

    uint64 constant P0 = 1751328000; // arbitrary due dates (informational)
    uint64 constant P1 = 1767225600;
    uint64 constant P2 = 1782950400;

    Loan loan;

    function setUp() public {
        stableEUR = new StableEUR(owner);
        factory = new LoanFactory();

        stableEUR.mint(borrower, TOTAL_REPAID); // borrower's repayment money

        Loan.Period[] memory periods = new Loan.Period[](3);
        periods[0] = Loan.Period(P0, COUPON, false);
        periods[1] = Loan.Period(P1, COUPON, false);
        periods[2] = Loan.Period(P2, FINAL, false);

        address[] memory investors = new address[](1);
        investors[0] = owner;
        uint256[] memory investorShares = new uint256[](1);
        investorShares[0] = PRINCIPAL;

        (, address addr) = factory.createLoan(
            address(stableEUR),
            borrower,
            PRINCIPAL,
            TERMS,
            365 days,
            periods,
            investors,
            investorShares,
            'Loan 0',
            'LOAN-0'
        );
        loan = Loan(addr);
    }

    function _repay(uint256 periodId, uint256 amount) internal {
        vm.startPrank(borrower);
        stableEUR.approve(address(loan), amount);
        loan.repay(periodId);
        vm.stopPrank();
    }

    function test_happyPath_trade_repay_claim_redeem() public {
        // --- Phase 1: shares already minted to the owner in the constructor ---
        assertEq(loan.balanceOf(owner), PRINCIPAL, 'owner minted all shares');
        assertEq(loan.totalSupply(), PRINCIPAL, 'supply == principal');
        assertEq(uint256(loan.getState()), uint256(Loan.State.ACTIVE), 'starts ACTIVE');

        // --- Phase 4a: first coupon, owner holds 100% --------------------
        _repay(0, COUPON);
        assertEq(loan.claimable(owner), COUPON, 'owner accrues full first coupon');

        // --- Phase 3: trade 40% of the shares to a buyer -----------------
        loan.transfer(buyer, 400e18);
        assertEq(loan.balanceOf(owner), 600e18);
        assertEq(loan.balanceOf(buyer), 400e18);
        // Owner keeps the coupon that accrued *before* the sale; buyer gets nothing yet.
        assertEq(loan.claimable(owner), COUPON, 'seller keeps pre-sale coupon');
        assertEq(loan.claimable(buyer), 0, 'buyer earns nothing pre-purchase');

        // --- Phase 4b: second coupon, now split 60/40 --------------------
        _repay(1, COUPON);
        assertEq(loan.claimable(owner), COUPON + 30e18, 'owner: coupon0 + 60% of coupon1');
        assertEq(loan.claimable(buyer), 20e18, 'buyer: 40% of coupon1');

        // --- Phase 5: owner claims mid-loan (no burn, not yet matured) ----
        loan.claim();
        assertEq(stableEUR.balanceOf(owner), COUPON + 30e18, 'owner withdrew 80');
        assertEq(loan.balanceOf(owner), 600e18, 'shares intact before maturity');
        assertFalse(loan.isFullyRepaid());

        // --- Phase 4c + 6: final period repays principal, then redeem -----
        _repay(2, FINAL);
        assertTrue(loan.isFullyRepaid());
        assertEq(loan.claimable(owner), 630e18, 'owner: 60% of 1050');
        assertEq(loan.claimable(buyer), 20e18 + 420e18, 'buyer: coupon1 share + 40% of 1050');

        uint256 ownerBefore = stableEUR.balanceOf(owner);
        loan.claim();
        assertEq(stableEUR.balanceOf(owner) - ownerBefore, 630e18, 'owner final claim');
        assertEq(loan.balanceOf(owner), 0, 'owner shares burned at maturity');
        assertEq(uint256(loan.getState()), uint256(Loan.State.REDEEMED), 'state flips to REDEEMED on first redemption');

        vm.prank(buyer);
        loan.claim();
        assertEq(stableEUR.balanceOf(buyer), 440e18, 'buyer total = 20 + 420');
        assertEq(loan.balanceOf(buyer), 0, 'buyer shares burned at maturity');

        // --- Conservation: every EUR the borrower paid was distributed ----
        assertEq(loan.totalSupply(), 0, 'all shares redeemed');
        assertEq(stableEUR.balanceOf(address(loan)), 0, 'contract fully drained');
    }
}

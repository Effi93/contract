// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from 'forge-std/Script.sol';
import {console} from 'forge-std/console.sol';
import {StableEUR} from '../src/utils/StableEUR.sol';
import {LoanFactory} from '../src/loans/LoanFactory.sol';
import {Loan} from '../src/loans/Loan.sol';

/// @notice Local-anvil deployment: StableEUR, LoanFactory, and one sample Fixed
///         loan with a two-period act/365 schedule
/// @dev Run with: forge script script/HalfTimeShowScript.s.sol --rpc-url <anvil> --broadcast
contract DeployScript is Script {
    // private keys loaded from .env (HALFTIME_PK_*) — anvil local test only

    // loan periods
    uint64 constant P0_START = 1780272000; // 2026_06_01
    uint64 constant P0_END = 1790726400; // 2026_09_30
    uint64 constant P1_END = 1798761600; // 2027_01_01

    function run() public {
        uint256 PK_ORIGINATOR = vm.envUint('HALFTIME_PK_ORIGINATOR'); // addr: 0xC0D224670f2fe98ba908E5B8a5fce4A95EeB3D8a
        uint256 PK_BORROWER = vm.envUint('HALFTIME_PK_BORROWER'); // addr: 0x9312612fdE25C18dF183b8f358C621bF5B3003D9
        uint256 PK_INVESTOR_1 = vm.envUint('HALFTIME_PK_INVESTOR_1'); // addr: 0x29Fa7800b0292fC804b12Ba75BeE4652f03732C9

        address originator = vm.addr(PK_ORIGINATOR);
        address borrower = vm.addr(PK_BORROWER);
        address investor1 = vm.addr(PK_INVESTOR_1);

        // loan params
        uint256 principalAmount = 1_000_000e18;

        console.log('Originator :', originator);
        console.log('Borrower :', borrower);
        console.log('Investor1:', investor1);
        console.log('Principal:', principalAmount);

        // PHASE 1: Setup Loan
        vm.startBroadcast(PK_ORIGINATOR);

        // deploy stableEUR + mint funds
        StableEUR stableEUR = new StableEUR(originator);
        stableEUR.mint(investor1, 1_000_000e18);
        stableEUR.mint(borrower, 500_000e18); // borrower needs fund to repay interest

        // deploy loan
        LoanFactory factory = new LoanFactory();

        Loan.Period[] memory periods = new Loan.Period[](2);
        periods[0] = Loan.Period(P0_START, P0_END, P0_END, 0, 0, 0, 0, false);
        periods[1] = Loan.Period(P0_END, P1_END, P1_END, 0, 0, 0, 0, false);

        (uint256 loanId, address loanAddress) = factory.createLoan(
            address(stableEUR),
            borrower, // borrower (demo)
            Loan.CouponType.Fixed,
            principalAmount,
            keccak256('sample-terms'),
            200, // swap
            50, // liquidity
            150, // margin
            0, // spread (unused for Fixed)
            periods
        );

        vm.stopBroadcast();

        Loan loan = Loan(loanAddress);

        console.log('\n--- PHASE 1: Setup Loan ---');
        console.log('StableEUR  :', address(stableEUR));
        console.log('LoanFactory:', address(factory));
        console.log('Loan id    :', loanId);
        console.log('Loan addr  :', loanAddress);
        console.log('Investor balance:', stableEUR.balanceOf(investor1));
        console.log('Borrower balance:', stableEUR.balanceOf(borrower));
        console.log('Loan state:', uint256(loan.state()));

        // PHASE 2: Funding
        vm.startBroadcast(PK_INVESTOR_1);

        // approve + fund
        stableEUR.approve(loanAddress, principalAmount);
        loan.fund(principalAmount, bytes32(0));

        vm.stopBroadcast();

        console.log('\n--- Phase 2: Funding ---');
        console.log('Total funded:', loan.totalFunded());
        console.log('Investor commitment:', loan.commitments(investor1));
        console.log('Loan token balance:', stableEUR.balanceOf(loanAddress));
        console.log('Investor balance:', stableEUR.balanceOf(investor1));
        console.log('Loan state:', uint256(loan.state()));

        // PHASE 3: Payment to borrower
        vm.startBroadcast(PK_BORROWER);
        loan.drawdown(principalAmount, bytes32(0));
        vm.stopBroadcast();

        console.log('\n--- Phase 3: Drawdown ---');
        console.log('Outstanding principal:', loan.outstandingPrincipal());
        console.log('Loan token balance:', stableEUR.balanceOf(loanAddress));
        console.log('Borrower balance:', stableEUR.balanceOf(borrower));
        console.log('Loan state:', uint256(loan.state()));

        // PHASE 4: skipped rate fixing for fixed loan

        // PHASE 5: Repayment (approve + repay)
        uint256 repaymentAmountPeriod0 = loan.getPaymentAmount(0);
        uint256 repaymentAmountPeriod1 = loan.getPaymentAmount(1);

        console.log('\n--- Phase 5: Repayment ---');
        console.log('Payment amount P0:', repaymentAmountPeriod0);
        console.log('Payment amount P1:', repaymentAmountPeriod1);

        vm.startBroadcast(PK_BORROWER);
        stableEUR.approve(loanAddress, repaymentAmountPeriod0);
        // loan.repay(0, bytes32(0));
        vm.stopBroadcast();

        // console.log('Open amount P0:', loan.openAmount(0));
        // console.log('Claimable investor P0:', loan.claimableAmount(investor1, 0));
        // console.log('Loan token balance:', stableEUR.balanceOf(loanAddress));
        // console.log('Borrower balance:', stableEUR.balanceOf(borrower));

        // // PHASE 6: Claim
        // vm.startBroadcast(PK_INVESTOR_1);
        // loan.claim(0, bytes32(0));
        // vm.stopBroadcast();

        // console.log('\n--- Phase 6: Claim/Distribution ---');
        // console.log('Investor balance:', stableEUR.balanceOf(investor1));
        // console.log('Loan token balance:', stableEUR.balanceOf(loanAddress));
    }
}
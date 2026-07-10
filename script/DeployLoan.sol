// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from 'forge-std/Script.sol';
import {console} from 'forge-std/console.sol';
import {StableEUR} from '../src/utils/StableEUR.sol';
import {LoanFactory} from '../src/loans/LoanFactory.sol';
import {Loan} from '../src/loans/Loan.sol';

/// @notice Local-anvil deployment: StableEUR, LoanFactory, and one sample PAM
///         (fixed-rate, Principal-At-Maturity) loan with a two-period
///         act/365 schedule (2025-01-01 .. 2026-01-01). The Loan is itself the
///         ERC20 share token; amounts below are pre-computed off-chain at a
///         flat 4% p.a. rate, so the contract does no interest math on-chain.
/// @dev Run with: forge script script/Deploy.s.sol --rpc-url <anvil> --broadcast
contract DeployScript is Script {
    // 2025-01-01 .. 2025-07-01 (181d) .. 2026-01-01 (184d), all UTC midnight.
    uint64 constant P0_END = 1751328000;
    uint64 constant P1_END = 1767225600;

    uint256 constant PRINCIPAL = 1_000_000e18;
    // act/365 Fixed, 4% p.a.: principal * 400bps * days / (10_000 * 365).
    uint256 constant COUPON_0 = 19835616438356164383561; // 4% * 181/365
    uint256 constant COUPON_1 = 20164383561643835616438; // 4% * 184/365

    function run() public {
        uint256 originatorPrivateKey = vm.envUint('PRIVATE_KEY');
        address originator = vm.addr(originatorPrivateKey);

        vm.startBroadcast(originatorPrivateKey);

        StableEUR stableEUR = new StableEUR(originator);
        LoanFactory factory = new LoanFactory();

        Loan.Period[] memory periods = new Loan.Period[](2);
        periods[0] = Loan.Period(P0_END, COUPON_0, false);
        periods[1] = Loan.Period(P1_END, COUPON_1 + PRINCIPAL, false); // PAM: principal at maturity

        address[] memory investors = new address[](1);
        investors[0] = originator; // demo: single investor takes the whole principal
        uint256[] memory investorShares = new uint256[](1);
        investorShares[0] = PRINCIPAL;

        (uint256 loanId, address loanAddress) = factory.createLoan(
            address(stableEUR),
            originator, // borrower (demo)
            PRINCIPAL,
            keccak256('sample-terms'),
            365 days,
            periods,
            investors,
            investorShares,
            'Loan 0',
            'LOAN-0'
        );

        vm.stopBroadcast();

        console.log('StableEUR  :', address(stableEUR));
        console.log('LoanFactory:', address(factory));
        console.log('Loan id    :', loanId);
        console.log('Loan addr  :', loanAddress);
    }
}

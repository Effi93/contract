// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from 'forge-std/Script.sol';
import {console} from 'forge-std/console.sol';
import {StableEUR} from '../src/utils/StableEUR.sol';
import {LoanFactory} from '../src/loans/LoanFactory.sol';
import {Loan} from '../src/loans/Loan.sol';

/// @notice Indexer seed: one loan per lifecycle state.
///
///  #0  ACTIVE-FRESH  — 3 investors (300k / 150k / 50k split), no repayments
///  #1  ACTIVE-MIDWAY — P0 repaid + investor1 claimed; P1+P2 pending
///  #2  REDEEMED      — all 3 periods repaid + investor2 claimed; shares burned
///  #3  DEFAULT       — defaultTimestamp elapsed (defaultAfter=1s), no repayments
///
/// HALFTIME_PK_DEPLOYER == HALFTIME_PK_ORIGINATOR (same key).
/// vm.deal funds the deployer address on Anvil before the first broadcast.
///
/// Run on local Anvil:
///   cp .env.example .env   # fill in HALFTIME_PK_DEPLOYER
///   source .env
///   anvil &
///   forge script script/PartialRepayDemo.s.sol:PartialRepayDemoScript \
///     --rpc-url http://127.0.0.1:8545 --broadcast -vvv
contract PartialRepayDemoScript is Script {
    // PAM schedule (4 % p.a., act/365-fixed, 500 k principal):
    //   P0: ~91 d → 5 000 EUR coupon
    //   P1: ~92 d → 5 000 EUR coupon
    //   P2: ~90 d → 5 000 EUR coupon + 500 000 EUR principal bullet = 505 000 EUR
    uint64 constant P0_DATE = 1759276800; // 2026-10-01 UTC
    uint64 constant P1_DATE = 1767225600; // 2027-01-01 UTC
    uint64 constant P2_DATE = 1775001600; // 2027-04-01 UTC

    uint256 constant P0_AMT = 5_000e18;
    uint256 constant P1_AMT = 5_000e18;
    uint256 constant P2_AMT = 505_000e18;

    uint256 constant PRINCIPAL = 500_000e18;

    function run() public {
        uint256 PK_DEPLOYER = vm.envUint('HALFTIME_PK_DEPLOYER');
        uint256 PK_BORROWER = vm.envUint('HALFTIME_PK_BORROWER');
        uint256 PK_INVESTOR_1 = vm.envUint('HALFTIME_PK_INVESTOR_1');
        uint256 PK_INVESTOR_2 = vm.envUint('HALFTIME_PK_INVESTOR_2');
        uint256 PK_INVESTOR_3 = vm.envUint('HALFTIME_PK_INVESTOR_3');

        address deployer = vm.addr(PK_DEPLOYER);
        address borrower = vm.addr(PK_BORROWER);
        address investor1 = vm.addr(PK_INVESTOR_1);
        address investor2 = vm.addr(PK_INVESTOR_2);
        address investor3 = vm.addr(PK_INVESTOR_3);

        console.log('=== PartialRepayDemoScript ===');
        console.log('Deployer/Originator:', deployer);
        console.log('Borrower           :', borrower);
        console.log('Investor1          :', investor1);
        console.log('Investor2          :', investor2);
        console.log('Investor3          :', investor3);

        // Fund the deployer on Anvil (no-op on a live network if already funded).
        vm.deal(deployer, 100 ether);

        // =====================================================================
        // INFRASTRUCTURE
        // =====================================================================
        vm.startBroadcast(PK_DEPLOYER);
        StableEUR sEUR = new StableEUR(deployer);
        LoanFactory factory = new LoanFactory();
        // Borrower needs sEUR to repay: P0 for Loan #1 and all three periods for Loan #2.
        sEUR.mint(borrower, P0_AMT + P0_AMT + P1_AMT + P2_AMT); // 5k + 515k = 520k
        vm.stopBroadcast();

        console.log('\n--- Infrastructure ---');
        console.log('StableEUR :', address(sEUR));
        console.log('Factory   :', address(factory));

        // =====================================================================
        // LOAN #0: ACTIVE-FRESH — 3 investors, no repayments
        // =====================================================================
        address a0;
        {
            address[] memory inv = _threeInvestors(investor1, investor2, investor3);
            uint256[] memory sh = _split300_150_50();

            vm.startBroadcast(PK_DEPLOYER);
            (, a0) = factory.createLoan(
                address(sEUR),
                borrower,
                PRINCIPAL,
                keccak256('terms-0-active-fresh'),
                uint64(365 days),
                _schedule(),
                inv,
                sh,
                'CredX Loan 0',
                'CXL0'
            );
            vm.stopBroadcast();
        }

        console.log('\n--- Loan #0: ACTIVE-FRESH ---');
        console.log('addr     :', a0);
        console.log('state    :', uint256(Loan(a0).getState())); // 0 = ACTIVE
        console.log('settled  :', Loan(a0).settledCount(), '/', Loan(a0).periodCount());
        console.log('inv1 bal :', Loan(a0).balanceOf(investor1)); // 300_000e18
        console.log('inv2 bal :', Loan(a0).balanceOf(investor2)); // 150_000e18
        console.log('inv3 bal :', Loan(a0).balanceOf(investor3)); //  50_000e18

        // =====================================================================
        // LOAN #1: ACTIVE-MIDWAY — P0 repaid, investor1 claimed; P1+P2 open
        // =====================================================================
        address a1;
        {
            address[] memory inv = _oneInvestor(investor1);
            uint256[] memory sh = _fullPrincipal();

            vm.startBroadcast(PK_DEPLOYER);
            (, a1) = factory.createLoan(
                address(sEUR),
                borrower,
                PRINCIPAL,
                keccak256('terms-1-active-midway'),
                uint64(365 days),
                _schedule(),
                inv,
                sh,
                'CredX Loan 1',
                'CXL1'
            );
            vm.stopBroadcast();

            vm.startBroadcast(PK_BORROWER);
            sEUR.approve(a1, P0_AMT);
            Loan(a1).repay(0);
            vm.stopBroadcast();

            vm.startBroadcast(PK_INVESTOR_1);
            Loan(a1).claim();
            vm.stopBroadcast();
        }

        console.log('\n--- Loan #1: ACTIVE-MIDWAY ---');
        console.log('addr            :', a1);
        console.log('state           :', uint256(Loan(a1).getState())); // 0 = ACTIVE
        console.log('settled         :', Loan(a1).settledCount(), '/', Loan(a1).periodCount());
        console.log('claimable(inv1) :', Loan(a1).claimable(investor1)); // 0 after claim

        // =====================================================================
        // LOAN #2: REDEEMED — all 3 periods repaid, investor2 claimed + redeemed
        // =====================================================================
        address a2;
        {
            address[] memory inv = _oneInvestor(investor2);
            uint256[] memory sh = _fullPrincipal();

            vm.startBroadcast(PK_DEPLOYER);
            (, a2) = factory.createLoan(
                address(sEUR),
                borrower,
                PRINCIPAL,
                keccak256('terms-2-redeemed'),
                uint64(365 days),
                _schedule(),
                inv,
                sh,
                'CredX Loan 2',
                'CXL2'
            );
            vm.stopBroadcast();

            vm.startBroadcast(PK_BORROWER);
            sEUR.approve(a2, P0_AMT + P1_AMT + P2_AMT);
            Loan(a2).repay(0);
            Loan(a2).repay(1);
            Loan(a2).repay(2);
            vm.stopBroadcast();

            // claim() after isFullyRepaid() burns shares and flips state to REDEEMED
            vm.startBroadcast(PK_INVESTOR_2);
            Loan(a2).claim();
            vm.stopBroadcast();
        }

        console.log('\n--- Loan #2: REDEEMED ---');
        console.log('addr        :', a2);
        console.log('state       :', uint256(Loan(a2).getState())); // 1 = REDEEMED
        console.log('settled     :', Loan(a2).settledCount(), '/', Loan(a2).periodCount());
        console.log('totalSupply :', Loan(a2).totalSupply()); // 0 (shares burned)

        // =====================================================================
        // LOAN #3: DEFAULT — defaultAfter=1s, no repayments
        // =====================================================================
        // defaultTimestamp = block.timestamp + 1; from the very next block,
        // getState() lazily returns DEFAULT without any on-chain transition tx.
        address a3;
        {
            address[] memory inv = _oneInvestor(investor3);
            uint256[] memory sh = _fullPrincipal();

            vm.startBroadcast(PK_DEPLOYER);
            (, a3) = factory.createLoan(
                address(sEUR),
                borrower,
                PRINCIPAL,
                keccak256('terms-3-default'),
                uint64(1), // 1 second → DEFAULT from next block onward
                _schedule(),
                inv,
                sh,
                'CredX Loan 3',
                'CXL3'
            );
            vm.stopBroadcast();
        }

        console.log('\n--- Loan #3: DEFAULT ---');
        console.log('addr             :', a3);
        console.log('defaultTimestamp :', Loan(a3).defaultTimestamp());
        console.log('state (lazy)     :', uint256(Loan(a3).getState())); // 2 = DEFAULT after next block

        // =====================================================================
        // SUMMARY — copy these into the indexer .env
        // =====================================================================
        console.log('\n========== DEPLOYMENT SUMMARY ==========');
        console.log('StableEUR              :', address(sEUR));
        console.log('LoanFactory            :', address(factory));
        console.log('Loan #0  ACTIVE-FRESH  :', a0);
        console.log('Loan #1  ACTIVE-MIDWAY :', a1);
        console.log('Loan #2  REDEEMED      :', a2);
        console.log('Loan #3  DEFAULT       :', a3);
        console.log('=========================================');
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    function _schedule() internal pure returns (Loan.Period[] memory p) {
        p = new Loan.Period[](3);
        p[0] = Loan.Period(P0_DATE, P0_AMT, false);
        p[1] = Loan.Period(P1_DATE, P1_AMT, false);
        p[2] = Loan.Period(P2_DATE, P2_AMT, false);
    }

    function _oneInvestor(address inv) internal pure returns (address[] memory a) {
        a = new address[](1);
        a[0] = inv;
    }

    function _threeInvestors(address inv1, address inv2, address inv3) internal pure returns (address[] memory a) {
        a = new address[](3);
        a[0] = inv1;
        a[1] = inv2;
        a[2] = inv3;
    }

    function _fullPrincipal() internal pure returns (uint256[] memory s) {
        s = new uint256[](1);
        s[0] = PRINCIPAL;
    }

    function _split300_150_50() internal pure returns (uint256[] memory s) {
        s = new uint256[](3);
        s[0] = 300_000e18;
        s[1] = 150_000e18;
        s[2] = 50_000e18;
    }
}

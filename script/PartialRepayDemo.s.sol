// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from 'forge-std/Script.sol';
import {console} from 'forge-std/console.sol';
import {StableEUR} from '../src/utils/StableEUR.sol';
import {LoanFactory} from '../src/loans/LoanFactory.sol';
import {Loan} from '../src/loans/Loan.sol';

/// @notice Indexer seed: one loan per lifecycle state, plus edge-case Active variants.
///
///  #0  FUNDING       Fixed  - partially funded (100k/500k), no drawdown
///  #1  ACTIVE-FRESH  Fixed  - drawn, period 0 current, no repayments
///  #2  ACTIVE-P0     Fixed  - drawn, period 0 current, 1/3 of P0 repaid
///                             (includes overpayment-guard check)
///  #3  ACTIVE-LAST   Fixed  - drawn, P0+P1 fully repaid, now in last period
///  #4  ACTIVE-VAR    Variable-drawn, P0 rate fixed at 350 bps, no repayments
///  #5  REPAID        Fixed  - all 3 periods fully repaid, loan closed
///
/// Run:
///   source .env
///   anvil &
///   forge script script/PartialRepayDemoScript.s.sol \
///     --rpc-url http://127.0.0.1:8545 --broadcast
contract PartialRepayDemoScript is Script {
    // -------------------------------------------------------------------------
    // Period timestamps (all UTC midnight = multiple of 86400)
    //
    // Today: 2026-06-18 ~ 1781740800
    //
    // CUR_*  : period 0 is active today (2026-06-01 .. 2026-09-30)
    // LST_*  : period 2 (last) is active today (2026-04-01 .. 2026-07-01)
    // FUT_*  : all periods in the future (used for Funding loan)
    // OLD_*  : all periods ended before today (used for Repaid loan)
    // -------------------------------------------------------------------------

    // Current-period loans (P0 active)
    uint64 constant CUR_P0_S = 1780272000; // 2026-06-01
    uint64 constant CUR_P0_E = 1790726400; // 2026-09-30
    uint64 constant CUR_P1_E = 1798761600; // 2027-01-01
    uint64 constant CUR_P2_E = 1806537600; // 2027-04-01

    // Last-period loans (P2 active today)
    uint64 constant LST_P0_S = 1759276800; // 2025-10-01
    uint64 constant LST_P0_E = 1767225600; // 2026-01-01
    uint64 constant LST_P1_E = 1775001600; // 2026-04-01
    uint64 constant LST_P2_E = 1782864000; // 2026-07-01

    // Future-only periods (Funding loan - P0 not yet started)
    uint64 constant FUT_P0_S = 1782864000; // 2026-07-01
    uint64 constant FUT_P0_E = 1790812800; // 2026-10-01
    uint64 constant FUT_P1_E = 1798761600; // 2027-01-01
    uint64 constant FUT_P2_E = 1806537600; // 2027-04-01

    // Past-only periods (Repaid loan - all periods closed)
    uint64 constant OLD_P0_S = 1751328000; // 2025-07-01
    uint64 constant OLD_P0_E = 1759276800; // 2025-10-01
    uint64 constant OLD_P1_E = 1767225600; // 2026-01-01
    uint64 constant OLD_P2_E = 1775001600; // 2026-04-01

    uint256 constant PRINCIPAL = 500_000e18;
    uint256 constant PARTIAL_FUND = 100_000e18;

    // Rate components (all fixed loans): swap 200 + liquidity 50 + margin 150 = 400 bps
    uint32 constant SWAP = 200;
    uint32 constant LIQ = 50;
    uint32 constant MARG = 150;

    function run() public {
        uint256 PK_ORIGINATOR = vm.envUint('HALFTIME_PK_ORIGINATOR');
        uint256 PK_BORROWER = vm.envUint('HALFTIME_PK_BORROWER');
        uint256 PK_INVESTOR_1 = vm.envUint('HALFTIME_PK_INVESTOR_1');

        address originator = vm.addr(PK_ORIGINATOR);
        address borrower = vm.addr(PK_BORROWER);
        address investor1 = vm.addr(PK_INVESTOR_1);

        console.log('=== PartialRepayDemoScript ===');
        console.log('Originator :', originator);
        console.log('Borrower :', borrower);
        console.log('Investor1:', investor1);

        // =====================================================================
        // INFRASTRUCTURE
        // =====================================================================
        vm.startBroadcast(PK_ORIGINATOR);

        StableEUR stableEUR = new StableEUR(originator);
        LoanFactory factory = new LoanFactory();

        // investor1: funds 5 loans fully + 1 partially
        stableEUR.mint(investor1, PRINCIPAL * 5 + PARTIAL_FUND);
        // borrower: minted buffer for interest; principal arrives via drawdown
        stableEUR.mint(borrower, 50_000e18);

        vm.stopBroadcast();

        console.log('\n--- Infrastructure ---');
        console.log('StableEUR :', address(stableEUR));
        console.log('Factory   :', address(factory));

        // =====================================================================
        // LOAN #0: FUNDING - future periods, partially funded, no drawdown
        // =====================================================================
        vm.startBroadcast(PK_ORIGINATOR);
        (, address a0) = factory.createLoan(
            address(stableEUR),
            borrower,
            Loan.CouponType.Fixed,
            PRINCIPAL,
            keccak256('terms-0-funding'),
            SWAP,
            LIQ,
            MARG,
            0,
            _sched(FUT_P0_S, FUT_P0_E, FUT_P1_E, FUT_P2_E)
        );
        vm.stopBroadcast();

        vm.startBroadcast(PK_INVESTOR_1);
        stableEUR.approve(a0, PARTIAL_FUND);
        Loan(a0).fund(PARTIAL_FUND, bytes32(0));
        vm.stopBroadcast();

        console.log('\n--- Loan #0: FUNDING ---');
        console.log('addr  :', a0);
        console.log('funded:', Loan(a0).totalFunded(), '/ principal:', PRINCIPAL);
        console.log('state :', uint256(Loan(a0).state())); // 0 = Funding

        // =====================================================================
        // LOAN #1: ACTIVE FRESH - drawn, period 0 current, no repayments
        // =====================================================================
        vm.startBroadcast(PK_ORIGINATOR);
        (, address a1) = factory.createLoan(
            address(stableEUR),
            borrower,
            Loan.CouponType.Fixed,
            PRINCIPAL,
            keccak256('terms-1-active-fresh'),
            SWAP,
            LIQ,
            MARG,
            0,
            _sched(CUR_P0_S, CUR_P0_E, CUR_P1_E, CUR_P2_E)
        );
        vm.stopBroadcast();

        vm.startBroadcast(PK_INVESTOR_1);
        stableEUR.approve(a1, PRINCIPAL);
        Loan(a1).fund(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        vm.startBroadcast(PK_BORROWER);
        Loan(a1).drawdown(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        console.log('\n--- Loan #1: ACTIVE FRESH (P0, no repayments) ---');
        console.log('addr         :', a1);
        console.log('currentPeriod:', Loan(a1).currentPeriodId()); // 0
        console.log('P0 open      :', Loan(a1).openAmount(0));
        console.log('state        :', uint256(Loan(a1).state())); // 1 = Active

        // =====================================================================
        // LOAN #2: ACTIVE P0 PARTIAL - drawn, 1/3 of P0 repaid
        //          Also demonstrates the ExceedsOpenAmount overpayment guard.
        // =====================================================================
        vm.startBroadcast(PK_ORIGINATOR);
        (, address a2) = factory.createLoan(
            address(stableEUR),
            borrower,
            Loan.CouponType.Fixed,
            PRINCIPAL,
            keccak256('terms-2-active-p0-partial'),
            SWAP,
            LIQ,
            MARG,
            0,
            _sched(CUR_P0_S, CUR_P0_E, CUR_P1_E, CUR_P2_E)
        );
        vm.stopBroadcast();

        vm.startBroadcast(PK_INVESTOR_1);
        stableEUR.approve(a2, PRINCIPAL);
        Loan(a2).fund(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        vm.startBroadcast(PK_BORROWER);
        Loan(a2).drawdown(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        uint256 p0Total = Loan(a2).openAmount(0);
        uint256 p0Part = p0Total / 3;

        // 1/3 repayment (overpayment protection tested via forge test, not broadcast)
        vm.startBroadcast(PK_BORROWER);
        stableEUR.approve(a2, p0Part);
        Loan(a2).repay(0, p0Part, bytes32(0));
        vm.stopBroadcast();

        console.log('\n--- Loan #2: ACTIVE P0 PARTIAL (1/3 repaid) ---');
        console.log('addr         :', a2);
        console.log('currentPeriod:', Loan(a2).currentPeriodId()); // 0
        console.log('P0 paid      :', p0Part);
        console.log('P0 open      :', Loan(a2).openAmount(0));
        console.log('P0 settled   :', _settled(Loan(a2), 0) ? 1 : 0); // 0 = not yet
        console.log('state        :', uint256(Loan(a2).state())); // 1 = Active

        // =====================================================================
        // LOAN #3: ACTIVE LAST PERIOD - P0+P1 repaid, now in P2 (last)
        // =====================================================================
        vm.startBroadcast(PK_ORIGINATOR);
        (, address a3) = factory.createLoan(
            address(stableEUR),
            borrower,
            Loan.CouponType.Fixed,
            PRINCIPAL,
            keccak256('terms-3-active-last'),
            SWAP,
            LIQ,
            MARG,
            0,
            _sched(LST_P0_S, LST_P0_E, LST_P1_E, LST_P2_E)
        );
        vm.stopBroadcast();

        vm.startBroadcast(PK_INVESTOR_1);
        stableEUR.approve(a3, PRINCIPAL);
        Loan(a3).fund(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        vm.startBroadcast(PK_BORROWER);
        Loan(a3).drawdown(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        uint256 l3p0 = Loan(a3).openAmount(0);
        uint256 l3p1 = Loan(a3).openAmount(1);

        vm.startBroadcast(PK_BORROWER);
        stableEUR.approve(a3, l3p0 + l3p1);
        Loan(a3).repay(0, l3p0, bytes32(0));
        Loan(a3).repay(1, l3p1, bytes32(0));
        vm.stopBroadcast();

        console.log('\n--- Loan #3: ACTIVE LAST PERIOD ---');
        console.log('addr         :', a3);
        console.log('currentPeriod:', Loan(a3).currentPeriodId()); // 2
        console.log('P0 settled   :', _settled(Loan(a3), 0) ? 1 : 0); // 1
        console.log('P1 settled   :', _settled(Loan(a3), 1) ? 1 : 0); // 1
        console.log('P2 open      :', Loan(a3).openAmount(2));
        console.log('state        :', uint256(Loan(a3).state())); // 1 = Active

        // =====================================================================
        // LOAN #4: ACTIVE VARIABLE - variable coupon, drawn, P0 rate set
        // =====================================================================
        vm.startBroadcast(PK_ORIGINATOR);
        (, address a4) = factory.createLoan(
            address(stableEUR),
            borrower,
            Loan.CouponType.Variable,
            PRINCIPAL,
            keccak256('terms-4-active-variable'),
            0,
            0,
            0, // swap/liq/margin unused for Variable
            50, // spreadBps = 50
            _sched(CUR_P0_S, CUR_P0_E, CUR_P1_E, CUR_P2_E)
        );
        vm.stopBroadcast();

        vm.startBroadcast(PK_INVESTOR_1);
        stableEUR.approve(a4, PRINCIPAL);
        Loan(a4).fund(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        vm.startBroadcast(PK_BORROWER);
        Loan(a4).drawdown(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        // Owner fixes P0 rate: 300 bps fixing + 50 bps spread = 350 bps effective
        vm.startBroadcast(PK_ORIGINATOR);
        Loan(a4).setVariableCouponRate(0, 300);
        vm.stopBroadcast();

        console.log('\n--- Loan #4: ACTIVE VARIABLE (P0 rate = 350 bps) ---');
        console.log('addr         :', a4);
        console.log('spreadBps    :', Loan(a4).spreadBps());
        console.log('currentPeriod:', Loan(a4).currentPeriodId()); // 0
        console.log('P0 target    :', Loan(a4).getPaymentAmount(0));
        console.log('P0 open      :', Loan(a4).openAmount(0));
        console.log('state        :', uint256(Loan(a4).state())); // 1 = Active

        // =====================================================================
        // LOAN #5: REPAID - past periods, all 3 periods fully repaid
        // =====================================================================
        vm.startBroadcast(PK_ORIGINATOR);
        (, address a5) = factory.createLoan(
            address(stableEUR),
            borrower,
            Loan.CouponType.Fixed,
            PRINCIPAL,
            keccak256('terms-5-repaid'),
            SWAP,
            LIQ,
            MARG,
            0,
            _sched(OLD_P0_S, OLD_P0_E, OLD_P1_E, OLD_P2_E)
        );
        vm.stopBroadcast();

        vm.startBroadcast(PK_INVESTOR_1);
        stableEUR.approve(a5, PRINCIPAL);
        Loan(a5).fund(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        vm.startBroadcast(PK_BORROWER);
        Loan(a5).drawdown(PRINCIPAL, bytes32(0));
        vm.stopBroadcast();

        uint256 rp0 = Loan(a5).openAmount(0);
        uint256 rp1 = Loan(a5).openAmount(1);
        uint256 rp2 = Loan(a5).openAmount(2); // includes principal bullet

        vm.startBroadcast(PK_BORROWER);
        stableEUR.approve(a5, rp0 + rp1 + rp2);
        Loan(a5).repay(0, rp0, bytes32(0));
        Loan(a5).repay(1, rp1, bytes32(0));
        Loan(a5).repay(2, rp2, bytes32(0));
        vm.stopBroadcast();

        console.log('\n--- Loan #5: REPAID ---');
        console.log('addr       :', a5);
        console.log('P0 settled :', _settled(Loan(a5), 0) ? 1 : 0); // 1
        console.log('P1 settled :', _settled(Loan(a5), 1) ? 1 : 0); // 1
        console.log('P2 settled :', _settled(Loan(a5), 2) ? 1 : 0); // 1
        console.log('state      :', uint256(Loan(a5).state())); // 2 = Repaid

        // =====================================================================
        // SUMMARY - copy these addresses into the indexer .env
        // =====================================================================
        console.log('\n========== DEPLOYMENT SUMMARY ==========');
        console.log('StableEUR      :', address(stableEUR));
        console.log('LoanFactory    :', address(factory));
        console.log('Loan #0 FUNDING      :', a0);
        console.log('Loan #1 ACTIVE-FRESH :', a1);
        console.log('Loan #2 ACTIVE-P0    :', a2);
        console.log('Loan #3 ACTIVE-LAST  :', a3);
        console.log('Loan #4 ACTIVE-VAR   :', a4);
        console.log('Loan #5 REPAID       :', a5);
        console.log('=========================================');
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    function _sched(uint64 p0s, uint64 p0e, uint64 p1e, uint64 p2e) internal pure returns (Loan.Period[] memory p) {
        p = new Loan.Period[](3);
        p[0] = Loan.Period(p0s, p0e, p0e, 0, 0, 0, 0, false);
        p[1] = Loan.Period(p0e, p1e, p1e, 0, 0, 0, 0, false);
        p[2] = Loan.Period(p1e, p2e, p2e, 0, 0, 0, 0, false);
    }

    function _settled(Loan loan, uint256 periodId) internal view returns (bool s) {
        (,,,,,,, s) = loan.periods(periodId);
    }
}
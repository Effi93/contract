// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {ERC20} from '@openzeppelin/contracts/token/ERC20/ERC20.sol';
import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {SafeERC20} from '@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol';
import {Ownable} from '@openzeppelin/contracts/access/Ownable.sol';

/// @title Loan
/// @notice A single fixed-rate ERC20 PAM loan (ACTUS Principal-At-Maturity).
contract Loan is Ownable, ERC20 {
    using SafeERC20 for IERC20;

    /// @notice One entry of the pre-computed PAM schedule.
    /// @dev `amount` is the total EUR due for the period. For the final period
    ///      it already includes the principal (PAM: principal at maturity).
    struct Period {
        uint64 paymentDate; // when the coupon/principal is due (UTC unix ts)
        uint256 amount; // total EUR due for this period (Soll)
        bool settled; // true once the borrower has repaid it
    }

    /// @notice Lifecycle state of the loan.
    enum State {
        ACTIVE,
        REDEEMED,
        DEFAULT
    }

    /// @dev Fixed-point scale for the per-share accumulator (1e18).
    uint256 private constant PRECISION = 1e18;

    /// @notice Stablecoin used for all settlement (mock EUR, 18 decimals).
    IERC20 public immutable stableEUR;
    /// @notice The borrower
    address public immutable borrower;
    /// @notice Loan principal, == total share supply (1 share = 1 EUR).
    uint256 public immutable principal;
    /// @notice Id assigned by factory.
    uint256 public immutable loanId;
    /// @notice Hash of the off-chain ACTUS contract document.
    bytes32 public immutable termsHash;
    /// @notice Timestamp after which the loan is considered defaulted and no
    ///         further repayments are accepted.
    uint64 public immutable defaultTimestamp;

    /// @notice The pre-computed ACTUS repayment schedule.
    Period[] public periods;
    /// @notice Current lifecycle state of the loan (see `getState`).
    State private state;
    /// @notice How many periods have been repaid so far.
    uint256 public settledCount;

    /// @notice Cumulative EUR paid out per share so far, scaled by PRECISION.
    ///         Every repayment raises a running "cash per share" number; each holder
    ///         remembers the value they were last squared up at, so
    ///         what they are owed is simply (balance * (now - lastSeen)).
    uint256 public accPerShare;
    /// @notice Per holder: `accPerShare` value already accounted for on their
    ///         current balance. Owed = balance*acc - debt.
    mapping(address => uint256) public rewardDebt;
    /// @notice Per holder: cash flow already crystallised but not yet withdrawn.
    mapping(address => uint256) public pending;

    /// @notice Emitted on each period repayment by the borrower.
    event RepaymentReceived(uint256 indexed loanId, uint256 indexed periodId, uint256 amount, uint256 accPerShare);
    /// @notice Emitted when a share holder pulls their accumulated cash flow.
    event Claimed(uint256 indexed loanId, address indexed holder, uint256 amount);
    /// @notice Emitted when a holder's shares are burned after the loan is fully repaid.
    event Redeemed(uint256 indexed loanId, address indexed holder, uint256 shares);

    error NotBorrower();
    error InvalidPeriod();
    error AlreadySettled();
    error ZeroPrincipal();
    error EmptySchedule();
    error LoanNotActive();
    error InvestorsSharesLengthMismatch();
    error NoInvestors();
    error SharesNotEqualPrincipal();

    /// @notice Deploy a loan with its pre-computed schedule.
    /// @param _owner Owner of the contract.
    /// @param _loanId Factory-assigned id (0 for standalone).
    /// @param _stableEUR Settlement token.
    /// @param _borrower Sole address allowed to repay.
    /// @param _principal Loan principal (== initial share supply), > 0.
    /// @param _termsHash Hash of the off-chain contract document.
    /// @param _defaultAfter Seconds from deployment after which the loan
    ///        defaults if not fully repaid; no more repayments are accepted.
    /// @param _periods Pre-computed PAM schedule; last amount includes principal.
    /// @param _investors Addresses receiving shares at deployment.
    /// @param _investorShares EUR amount invested per address (1 EUR = 1 share);
    ///        must sum to `_principal` and line up index-for-index with `_investors`.
    /// @param _name ERC20 share-token name.
    /// @param _symbol ERC20 share-token symbol.
    constructor(
        address _owner,
        uint256 _loanId,
        address _stableEUR,
        address _borrower,
        uint256 _principal,
        bytes32 _termsHash,
        uint64 _defaultAfter,
        Period[] memory _periods,
        address[] memory _investors,
        uint256[] memory _investorShares,
        string memory _name,
        string memory _symbol
    ) Ownable(_owner) ERC20(_name, _symbol) {
        if (_principal == 0) revert ZeroPrincipal();
        if (_periods.length == 0) revert EmptySchedule();
        if (_investors.length == 0) revert NoInvestors();
        if (_investors.length != _investorShares.length) revert InvestorsSharesLengthMismatch();

        stableEUR = IERC20(_stableEUR);
        borrower = _borrower;
        principal = _principal;
        loanId = _loanId;
        termsHash = _termsHash;
        defaultTimestamp = uint64(block.timestamp) + _defaultAfter;

        for (uint256 i = 0; i < _periods.length; i++) {
            periods.push(Period({paymentDate: _periods[i].paymentDate, amount: _periods[i].amount, settled: false}));
        }

        state = State.ACTIVE;

        uint256 totalShares = 0;
        for (uint256 i = 0; i < _investors.length; i++) {
            totalShares += _investorShares[i];
            _mint(_investors[i], _investorShares[i]);
        }
        if (totalShares != _principal) revert SharesNotEqualPrincipal();
    }

    /// @notice Borrower repays one period's pre-set amount.
    /// @dev The amount is distributed to all current share holders by bumping
    ///      the `accPerShare` accumulator; holders collect later via `claim()`.
    /// @param periodId Index into the schedule.
    function repay(uint256 periodId) external {
        if (msg.sender != borrower) revert NotBorrower();
        if (getState() != State.ACTIVE) revert LoanNotActive();
        if (periodId >= periods.length) revert InvalidPeriod();

        Period storage p = periods[periodId];
        if (p.settled) revert AlreadySettled();

        p.settled = true;
        settledCount += 1;

        // Spread this period's cash flow across every share in existence.
        accPerShare += (p.amount * PRECISION) / totalSupply();

        stableEUR.safeTransferFrom(borrower, address(this), p.amount);

        emit RepaymentReceived(loanId, periodId, p.amount, accPerShare);
    }

    /// @notice Pull all cash flow the caller has accumulated across all periods.
    /// @dev Once the loan is fully repaid, the caller's shares are burned in the
    ///      same call (redemption): the claim is complete and the token retired.
    function claim() external {
        _bankRewards(msg.sender);
        _resetBaseline(msg.sender);

        uint256 amount = pending[msg.sender];
        pending[msg.sender] = 0;
        if (amount > 0) stableEUR.safeTransfer(msg.sender, amount);
        emit Claimed(loanId, msg.sender, amount);

        // Fully repaid => nothing more will ever accrue; redeem the shares.
        uint256 shares = balanceOf(msg.sender);
        if (isFullyRepaid() && shares > 0) {
            _burn(msg.sender, shares);
            state = State.REDEEMED;
            emit Redeemed(loanId, msg.sender, shares);
        }
    }

    /// @notice Cash flow `account` could withdraw right now.
    function claimable(address account) public view returns (uint256) {
        return pending[account] + _accrued(account);
    }

    /// @notice True once every period has been repaid.
    function isFullyRepaid() public view returns (bool) {
        return settledCount == periods.length;
    }

    /// @notice Current lifecycle state of the loan.
    /// @dev Lazily derives DEFAULT from the clock: once `defaultTimestamp` has
    ///      passed without the loan being fully repaid, the loan reads as
    ///      defaulted even though no transaction has flipped `state` yet.
    function getState() public view returns (State) {
        if (state == State.ACTIVE && block.timestamp > defaultTimestamp) {
            return State.DEFAULT;
        }
        return state;
    }

    /// @notice Number of periods in the schedule.
    function periodCount() external view returns (uint256) {
        return periods.length;
    }

    /// @dev The accumulator hook. On every mint / transfer / burn we first bank
    ///      what each party has accrued at their *old* balance, let the balance
    ///      change, then reset their baseline to the *new* balance. Result: a
    ///      buyer only ever earns from repayments made after they bought.
    function _update(address from, address to, uint256 value) internal override {
        _bankRewards(from);
        _bankRewards(to);
        super._update(from, to, value);
        _resetBaseline(from);
        _resetBaseline(to);
    }

    /// @dev Move everything `account` has accrued since its baseline into `pending`.
    function _bankRewards(address account) private {
        if (account == address(0)) return; // mint/burn
        pending[account] += _accrued(account);
        rewardDebt[account] = _balanceValue(account);
    }

    /// @dev Reset the baseline to the current balance (call after a balance change).
    function _resetBaseline(address account) private {
        if (account == address(0)) return;
        rewardDebt[account] = _balanceValue(account);
    }

    /// @dev Cash flow accrued on the current balance but not yet banked.
    function _accrued(address account) private view returns (uint256) {
        return _balanceValue(account) - rewardDebt[account];
    }

    /// @dev balance * accPerShare, in EUR units.
    function _balanceValue(address account) private view returns (uint256) {
        return (balanceOf(account) * accPerShare) / PRECISION;
    }
}

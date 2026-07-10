// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Loan} from './Loan.sol';

/// @title LoanFactory
/// @notice Deploys Loan contracts and keeps an on-chain registry for the
///         off-chain indexer to discover them.
/// @dev The caller of createLoan becomes the owner (lender/admin) of the Loan.
contract LoanFactory {
    /// @notice All loans ever created, indexed by loanId.
    address[] public loans;

    /// @notice Emitted whenever a new loan is deployed.
    /// @param loanId Sequential id (also the index in `loans`).
    /// @param loanAddress Address of the deployed Loan.
    /// @param termsHash Hash of the off-chain contract document.
    /// @param principal Loan principal.
    event LoanCreated(
        uint256 indexed loanId, address indexed loanAddress, bytes32 indexed termsHash, uint256 principal
    );

    /// @notice Deploy a new PAM loan and register it.
    /// @param stableEUR Settlement token.
    /// @param borrower Sole address allowed to repay.
    /// @param principal Loan principal (== initial share supply), > 0.
    /// @param termsHash Hash of the off-chain contract document.
    /// @param defaultAfter Seconds from deployment after which the loan
    ///        defaults if not fully repaid; no more repayments are accepted.
    /// @param periods Pre-computed PAM schedule; last amount includes principal.
    /// @param investors Addresses receiving shares at deployment.
    /// @param investorShares EUR amount invested per address (1 EUR = 1 share);
    ///        must sum to `principal` and line up index-for-index with `investors`.
    /// @param name ERC20 share-token name.
    /// @param symbol ERC20 share-token symbol.
    /// @return loanId The new loan's id.
    /// @return loanAddress The deployed Loan address.
    function createLoan(
        address stableEUR,
        address borrower,
        uint256 principal,
        bytes32 termsHash,
        uint64 defaultAfter,
        Loan.Period[] memory periods,
        address[] memory investors,
        uint256[] memory investorShares,
        string memory name,
        string memory symbol
    ) external returns (uint256 loanId, address loanAddress) {
        loanId = loans.length;

        Loan loan = new Loan(
            msg.sender,
            loanId,
            stableEUR,
            borrower,
            principal,
            termsHash,
            defaultAfter,
            periods,
            investors,
            investorShares,
            name,
            symbol
        );

        loanAddress = address(loan);
        loans.push(loanAddress);

        emit LoanCreated(loanId, loanAddress, termsHash, principal);
    }

    /// @notice Total number of loans created.
    function loanCount() external view returns (uint256) {
        return loans.length;
    }

    /// @notice Address of a loan by id.
    /// @param loanId The loan's id.
    function getLoan(uint256 loanId) external view returns (address) {
        return loans[loanId];
    }
}

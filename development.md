USE CASE 1: (PAM — Principal at Maturity, fixed rate, happy path)

```mermaid
sequenceDiagram
  autonumber

  participant Admin as Admin / Owner / Lender
  participant Factory as LoanFactory
  participant Loan as Loan ERC20
  participant StableEUR as StableEUR ERC20
  participant Holder as Share Holder<br/>(initial: Admin, nach Trade: Käufer)
  participant Borrower as Borrower
  participant Indexer as Indexer / Accounting<br/>(off-chain)

  Note over Admin,Indexer: Phase 1: Loan Setup + Share Minting<br/>(Auszahlung an Borrower erfolgt off-chain / anderswo)
  Admin->>Factory: createLoan(principal, termsHash, defaultAfter, periods[], name, symbol)
  Factory->>Loan: new Loan(...stableEUR, borrower, principal, termsHash, defaultAfter, periods, name, symbol)
  Loan->>Loan: state = ACTIVE<br/>defaultTimestamp = block.timestamp + defaultAfter<br/>_mint(owner, principal)
  Factory--)Indexer: Event: LoanCreated(loanId, loanAddress, principal)<br/>Event (ERC20): Transfer(0x0, owner, principal)

  Note over Admin,Indexer: Phase 2: Trading (optional, jederzeit)
  Admin->>Loan: transfer(buyer, shareAmount)
  Loan->>Loan: _bankRewards(...)
  Loan->>Loan: super._update(admin, buyer, shareAmount)
  Loan->>Loan: _resetBaseline(...)
  Loan--)Indexer: Event: Transfer(admin, buyer, shareAmount)

  Note over Admin,Indexer: Phase 3: Repayment durch Borrower je Periode<br/>(nur solange getState() == ACTIVE)
  loop for period p in 0..N-1
    Borrower->>Loan: repay(p)
    Loan->>Loan: getState(): ACTIVE, solange block.timestamp <= defaultTimestamp<br/>(sonst revert LoanNotActive)
    Loan->>StableEUR: transferFrom(borrower, loan, amount)
    Loan->>Loan: accPerShare += amount × PRECISION / totalSupply()
    Loan--)Indexer: Event: RepaymentReceived(loanId, p, amount, accPerShare)
  end

  Note over Admin,Indexer: Phase 4: Claim durch Share Holder<br/>(jederzeit, periodenübergreifend)
  Holder->>Loan: claim()
  Loan->>Loan: _bankRewards(holder): pending += balance × accPerShare − rewardDebt<br/>_resetBaseline(holder): rewardDebt = balance × accPerShare
  Loan->>StableEUR: transfer(holder, pending[holder])
  Loan--)Indexer: Event: Claimed(loanId, holder, amount)
  alt isFullyRepaid()
    Loan->>Loan: _burn(holder, balanceOf(holder))<br/>totalSupply verringert sich<br/>state = REDEEMED
    Loan--)Indexer: Event: Redeemed(loanId, holder, shares)
  end

  Note over Admin,Indexer: Alternativ: kein vollständiger Repay bis defaultTimestamp
  Borrower--xLoan: keine weitere repay(p) möglich
  Note over Loan: getState() liefert ab jetzt DEFAULT<br/>(lazily, ohne extra Transaktion)
```
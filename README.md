# CredX Contracts

Solidity smart contracts built with [Foundry](https://book.getfoundry.sh/).

## Architecture summary

This is a happy-path MVP that puts syndicated real-estate loans on-chain. We use
**Use Case 1 — on-chain settlement**: a `StableEUR` (mock EUR, 18 decimals)
transfer _is_ the payment.

Contracts:

| Contract                | Role                                                                                                             |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `utils/StableEUR.sol`   | Owner-mintable/burnable mock ERC20 used for all settlement.                                                      |
| `loans/Loan.sol`        | One loan, multiple investors, period-based schedule. Single contract with `enum CouponType { Fixed, Variable }`. |
| `loans/LoanFactory.sol` | Deploys loans, keeps a registry array, emits `LoanCreated`.                                                      |

Lifecycle: `Created -> Funding -> Active -> Repaid`. A deployed `Loan` starts in
`Funding` (`Created` is the conceptual pre-deploy moment). Flow mirrors the
sequence diagram in [development.md](development.md):
`fund` (investors, pro-rata) -> `drawdown` (borrower) -> [`setVariableCouponRate`] ->
`repay` (borrower, per period) -> `claim` (investors, pro-rata).

The contracts are designed for an **off-chain indexer**: every state change emits
a rich event, and live monitoring (`accruedInterest`, `getPaymentAmount`,
`openAmount`, `claimableAmount`, `outstandingPrincipal`, `currentPeriodId`) is
gasless via `view` functions.

### Rate decomposition

`swapRateBps + liquidityCostBps + netMarginBps = allInRateBps`.

- **Fixed**: `allInRateBps` applies to every period; all `targetAmount`s and
  `FixedRateSet` events are computed in the constructor.
- **Variable**: the per-period fixing sets the full rate via
  `setVariableCouponRate(periodId, rateBps)`, where the effective rate is
  `rateBps + spreadBps`.

### Schedule & interest convention

Period boundaries are computed **off-chain** (TARGET calendar etc.) and passed to
the constructor as an array of `Period { startDate, endDate, paymentDate, rateBps,
targetAmount, paidAmount, settled }`. The constructor validates the schedule is
contiguous and strictly increasing with `paymentDate >= endDate`. All dates are
unix timestamps normalized to **UTC midnight**; day counting is always in whole
days: `(b - a) / 1 days`.

Interest convention is **act/365 Fixed**, integer math in bps, **floor** rounding:

```
interest(period) = outstandingPrincipal * rateBps * daysInPeriod / (10_000 * 365)
```

> **Rounding note for the client:** interest is floored and computed **per
> period** (not cumulatively). This is deterministic on-chain but **must later be
> reconciled with the client's SAP rounding** before it can be treated as the
> book of record. Sub-unit (`< 1 wei`) remainders are dropped.

Floor rounding also produces **claim dust**: the sum of investors' floored
pro-rata shares can be a few wei less than the amount received. By design this
dust stays in the `Loan` contract.

### Happy-path assumptions

This MVP is intentionally "Schönwetter" (fair-weather). It assumes:

- **Full drawdown** of the entire principal at the first period's start.
- **No intra-period principal changes** and **no prepayment**.
- **Interest-only coupons** every period; principal is a single **bullet**
  repayment in the final period.
- A single fixed **borrower** address (only it may `drawdown` / `repay`).
- A period may be repaid across **multiple partial** `repay(periodId, amount, paymentRef)` calls.
  The period settles once `paidAmount == targetAmount` (Soll-/Ist-Prinzip:
  `openAmount = targetAmount - paidAmount`). Overpayment (`amount > openAmount`)
  is blocked by the `ExceedsOpenAmount` error.

Explicitly **out of scope**: tranches, secondary trading, default interest,
amortization, access-control registry, upgradeability, privacy features.

### How to switch to traceability mode later

A future "pure traceability mode" keeps payments off-chain (SWIFT/SEPA) and uses
the chain only as a record. The design already makes this an **additive** change:

- Every payment-related function and event already carries a `bytes32 paymentRef`
  (set to `bytes32(0)` in token mode). In traceability mode it carries the
  external payment reference — no ABI or event-schema change.
- Add owner/oracle `record*` functions (`recordFunding`, `recordDrawdown`,
  `recordRepayment`, `recordDistribution`) that update the same state and emit the
  same events **without** the ERC20 transfer. The existing `Ownable` owner is the
  admin/oracle. See the second sequence diagram in [development.md](development.md).

## Prerequisites

- [Foundry](https://getfoundry.sh/) — install with `curl -L https://foundry.paradigm.xyz | bash && foundryup`

## Setup

```bash
# Clone the repo using
git submodule update --init --recursive

# Copy env template and fill in values
cp .env.example .env
```

Required values in `.env`:

| Variable            | Description                                  |
| ------------------- | -------------------------------------------- |
| `PRIVATE_KEY`       | Originator wallet private key (no `0x` prefix) |
| `SEPOLIA_RPC_URL`   | RPC endpoint                                 |
| `ETHERSCAN_API_KEY` | For contract verification on Etherscan       |

## Development

```bash
# Compile
forge build

# Run tests (unit + fuzz)
forge test -vvv
```

### Writing tests

- **Unit tests**: name functions `test_*`
- **Fuzz tests**: name functions `testFuzz_*` - foundry injects random inputs automatically
- Fuzz run count is set to `1000` in `foundry.toml` (`[fuzz] runs`)

## Deploy to Sepolia

Load `.env`, then run the script with broadcast and verification:

```bash

source .env

forge script script/HalfTimeShowScript.s.sol:DeployScript \
  --rpc-url sepolia \
  --private-key $PRIVATE_KEY \
  --broadcast \
  --verify \
  -vvvv

source .env

forge script script/Deploy.s.sol:DeployScript \
  --rpc-url sepolia \
  --private-key $PRIVATE_KEY \
  --broadcast \
  --verify \
  -vvvv
```

The `--rpc-url sepolia` resolves via the `[rpc_endpoints]` entry in `foundry.toml`.
`--verify` submits the source to Etherscan automatically using `ETHERSCAN_API_KEY`.

### Dry run (no broadcast)

```bash
source .env
forge script script/Deploy.s.sol:DeployScript --rpc-url sepolia -vvvv
```

For a local **anvil** deployment (StableEUR + LoanFactory + one sample Fixed loan):

```bash
anvil &
forge script script/Deploy.s.sol:DeployScript \
  --rpc-url http://127.0.0.1:8545 \
  --private-key $PRIVATE_KEY \
  --broadcast
```

For the partial-repayment demo (StableEUR + new LoanFactory + P0 in 3 installments + P1 in 2 installments, includes an overpayment guard check):

```bash
anvil &
forge script script/PartialRepayDemoScript.s.sol:PartialRepayDemoScript \
  --rpc-url http://127.0.0.1:8545 \
  --broadcast
```

Required env vars for both anvil scripts: `HALFTIME_PK_ORIGINATOR`, `HALFTIME_PK_BORROWER`, `HALFTIME_PK_INVESTOR_1`.

### Verify an already-deployed contract

```bash
forge verify-contract <DEPLOYED_ADDRESS> src/loans/Loan.sol:Loan --chain sepolia
```

## Useful cast commands

```bash
# Create new keypair
cast wallet new

# show wallet address
cast wallet address --private-key $PRIVATE_KEY

# Read on-chain state (gasless monitoring)
cast call <LOAN_ADDRESS> "outstandingPrincipal()(uint256)" --rpc-url sepolia
cast call <LOAN_ADDRESS> "getPaymentAmount(uint256)(uint256)" 0 --rpc-url sepolia

# Send a transaction (e.g. borrower repays 5000 EUR of period 0, token mode -> paymentRef = 0x0)
cast send <LOAN_ADDRESS> "repay(uint256,uint256,bytes32)" 0 5000000000000000000000 0x0000000000000000000000000000000000000000000000000000000000000000 \
  --private-key $PRIVATE_KEY --rpc-url sepolia

# Decode a tx
cast tx <TX_HASH> --rpc-url sepolia

# Format code
forge fmt
```

# Neue Feratures aus Interview mit eugen

## Zinseszinsberechnung für Alle Arten der Kredite

## Variable Zinsberechnung

- Eurebor (Primär EUR)
- SOFR (Primär USD) - Wunsch von Olaf ohne technische Relevanz - lediglich fachlich

# Dashboard

- Erwarte eingehende nächste Zinszahlungen
  - Max. neuste 2 Kredite...
- Kerdit Aggregation:
  - Überfallige Zinszahlungen aggregiert

# Laufende Kredite

- (Nicht-)Überfallige Zinszahlungen

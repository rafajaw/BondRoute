# BondRoute

[![CI](https://github.com/rafajaw/BondRoute/actions/workflows/test.yml/badge.svg)](https://github.com/rafajaw/BondRoute/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

```
██████╗  ██████╗ ███╗   ██╗██████╗ ██████╗  ██████╗ ██╗   ██╗████████╗███████╗
██╔══██╗██╔═══██╗████╗  ██║██╔══██╗██╔══██╗██╔═══██╗██║   ██║╚══██╔══╝██╔════╝
██████╔╝██║   ██║██╔██╗ ██║██║  ██║██████╔╝██║   ██║██║   ██║   ██║   █████╗
██╔══██╗██║   ██║██║╚██╗██║██║  ██║██╔══██╗██║   ██║██║   ██║   ██║   ██╔══╝
██████╔╝╚██████╔╝██║ ╚████║██████╔╝██║  ██║╚██████╔╝╚██████╔╝   ██║   ███████╗
╚═════╝  ╚═════╝ ╚═╝  ╚═══╝╚═════╝ ╚═╝  ╚═╝ ╚═════╝  ╚═════╝    ╚═╝   ╚══════╝
━━━━━━━━━━━━━━━━━━━━━━━━━━━  trustless fair play  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

**Application-level staked commitments designed for adversarial environments.**

> [!NOTE]
> **BondRoute has not been audited by a major auditing firm.** It has been designed with a strong security focus and best practices, and has undergone public adversarial review. See [Security](#security).

---

## TL;DR

**The problem:** Billions in value have been extracted from legitimate users by bots and sophisticated actors on public blockchains. Existing solutions don't eliminate this, they introduce trust assumptions and socialize the extraction.

**Solution:** BondRoute enables trustless fair play through staked commitments.

- **For protocols:** Stop leaking value.
- **For users:** Better prices. Fair competition.
- **For infrastructure:** Less spam. Cleaner blockspace.
- **No intermediaries:** No centralization. No censorship. No protocol fees.
- **Trust model:** Permissionless. Immutable. Fully on-chain.

Stake is automatically refunded on execution. You only lose stake if you fail to execute within the protocol's window — for legitimate users, that typically requires rare events like power outages or prolonged network failure. Even assuming a 1% stake and 1% failure rate:

**Expected value loss:**

| | Per transaction | After 10 transactions |
|---|---|---|
| No protection | 0.5–5% | 5–50% |
| Existing solutions | ~0.1–1% (opaque) | 1–10% |
| **BondRoute** | **0.01%** | **0.1%** |

> [!IMPORTANT]
> Existing solutions extract value implicitly via spreads, solver discretion, and orderflow internalization. This extraction is not observable on-chain, cannot be bounded or audited by users, and is permanently lost.
>
> BondRoute replaces permanent MEV losses with a small refundable stake enforced on-chain at the application layer, preserving Ethereum’s trust-minimized architecture.

For coordination use cases, such as blind auctions, BondRoute also deters hedging across multiple positions and cherry-picking outcomes.

---

## Quick Start

> [!TIP]
> **Compilable example.** Copy, customize, deploy.

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "./BondRouteProtected.sol";

string constant PROTOCOL_NAME         =  "YourToken";    // Set to empty string to opt-out of discoverability.
string constant PROTOCOL_DESCRIPTION  =  "Early depositor bonus mints";
IERC20 constant DEPOSIT_TOKEN         =  NATIVE_TOKEN;   // Could be native like ETH or any ERC20 token address.

contract YourToken is ERC20, BondRouteProtected {
    using FundingsLib for BondContext;

    uint256 private _total_deposits;

    constructor()
    ERC20( PROTOCOL_NAME, "TOKEN" )
    BondRouteProtected( PROTOCOL_NAME, PROTOCOL_DESCRIPTION ) { }

    function deposit( ) external
    {
        BondContext memory context  =  BondRoute_initialize( );
        uint256 amount  =  context.fundings[0].amount;
        context.pull( DEPOSIT_TOKEN, amount );

        // Early depositors get 2x tokens. Decreases to 1x after 100 ETH total.
        uint256 multiplier   =  _total_deposits < 100 ether  ?  2  :  1;
        uint256 mint_amount  =  amount * multiplier;

        _total_deposits  +=  amount;
        _mint( context.user, mint_amount );
    }

    function BondRoute_quote_call( bytes calldata call, IERC20, TokenAmount[] memory preferred_fundings )
    public view override returns ( BondConstraints memory constraints )
    {
        if(  bytes4(call) != this.deposit.selector  )  revert UnsupportedCall( );

        uint256 amount                              =  preferred_fundings[0].amount;
        constraints.min_stake                       =  TokenAmount({ token: DEPOSIT_TOKEN, amount: amount / 100 });  // 1% stake.
        constraints.min_fundings                    =  new TokenAmount[](1);
        constraints.min_fundings[0]                 =  TokenAmount({ token: DEPOSIT_TOKEN, amount: amount });
        constraints.min_execution_delay_in_blocks   =  3;        // Block delay.
        constraints.min_execution_delay_in_seconds  =  2;        // Time delay.
        constraints.max_execution_delay_in_seconds  =  2 hours;  // Sensible security/UX balance.
    }

    function BondRoute_get_protected_selectors( )
    external pure override returns ( bytes4[] memory selectors )
    {
        selectors     =  new bytes4[](1);
        selectors[0]  =  this.deposit.selector;
    }
}
```

**That's it. Early depositors are protected from frontrunning.**

---

## Table of Contents

- [Why Cryptographic Bonds](#why-cryptographic-bonds)
- [How BondRoute Works](#how-bondroute-works)
- [Understanding Constraints](#understanding-constraints)
- [User Flow](#user-flow)
- [Integration Overview](#integration-overview)
- [Wallet Signing UX](#wallet-signing-ux)
- [Composability](#composability)
- [Trade-offs and Limitations](#trade-offs-and-limitations)
- [Technical Highlights](#technical-highlights)
- [Trust Model](#trust-model)
- [Deployment](#deployment)
- [Security](#security)
- [FAQ](#faq)
- [Start Building](#start-building)
- [License](#license)

---

## Why Cryptographic Bonds

If you're building a protocol, you've seen these problems:

- **Users getting frontrun** — bots see pending transactions and act first
- **Users getting sandwiched** — attackers wrap user trades for guaranteed profit
- **Auction gaming** — in sealed-bid auctions, commit to $100, $200... $900, reveal only the winner
- **Liquidation frontrunning** — bots see pending liquidations and steal them with higher gas
- **Governance manipulation** — votes timed strategically, outcomes don't reflect genuine intent
- **Users blaming you** — when they get worse execution, it's your protocol's reputation

These aren't user errors. They're structural problems with how blockchains work: everyone can see pending transactions, and failing costs almost nothing.

Existing solutions don't fix this — they introduce trust assumptions and move extraction one level up.

### What BondRoute Does

BondRoute gives your protocol two properties that eliminate these attacks:

**Reserved execution** — Protected functions reject unbonded calls, and bonds can only be executed after a protocol-specified block delay. Attackers can't frontrun at reveal — they don't have bonds, and couldn't have known what to bond for.

**Binding economics** — Bonds lock explicit, protocol-defined stake. Execute to recover stake, or forfeit. Bonds that "succeed" at unfavorable terms trap you: execute a bad trade or lose stake. Bond farming doesn't pay.

The result: no frontrunning without a bond, and speculating on bonds is unprofitable.

### Why This Must Live at the Application Layer

Infrastructure can't price these protections correctly. A stake appropriate for a $10 swap is dangerously low for a $10M auction bid. An execution window safe for a token transfer may be exploitable for a liquidation.

Only your protocol knows the economics. BondRoute provides the primitive for binding commitments — you define what "binding" means.

### Infrastructure Benefits

When spam becomes expensive, it stops. Blockspace currently filled with speculative garbage — failed arbitrage attempts, racing bots, reverted probes — clears out. Gas prices drop. Infrastructure provisioning serves real users instead of absorbing spam.

### No Centralization. No Censorship.

Current solutions rely on intermediaries — block builders, relays, solver networks. These create centralization pressure and censorship vectors.

BondRoute is fully on-chain. No intermediaries. No one to centralize around. No one to censor.

### Concrete Examples

#### Swaps

| Without bonds | With BondRoute |
|---------------|----------------|
| Bot sees pending swap | Intent hidden until execution |
| Bot frontruns with higher gas | No bond = rejected |
| Bots speculate freely, failure is cheap | Bots get trapped — execute bad trade or forfeit stake |
| User gets worse price | User gets expected price |

#### Blind Auctions

| Without bonds | With BondRoute |
|---------------|----------------|
| Bot commits to $100, $200... $900 | Each bid requires stake |
| Reveals only the winner, abandons rest free | No bond = can't bid |
| Overbids abandoned at zero cost | Overbids get trapped — overpay or forfeit stake |
| Gaming auctions is free | Gaming auctions is unprofitable |

#### Liquidations

| Without bonds | With BondRoute |
|---------------|----------------|
| Bot A finds liquidatable position, submits tx | Liquidation intent hidden until execution |
| Bot B sees pending tx, frontruns with higher gas | No bond = can't liquidate. Can't frontrun what they can't see. |
| Bot A did the work, Bot B stole the profit | Whoever finds the opportunity keeps it |

#### Governance

| Without bonds | With BondRoute |
|---------------|----------------|
| Voters wait to see others' positions before voting | Blind voting window — no peeking |
| Vote or abstain strategically at zero cost | Each position requires stake — commitment has weight |
| Outcomes reflect strategy, not preference | Outcomes reflect genuine intent |

### Integration

You control the security model. Your protocol defines:

- **Stake requirements** — proportional to value at risk
- **Execution windows** — appropriate for the action's time sensitivity
- **Validation logic** — what counts as legitimate failure vs. abuse

Integrate one file. Implement two functions. See [Quick Start](#quick-start).

---

## How BondRoute Works

### The Three-Step Flow

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│  1. COMMIT                                                                  │
│     create_bond( commitment_hash, stake )                                   │
│     → Hash hides: protocol + call + fundings + salt                         │
│     → Stake deposited to BondRoute                                          │
│                                                                             │
│  2. WAIT                                                                    │
│     Minimum one block between commit and reveal                             │
│     → Protocols can require longer delays                                   │
│     → Protocols can require specific execution windows                      │
│                                                                             │
│  3. REVEAL                                                                  │
│     execute_bond( execution_data )                                          │
│     → Execution data revealed                                               │
│     → Protocol validates and executes                                       │
│     → Protocol pulls authorized funds via BondRoute                         │
│     → Stake returned to user                                                │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### What Attackers See

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                                                                             │
│  OBSERVABLE:                                                                │
│  create_bond( 0xcaffe0...commitment_hash, stake )                           │
│  ├── Stake token and amount                                                 │
│  └── Transaction sender (NOT necessarily the bond owner)                    │
│                                                                             │
│  HIDDEN (inside commitment hash):                                           │
│  ├── Bond owner:      ???                                                   │
│  ├── Protocol:        ???                                                   │
│  ├── Function:        ???                                                   │
│  ├── Parameters:      ???                                                   │
│  ├── Funding tokens:  ???                                                   │
│  └── Funding amounts: ???                                                   │
│                                                                             │
│  All bonds go through the BondRoute singleton.                              │
│  Any address can create bonds on behalf of others.                          │
│  Attackers can't tell which protocol, user, or action is involved.          │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## Understanding Constraints

Every BondRoute-protected protocol exposes the same query interface: "What do I need to execute this call?"

`BondRoute_quote_call()` receives the full calldata and returns constraints — meaning **each call can have different requirements**.

You can vary constraints based on:
- **Function selector** — different functions have different risk profiles
- **Decoded parameters** — a $100 swap vs a $100,000 swap, token ID #1 vs #999, etc.

Constraints are not fixed per contract. They're computed per call.

The return type is `BondConstraints`:

```solidity
struct BondConstraints {
    TokenAmount min_stake;                      // Required stake (token + amount)
    TokenAmount[] min_fundings;                 // Required funding tokens (max 4)
    uint256 min_execution_delay_in_blocks;      // Block-based public reveal delay
    uint256 min_execution_delay_in_seconds;     // Time-based public reveal delay
    uint256 max_execution_delay_in_seconds;     // Caps sitting on a bond for opportunistic execution
    Range valid_creation_timestamp_range;       // Absolute timestamp window for bond creation
    Range valid_execution_timestamp_range;      // Absolute timestamp window for bond execution
}

struct Range {
    uint256 min;    // 0 = no minimum constraint
    uint256 max;    // 0 = no maximum constraint
}
```

### Field Reference

| Field | Purpose | Zero means |
|-------|---------|------------|
| `min_stake` | Required stake (refunded on execution) | No stake required |
| `min_fundings` | Tokens user must provide | No funding required |
| `min_execution_delay_in_blocks` | Block-based public reveal delay; useful for ordering durability and reorg resistance | BondRoute default (1 block) |
| `min_execution_delay_in_seconds` | Time-based public reveal delay; useful on fast-block chains | No seconds floor |
| `max_execution_delay_in_seconds` | Caps opportunistic execution; must exceed `min_execution_delay_in_seconds` if both are set | BondRoute hardcap (111 days) |
| `valid_creation_timestamp_range` | Absolute creation window | No creation constraint |
| `valid_execution_timestamp_range` | Absolute execution window | No execution constraint |

Timing floors are independent and cumulative. Blocks give ordering durability; seconds ensure real elapsed time has passed.

### Understanding Fundings

Fundings are tokens the user commits to providing for the bond execution.

Users approve BondRoute once, then each bond declares funding limits.

Fundings never touch BondRoute — they stay in the user's wallet. During execution, protocols transfer funds via BondRoute, which enforces user-specified fundings as the maximum the protocol can pull. Protocols can pull less, but never more.

Stakes are different: held by BondRoute at creation, refunded at execution.

Max 4 fundings for clean wallet signatures.

**Use cases:**
- Simple swap: Single funding (USDC in, ETH out)
- LP deposit: Two fundings (ETH + USDC to add liquidity)
- Multi-stablecoin routing: Four fundings (USDC, USDT, USDE, DAI — protocol picks best rate at execution, pulls only the winner)

### Smart Stake Consumption

When funding token matches stake token, BondRoute uses staked funds first:

```
Swap 1,000 USDC with 100 USDC stake
├── User has: 1,000 USDC total
├── Create bond: 100 USDC staked (900 USDC remains in wallet)
└── Execute: BondRoute uses 100 USDC stake + pulls 900 USDC from wallet
    → Full 1,000 USDC swap executed
```

### Common Patterns

**Liquidation** — minimum delay:
```solidity
constraints.min_stake                        =  TokenAmount({ token: NATIVE_TOKEN, amount: 0.1 ether });  // Fixed stake.
constraints.min_execution_delay_in_blocks    =  5;
constraints.min_execution_delay_in_seconds   =  2;
constraints.max_execution_delay_in_seconds   =  1 hours;
```

**Simple swap** — stake + fundings:
```solidity
constraints.min_stake                        =  TokenAmount({ token: USDC, amount: amount / 100 });  // 1% stake.
constraints.min_fundings                     =  new TokenAmount[](1);
constraints.min_fundings[0]                  =  TokenAmount({ token: USDC, amount: amount });
constraints.min_execution_delay_in_blocks    =  3;
constraints.min_execution_delay_in_seconds   =  2;
constraints.max_execution_delay_in_seconds   =  3 hours;
```

**Blind auction** — absolute time windows:
```solidity
constraints.min_stake                        =  TokenAmount({ token: WETH, amount: bid_amount / 10 });  // 10% stake.
constraints.min_fundings                     =  new TokenAmount[](1);
constraints.min_fundings[0]                  =  TokenAmount({ token: WETH, amount: bid_amount });
constraints.min_execution_delay_in_blocks    =  3;
constraints.min_execution_delay_in_seconds   =  2;
constraints.valid_creation_timestamp_range   =  Range({ min: auction_start, max: auction_end });  // Bidding window.
constraints.valid_execution_timestamp_range  =  Range({ min: reveal_start, max: reveal_end });  // Reveal window.
```

---

## User Flow

### 1. Discover Protected Protocols

**On-chain discovery** — fully trustless:

Protocols announce themselves at deployment:
```solidity
constructor() BondRouteProtected( "YourDEX", "Protected decentralized exchange" ) {}
```

This emits:
```solidity
event ProtocolAnnounced( address indexed protocol, string name, string description );
```

> [!NOTE]
> Announcements are permissionless — anyone can claim any name. Protocols can call `BondRoute.airdrop()` to attach economic signal for indexer filtering and sorting.

Discover protected functions:
```javascript
// Fetch ABI and documentation from bytecode metadata (content-addressed, trustless)
const { abi, devdoc } = await fetch_metadata_from_bytecode( protocol_address );

// Get protected selectors
const selectors = await protocol.BondRoute_get_protected_selectors();

// Filter to protected functions
const protected_functions = abi.filter( fn => selectors.includes( fn.selector ) );
```

> [!TIP]
> The snippets below use [`@bondroute/sdk`](./sdk), which wraps quoting, timing, persistence, recovery, and transaction submission.
> See [`sdk/README.md`](./sdk/README.md) for installation and full API.

### 2. Initialize the SDK

```typescript
import { BondRoute } from "@bondroute/sdk";

const bondRoute  =  await BondRoute.init({
    public_client, wallet_client, account,
    on_pending_bond: ( bond ) => bond.resume( ),
});
```

### 3. Prepare the Bond

```typescript
const calldata  =  encodeFunctionData({ abi, functionName: "swap", args: [ token_out, min_amount_out ] });

const bond  =  await bondRoute.prepare({
    protocol: protocol_address,
    call: calldata,
    preferred_stake_token: USDC,
    preferred_fundings: [{ token: USDC, amount }],
});
```

### 4. Dispatch the Bond

> [!CAUTION]
> Bond execution is a two-tx flow (create then execute). If the create lands but execute never does, the stake is forfeited when the bond expires. The SDK handles this by persisting `execution_data` to storage **before** submitting create, and routing unfinished bonds through `on_pending_bond` on next init.
>
> Salt sizing: use 32-bit (~4 billion) so it remains brute-forceable in minutes if storage is lost but the rest of `execution_data` survives. Use 256-bit only if secrecy is paramount.

```typescript
await bond.dispatch( );
// Stake refunded on execution (success or graceful revert).
// Read bond.status to discriminate: "executed" / "protocol_reverted" / "invalid_bond".
// Settlement payload is on the bond: execution_logs / revert_output / invalid_reason.
```

`dispatch( )` refreshes chain state, checks balances, submits missing ERC20 approvals, creates the bond, waits until it is executable, then executes it. If approvals should be user-confirmed by your app instead of auto-submitted, call `bond.dispatch({ auto_approve: false })` and handle `NeedsApprovalError`.

If either tx gets stuck in the mempool, replace it at the same nonce with higher gas: `bond.bump_create( )` or `bond.bump_execute( )`.

For manual `ExecutionData`, relayer flows, or manual lifecycle control, see [SDK docs](./sdk/README.md).

### 5. Gasless Option

> [!TIP]
> For users who don't hold gas tokens — one off-chain signature, zero gas required.

```javascript
// User side.
const signature        =  await bond.sign_execution( );
const serialized_bond  =  bond.serialize( );

// Relayer side.
const relayer_bond  =  bondRoute.deserialize_bond( serialized_bond );

await relayer_bond.create( );
await relayer_bond.wait_until_executable( );
await relayer_bond.execute_as( signature );
```

---

## Integration Overview

### Protocol-Defined Constraints

You control the security model. Constraints are computed per-call via `BondRoute_quote_call()`:

- **Stake requirements** — token and amount, proportional to value at risk
- **Accepted fundings** — which tokens, how much
- **Timing windows** — execution delays, absolute creation/execution windows

See Quick Start for a complete example.

### Validation Behavior

**Stake is automatically refunded upon any execution attempt.**

Two exceptions:
- `PossiblyBondFarming` revert → stake remains locked, user can retry
- Bond expires without execution → stake forfeited

> [!NOTE]
> **Why `PossiblyBondFarming` keeps stake locked:**
> Without it, attackers could freely recover stakes from abandoned bonds by intentionally failing execution — revoking approvals, transferring funds away, executing outside the allowed window, or starving the transaction of gas. Reverting the transaction prevents this while allowing legitimate users to fix the issue and retry.

---

## Wallet Signing UX

With gasless execution, users sign a single human-readable message — no gas, no multiple approvals. Up to 4 funding tokens in one signature. A relayer handles the on-chain transactions.

**From the user's perspective:**
- Today (Permit2): Sign per token → Sign transaction → Pay gas → Wait for confirmation
- BondRoute gasless: Sign once → Wait for confirmation

**Today's signing UX:**
```
Spender: 0x3fC91A3afd70395Cd496C647d5a6CC9D4B2b7FAD
Value: 1000000000
Nonce: 7
Deadline: 1706140800
```

**BondRoute with protocol customization:**
```
Swap 1,000 USDC for ETH
Minimum output: 0.5 ETH
Stake: 10 USDC (refunded on execution)
```

Protocols implement `BondRoute_get_signing_info()` to provide human-readable signing data. Users see exactly what they're committing to — not a hash.

This is optional. If not implemented, wallets display the default calldata hash.

**If you implement it:** the returned `struct_hash` MUST commit to every byte of `call`: two different `call` values must never produce the same `struct_hash`. `abi.decode` ignores trailing bytes, so re-encode the decoded arguments and revert unless they equal `call` (see the example in `BondRouteProtected.sol`).

---

## Composability

BondRoute is forward-compatible with ERC-4337, EIP-7702, and the emerging smart wallet ecosystem.

**What works:**
- Sequential bond execution (swap then deposit, each with known parameters)
- Flash loan callbacks (borrowed capital funds executions, atomicity preserved)
- Smart wallet orchestration of multiple bonds
- Return values from executed bonds available to calling contract

**What doesn't work:**
- Passing output of bond A as input to bond B (parameters are fixed at creation)
- Dynamic amounts that depend on runtime state

Traditional composability chains contract calls dynamically:
```solidity
result = dex.swap(amount);
vault.deposit(result);  // Dynamic input from previous output
```

BondRoute moves composability to the orchestration layer:
```solidity
// Smart wallet executes pre-committed bonds
result1 = BondRoute.execute_bond(swap_bond);
result2 = BondRoute.execute_bond(deposit_bond);
// Return values available for orchestration logic
doSomething(result1, result2);
```

**Bond parameters are binding.** Outputs from one bond cannot feed as inputs to another bond — this is intentional.

Why? If parameters were dynamic, bonds would not be commitments. An attacker could create a bond for an X-USDC swap, then execute with 1 wei solely to recover stake. Stake recovery becomes free. Free stake recovery removes deterrence. No deterrence brings back spam, multi-optionality abuse, and bond farming.

Fixed parameters are the mechanism that turns stakes from deposits into deterrents.

---

## Trade-offs and Limitations

**Two transactions per bond.** Create and execute are separate transactions. This is inherent to commit-reveal — you cannot commit and reveal in the same block. With a relayer, the user signs once off-chain and the relayer handles both transactions.

**Latency.** Bonds require at least one block between create and execute. Existing MEV solutions have comparable or higher latency.

**Stake patterns are observable.** Transaction sender, stake token, and stake amount are visible on-chain. The bond owner's address is hidden inside the commitment hash, and any address can create bonds on behalf of others (relayers, different accounts) — but repeated patterns could fingerprint users and protocols.

**Protocol-specific defense.** BondRoute protects functions within integrated contracts. MEV and gaming outside of protected contracts are unaffected.

**Parameters are fixed at creation.** You cannot compose bond outputs as inputs to other bonds. This is intentional — dynamic parameters would break the commitment mechanism. See [Composability](#composability).

**Salt must be stored client-side.** Losing the salt could lead to losing the stake. Your wallet or frontend should store this automatically — manual recovery is a last resort. See the [salt caution](#3-create-bond) in User Flow.

---

## Technical Highlights

- **Only one signature** — Gasless execution with up to 4 authorized funding tokens in a single off-chain signature.
- **Capital efficient** — Stake counts toward funding when tokens match (1000 USDC swap with 100 USDC stake = only 900 USDC needed in wallet).
- **Human readable signing** — Protocols can show users "Swap 1,000 USDC for ETH" instead of a cryptic hash for off-chain signing.
- **Sentineled commitment hashes** — `0xcaffe0...` prefix with embedded checksum validates chain, stake, and hash integrity at bond creation, preventing accidental stake loss.
- **Automatic reentrancy guard** — Protected functions are safe from reentrancy attacks by default.
- **Same address everywhere** — CREATE2 deterministic deployment across all EVM chains.
- **Low gas overhead** — Typically a few cents on Ethereum, even less on L2s or other EVM chains.

---

## Trust Model

**Trustless design.** Everything lives on-chain: protocol discovery, protected selector queries, call quoting. No off-chain dependencies.

- **No admin keys** — nobody can pause, freeze, or modify
- **No upgrades or proxies** — deployed bytecode is final
- **No protocol fees** — free primitive, no rent extraction
- **Minimal collector role** — can only claim expired bonds, nothing else
- **Deterministic address** — same address across all EVM chains

Verify the code once. Trust the deployed bytecode.

### Relayers and Censorship

BondRoute does not require or privilege any relayer.
Any party may submit bond creation or execution transactions.

Relayers:
- Are permissionless
- Cannot steal funds (stake and execution refunds go to the user)
- Can be bypassed by users at any time by submitting directly

Gasless execution is an optional UX layer, not a trust assumption.

---

## Deployment

**Contract address:**

```
0xb01d00000000440215e86e0A436f9b59FeB2F14a
```

🟢 **LIVE** on:
- [Ethereum](https://etherscan.io/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Arbitrum](https://arbiscan.io/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Avalanche](https://snowscan.xyz/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Base](https://basescan.org/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [BNB Chain](https://bscscan.com/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Gnosis](https://gnosisscan.io/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Ink](https://explorer.inkonchain.com/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Linea](https://lineascan.build/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [MegaETH](https://megaexplorer.xyz/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Monad](https://monadvision.com/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Optimism](https://optimistic.etherscan.io/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Polygon](https://polygonscan.com/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Scroll](https://scrollscan.com/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)
- [Unichain](https://uniscan.xyz/address/0xb01d00000000440215e86e0A436f9b59FeB2F14a)

Same address on every chain — deterministic CREATE2 deployment. Immutable. Requires Cancun-level EVM (EIP-1153 transient storage).

---

## Security

**BondRoute has not been audited by a major auditing firm.** It has been designed with a strong security focus and best practices, and has undergone public adversarial review. The deployed bytecode is immutable — what you verify is what runs.

**Responsible disclosure:** dm@rafaelwerlang.com — see [SECURITY.md](SECURITY.md) for details and known limitations.

---

## FAQ

### For Decision Makers

<details>
<summary><strong>Why should I integrate BondRoute?</strong></summary>

Without BondRoute, your protocol is unprotected — like running a webapp on HTTP instead of HTTPS. Bots can easily extract value from every user action: worse swap prices, sniped auctions, frontrun liquidations. BondRoute stops the extraction and keeps that value for your users. Fairer for them. Competitive edge for you.
</details>

<details>
<summary><strong>What's the integration effort?</strong></summary>

One file. Two functions. See Quick Start.
</details>

<details>
<summary><strong>Does this create vendor lock-in?</strong></summary>

No. BondRoute is immutable — no admin keys, no fees, no one to negotiate with. It can't be turned off or paywalled. Zero vendor risk.
</details>

<details>
<summary><strong>What's the regulatory profile?</strong></summary>

BondRoute is a commit-reveal primitive. No custody, no intermediaries, no orderflow. Same regulatory profile as any other on-chain library.
</details>

### For Devs

<details>
<summary><strong>How hard is integration?</strong></summary>

One file. Two functions. You choose which functions to protect — only selectors returned by `BondRoute_get_protected_selectors()` require bonds. Everything else works normally.
</details>

<details>
<summary><strong>Can I integrate if my contract is already deployed?</strong></summary>

- **Upgradeable**: Yes — add `BondRouteProtected` to your implementation
- **Immutable**: Deploy a new protected version
</details>

<details>
<summary><strong>What if my function reverts?</strong></summary>

The bond settles gracefully and stake is refunded. Suspected bond farming reverts the transaction — legit users can fix the issue and retry.
</details>

<details>
<summary><strong>What happens to expired bonds?</strong></summary>

Unexecuted bonds expire after 111 days and can be liquidated by the collector. The goal of stakes is deterrence, not revenue — under normal use, users execute within the window and get their stakes back. The long window accommodates long-lived commitments (quarterly prediction markets, sealed-bid auctions).
</details>

<details>
<summary><strong>What is the collector?</strong></summary>

The collector is an address that can claim stakes from expired bonds. It can be a simple EOA, a multisig, or a distribution contract (e.g., MasterChef-style staking rewards). BondRoute core does not prescribe how collected tokens are used — this policy is implemented outside the core primitive.
</details>

<details>
<summary><strong>What gas overhead should I expect?</strong></summary>

~60-87k gas depending on stake type, including the 21k base cost of the additional transaction. Typically a few cents on Ethereum, even less on other EVM chains.
</details>

<details>
<summary><strong>How do upgrades work?</strong></summary>

Remove a selector from `BondRoute_get_protected_selectors()` and existing bonds targeting it settle gracefully with stake refunded. Enables selector-level pauses, deprecation, and migrations.
</details>

<details>
<summary><strong>Can I use native ETH?</strong></summary>

Yes. Use `address(0)` (or `NATIVE_TOKEN` constant) for stakes or fundings. No wrapping required.
</details>

### For Users

<details>
<summary><strong>Why do I need to create a bond before swapping?</strong></summary>

The bond hides your intent and locks a small stake, preventing bots from frontrunning or gaming your swap. Stake is automatically refunded on execution.
</details>

<details>
<summary><strong>What happens if I miss my execution window?</strong></summary>

You lose your stake. Execute within the protocol's time window to get it back automatically.
</details>

<details>
<summary><strong>What happens if I forget my salt?</strong></summary>

With a 32-bit salt (~4 billion combinations), brute-force recovery is feasible — but only if you know all other bond parameters (protocol call and exact fundings). If any are wrong or forgotten, brute-force won't find the salt. With a 256-bit salt, recovery is impossible regardless. Store your salt safely.
</details>

<details>
<summary><strong>Is my approval to BondRoute safe?</strong></summary>

Yes. Funds stay in your wallet. BondRoute only enforces the limits you declare in each bond — it never holds your funds beyond the stake.
</details>

---

## Start Building

Six steps to trustless fair play:

1. Copy [`BondRouteProtected.sol`](src/integrations/BondRouteProtected.sol)
2. Inherit from `BondRouteProtected`
3. Implement `BondRoute_quote_call()`
4. Implement `BondRoute_get_protected_selectors()`
5. Call `BondRoute_initialize()` at the start of each protected function
6. Deploy and pin metadata

> [!NOTE]
> Foundry users may install BondRoute as a lib for local tests.
>
> ```bash
> forge install rafajaw/BondRoute
> ```
>
> Import from the lib instead of keeping a second local copy.
>
> ```solidity
> import "BondRoute/integrations/BondRouteProtected.sol";
> ```
>
> Do not mix copied and imported versions in the same compilation graph, because Solidity treats identical structs from different files as different types.

**Automatic discoverability:** Protected contracts announce themselves on-chain upon deployment. Users can immediately find, quote, and start interacting with your protocol.

**Read the code:**
- Contracts are the documentation
- Tests show real usage patterns

**Deploy and forget:**
- Immutable forever
- Works the same in 10 years as it does today
- No dependency on our team, our servers, our anything

---

## License

MIT License. See [LICENSE](LICENSE).

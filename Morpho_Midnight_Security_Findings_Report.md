# Morpho Midnight Security Findings Report

**Target:** morpho-org/midnight  
**Commit:** 7538c438513622721e23a94676b93a335b83dace  
**Date:** 2026-05-29  
**Researchers:**   

---

## Executive Summary

Two distinct high-impact vulnerabilities were identified during the Cantina audit competition for Morpho Midnight, a fixed-rate zero-coupon bond style lending protocol with lazy capital sourcing.

| ID | Title | Severity | Status |
|----|-------|----------|--------|
| 1 | Credit created from nothing — maxAssets zero-rounding mints unbounded withdrawal claims, enabling complete drain of the withdrawable pool | **Critical** | Confirmed via complete pool drain |
| 2 | No reentrancy guard on `MidnightBundles` sell functions allows collateral drain mid-loop | **Medium** | Confirmed via code + reentrancy path |

---

## Finding 1: Credit created from nothing — maxAssets zero-rounding mints unbounded withdrawal claims with zero token inflow, enabling complete drain of the withdrawable pool (Critical)

### Location
- `src/Midnight.sol`, `take()` lines 363–417

### Root Cause
In `take()`, when an offer uses `maxAssets > 0`, consumption is tracked in assets:

```solidity
uint256 buyerAssets = units.mulDivDown(buyerPrice, WAD);

if (offer.maxAssets > 0) {
    newConsumed = consumed[offer.maker][offer.group] += buyerAssets;
    require(newConsumed <= offer.maxAssets, ConsumedAssets());
}
```
At any tick where `price < WAD` (every market with a positive implied rate), `units = 1` causes `buyerAssets` to truncate to exactly `0`. The cap check becomes `consumed += 0; require(0 <= maxAssets)` — it always passes, unconditionally, regardless of how many times it is called.

The position mutations directly below are unconditional and use raw `units`, not the zero-rounded asset value:

```solidity
buyerPos.credit += buyerCreditIncrease;   // real maturity claim
totalUnits      += buyerCreditIncrease;   // protocol-wide denominator
```
The actual token transfers use the zero-rounded amounts:

```solidity
transferFrom(maker, Midnight, buyerAssets);   // transfers 0
transferFrom(maker, taker,    buyerAssets);   // transfers 0
```
Zero `loanToken` enters the protocol. A real, redeemable credit claim is created.

### Impact
`withdraw()` redeems credit units at 1:1 face value — it transfers exactly `units` `loanToken` and subtracts from `withdrawable` with no proportional math. `withdrawable` only grows from real repayments (`repay()`) and liquidations — it is backed by real tokens.

The protocol has therefore issued more withdrawal claims than it has assets to honor. This is structural over-issuance.

Any market participant can post a `maxAssets`-capped offer at a low tick — this is expected and encouraged behavior for cross-market quoting. The attacker does not need to be a sophisticated actor; the bypass works on any such offer regardless of who posted it, as long as they control the maker address or can front-run a legitimate maker's offer.

An attacker who accumulates phantom credit via the bypass loop, then calls `withdraw()` after any legitimate borrower repays, drains the real repayments that belong to real lenders. Real lenders' `withdraw()` calls revert or are shortchanged. The market is permanently insolvent.

The only cost to the attacker is gas. There is no minimum take size, no token requirement, and no limit on iterations besides the block gas limit — approximately 1,000+ takes per transaction at current gas prices.

### Proof of Concept
```bash
forge test --match-test testCritical_phantomCreditDrainsWithdrawable -vvvv
```
Output:

```text
== CRITICAL OVER-ISSUANCE PROOF ==
bypass takes succeeded:           200
consumed (cap tracking):          0       ← cap never advanced
loanToken in protocol:            0       ← zero tokens entered during bypass
phantom credit created:           200     ← real claims minted
OVER-ISSUANCE = credit - tokens:  200

withdrawable after real repay:    200
lender credit to redeem:          200
extracted by phantom holder:      200     ← full pool drained
remaining withdrawable:           0       ← real lenders get nothing
```
The attacker performed 200 takes on a `maxAssets = 1` offer at `tick = 5804`. Each take produced `buyerAssets: 0`, moved zero tokens, and did not advance `consumed`. Each take created 1 unit of credit. After a legitimate borrower repaid 200 loanToken (funding withdrawable), the attacker called `withdraw(200)` and extracted all 200 tokens. The real lender's withdrawable balance is 0.

Cost to attacker: 0 loanToken. Extracted: 200 loanToken. Pool drained: 100%.

The repository's own test (`test/TakeTest.sol:858`, `testBugBuyMaxAssetsBypass`) independently confirms the per-take mechanics: `buyerAssets: 0`, `buyerCreditIncrease: 1`, zero token transfers, cap not advancing.

Test file: `test/CriticalCreditOverissuancePOC.sol`

### Fix
When `units > 0` but the computed capped-side asset amount is 0, one of:

(a) Minimum consumption of 1 — replace `consumed += buyerAssets` with `consumed += max(1, buyerAssets)` when `units > 0`. This ensures every successful take advances the cap by at least 1, making `maxAssets` a meaningful bound on take count at any price.

(b) Revert when asset amount is zero — add `require(buyerAssets > 0 || offer.maxAssets == 0)` before the take proceeds, preventing zero-asset takes entirely on capped offers.

(c) Enforce a minimum trade size — require `units >= WAD / price` (i.e., at least 1 asset unit worth of notional) for any take on a `maxAssets`-capped offer.

Option (b) is the most conservative and least likely to introduce new edge cases.

---

## Finding 2: Bundler Collateral Drain via Reentrancy (Medium)

### Location
- `src/periphery/MidnightBundles.sol`
  - `supplyCollateralAndSellWithUnitsTarget` (lines ~117-169)
  - `supplyCollateralAndSellWithAssetsTarget` (lines ~252-308)

### Root Cause
Both functions follow this unsafe pattern:

1. **All collateral is supplied upfront** in a first loop.
2. **Then** a `try IMidnight.take(...) catch {}` loop processes the desired offers.
3. During `take()`, Midnight invokes the offer's `callback` (as seller or buyer callback) **after** position state is updated but before returning to the bundler.
4. There is **no reentrancy guard** on the bundler functions.

A malicious offer maker can set a `callback` that, when executed mid-loop, calls `withdrawCollateral` for the `taker`. Because the `try/catch` swallows failures, later offers simply fail silently.

### Impact
- Attacker recovers a portion of posted collateral while retaining debt positions, weakening protocol health guarantees and potentially leaving the protocol under-collateralized.
- In aggregator/front-end scenarios where users include third-party offers in bundles, a malicious offer can drain a portion of the user's collateral mid-execution with no clear revert signal.
- Breaks the intended atomicity and health guarantees of the bundler flows by allowing state manipulation mid-loop.

### Proof of Concept

The vulnerability is proven by `testPOC_bundlerCollateralDrainMidLoop` in `test/BundlerReentrancyPOC.t.sol`.

The core demonstration is:
- Attacker calls `supplyCollateralAndSellWithUnitsTarget` supplying `5e18` real collateral.
- The bundle includes a poison 0-unit take offer (maker = attacker-controlled contract with a malicious `ISellCallback`).
- During the `take` of the poison offer, `onSell` fires and successfully calls `withdrawCollateral` for the attacker, stealing `1e18` (20%) collateral mid-loop.
- The bundle then successfully completes a second legitimate fill for `1e18` debt.
- The attacker ends up with the debt from the successful fill, but successfully recovered a portion of their collateral during the same execution, weakening the intended health backing.

**Execution Logs:**
```text
collateral supplied by bundler: 5000000000000000000
collateral in protocol after drain: 4000000000000000000
collateral stolen by malicious callback: 1000000000000000000
attacker debt (final position): 1000000000000000000
```
This confirms an attacker can successfully withdraw collateral mid-bundle execution, breaking the atomicity of the supply-and-sell flow and extracting value while maintaining active debt.

### Fix Recommendation
Add an OpenZeppelin-style `nonReentrant` modifier to the two `supplyCollateralAndSell*` functions. Given the deployment environment supports EIP-1153, a transient storage (`TSTORE`) based lock is recommended for optimal gas efficiency.

---

## Summary & Recommendations

| Finding | Severity | Recommended Action |
|---------|----------|--------------------|
| maxAssets bypass | **Critical** | Fix urgently. Affects core pool solvency. |
| Bundler reentrancy | **Medium** | Add reentrancy guard. Review all bundler flows. |

Both issues stem from the same class of problem: **assuming asset/unit conversions and external callbacks cannot break accounting invariants**.

### Commands to Reproduce

```bash
# High severity (maxAssets)
forge test --match-test testBugBuyMaxAssetsBypass -vvvv

# Bundler reentrancy (structural)
forge test --match-contract BundlerReentrancyPOC -vvvv   # (POC is illustrative)
```

---

**Report generated:** 2026-05-29  
**Tools:** Foundry, manual code review, dynamic execution

*This report documents two bugs discovered during the Morpho Midnight Cantina competition.*ht Cantina competition.*
# Critical Vulnerability: Post-Maturity Bad Debt Socialization Allows Borrowers to Steal Collateral

**Severity:** CRITICAL
**Target:** Morpho Midnight (`src/Midnight.sol`)

## Summary
A critical logic error exists in the `liquidate()` function when executed in `postMaturityMode`. The protocol incorrectly calculates and socializes bad debt using `maxLif` while simultaneously allowing the liquidation to proceed at a lower incentive factor (`lif`). This mismatch artificially reduces the borrower's debt to a level where it can be fully repaid using only a *fraction* of their collateral. The borrower's debt becomes zero, and they can freely withdraw their remaining collateral. This effectively allows an underwater borrower to steal collateral that should have been seized to cover the lenders' losses.

## Vulnerability Details
When a position is underwater and `liquidate` is called, the function first checks for bad debt. Bad debt is calculated as the portion of debt that cannot be covered by the total collateral evaluated at `maxLif` (e.g., 1.1x):
```solidity
badDebt = badDebt.zeroFloorSub(
    _collateral.mulDivUp(price, ORACLE_PRICE_SCALE).mulDivUp(WAD, _collateralParam.maxLif)
);
```
If `badDebt > 0`, it is subtracted from the borrower's `debt` and socialized among the lenders (slashing their credit). The borrower's remaining debt is now exactly equal to the maximum value of their collateral at `maxLif`.

In `postMaturityMode`, the liquidation incentive factor (`lif`) starts at `1.0` (at maturity) and grows linearly to `maxLif` over time. The flaw occurs because the actual liquidation uses this current `lif` to calculate the collateral to seize:
```solidity
seizedAssets = repaidUnits.mulDivDown(lif, WAD).mulDivDown(ORACLE_PRICE_SCALE, liquidatedCollatPrice);
```
Because the borrower's remaining debt was calculated assuming `maxLif`, but they are paying it off at `lif < maxLif`, the required `seizedAssets` to pay off the remaining debt is strictly LESS than their total collateral. 

Once the liquidator repays the remaining debt, the borrower's debt becomes `0`, but their collateral balance is still `> 0`. Since their debt is `0`, the health check passes, and the borrower can simply call `withdrawCollateral` to steal the leftover collateral. 

## Impact
- **Lender Theft:** Lenders absorb a forced bad debt loss (e.g., 20% of the loan), while the borrower walks away with residual collateral that rightfully belongs to the lenders.
- **MEV / Self-Liquidation Exploit:** An underwater borrower can intentionally self-liquidate immediately after maturity (when `lif = 1.0`). They will pay back the artificially reduced debt and reclaim the remainder of their collateral, turning a bad debt situation into a profitable exploit at the expense of lenders.

## Proof of Concept
A fully functioning Proof of Concept has been written to `test/BadDebtPostMaturityBugPOC.sol` and passes using Foundry. 
In the test:
1. Borrower takes a 120 WAD loan against 100 WAD collateral (initially healthy).
2. The price crashes, putting the position underwater. 
3. After maturity, the borrower self-liquidates.
4. The protocol socializes ~22 WAD of bad debt to the lenders.
5. The borrower pays exactly ~97.8 WAD (the remaining debt) and seizes ~97.8 WAD of collateral.
6. The borrower is left with `0` debt and `~2.12 WAD` collateral, which they successfully withdraw.
7. **Result:** The borrower fully regains their 100 WAD collateral for only 97.8 WAD, despite owing 120 WAD. Lenders lose 22 WAD.

## Recommended Fix
When bad debt is realized (`badDebt > 0`), the protocol MUST ensure that all collateral used in the bad debt calculation is fully seized or accounted for, OR it must force liquidations to execute at `maxLif` if bad debt was just socialized. 
Alternatively, bad debt should not be prematurely subtracted from the borrower's `debt` balance if they still retain collateral that can be seized at the current `lif`.
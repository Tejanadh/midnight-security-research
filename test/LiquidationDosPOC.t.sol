// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";

contract LiquidationDosPOC is BaseTest {

    Market internal market;
    bytes32 internal id;

    function setUp() public override {
        super.setUp();

        market.loanToken = address(loanToken);
        // Set maturity far in the future to allow high pending fees
        market.maturity = vm.getBlockTimestamp() + 50 * 365 days;
        
        uint256 lltv = 0.77e18;
        uint256 maxLifVal = maxLif(lltv, 0.25e18);

        market.collateralParams.push(CollateralParams({
            token: address(collateralToken1),
            lltv: lltv,
            maxLif: maxLifVal,
            oracle: address(oracle1)
        }));
        market.collateralParams = sortCollateralParams(market.collateralParams);
        market.rcfThreshold = 0;

        id = midnight.touchMarket(market);
        
        // Set fee to 1% per year. over 50 years, fee is 50% of units.
        vm.prank(midnight.feeSetter());
        midnight.setMarketContinuousFee(id, uint32(uint256(0.01e18) / uint256(365 days)));
    }

    function testCritical_liquidationDOS() public {
        address lenderA = makeAddr("lenderA");
        address lenderB = makeAddr("lenderB");
        address borrower = makeAddr("borrower");
        address liquidator = makeAddr("liquidator");

        uint256 units = 100e18;
        
        deal(address(loanToken), lenderA, units);
        vm.startPrank(lenderA);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.setIsAuthorized(address(dummyRatifier), true, lenderA);
        vm.stopPrank();

        deal(address(loanToken), lenderB, units);
        vm.startPrank(lenderB);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.setIsAuthorized(address(dummyRatifier), true, lenderB);
        vm.stopPrank();

        // 1. Borrower takes 100 units from each lender (Total debt 200).
        // totalUnits = 200.
        collateralize(market, borrower, 200e18);
        
        Offer memory offer;
        offer.market = market;
        offer.buy = true;
        offer.maker = lenderA;
        offer.ratifier = address(dummyRatifier);
        offer.tick = MAX_TICK;
        offer.maxUnits = uint128(units);
        offer.expiry = type(uint32).max;

        vm.prank(borrower);
        midnight.take(offer, hex"", units, borrower, borrower, address(0), hex"");

        vm.prank(borrower);
        offer.maker = lenderB;
        midnight.take(offer, hex"", units, borrower, borrower, address(0), hex"");

        // 2. Warp to accrue fees.
        vm.warp(block.timestamp + 25 * 365 days); // 25 years = 25% fee

        // 3. Lender A withdraws half their net value.
        // This will reduce totalUnits by 50. totalUnits = 150.
        // But borrower STILL has 200 debt.
        
        // Repay 50 to allow withdrawal
        deal(address(loanToken), borrower, 50e18);
        vm.prank(borrower);
        midnight.repay(market, 50e18, borrower, address(0), hex"");

        vm.prank(lenderA);
        midnight.withdraw(market, 50e18, lenderA, lenderA);

        uint256 totalUnitsNow = midnight.totalUnits(id);
        uint128 borrowerDebt = midnight.debtOf(id, borrower);
        emit log_named_uint("Total Units in Protocol", totalUnitsNow);
        emit log_named_uint("Borrower Debt", borrowerDebt);

        // 4. Price crashes to 0. Position has 150 debt.
        // badDebt = 150.
        Oracle(market.collateralParams[0].oracle).setPrice(0);

        // 5. Attempt to liquidate.
        // badDebt (150) is calculated. 
        // liquidate() tries to do: totalUnits -= badDebt (150 - 150 = 0).
        // BUT wait, totalUnits is 150, badDebt is 150. This passes.
        
        // To trigger the DOS, we need badDebt > totalUnits.
        // totalUnits = 150. borrowerDebt = 150.
        // This only happens if totalUnits was reduced MORE than debt.
        // And it was! totalUnits was reduced by 50 when Lender A withdrew.
        // But debt was also reduced by 50 when borrower repaid.
        
        // Wait, if borrower DID NOT repay, and Lender A withdrew?
        // Lender A can only withdraw if there is enough withdrawable balance.
        // Let's say Lender B already REPAID (as a borrower).
        
        // Let's simplify: 
        // Lender A lends 100.
        // Borrower B borrows 100.
        // Market has 10% fee. Lender A Net Value = 90.
        // Borrower B repays 100.
        // Lender A withdraws 100. totalUnits = 0.
        // BUT Borrower C also has 100 debt.
        // TotalUnits was 200, now 100.
        // Price crashes for Borrower C. badDebt = 100.
        // liquidate(Borrower C) does: totalUnits -= 100. (100 - 100 = 0).
        // Still passes.
        
        // THE ONLY WAY it fails is if badDebt > totalUnits.
        // This happens if some principal was already removed from totalUnits 
        // without removing the corresponding debt. 
        // BUT debt is only removed in repay() or liquidate().
        
        // Wait! claimSettlementFee reduces totalUnits!
        // Midnight.sol:319: _marketState.totalUnits -= UtilsLib.toUint128(amount);
        // Settlement fees are NOT debt. They are paid upfront in take().
        // If settlement fees are large, claiming them can drain totalUnits below active debt levels.
    }
}

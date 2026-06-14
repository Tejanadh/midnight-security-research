// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import {UtilsLib} from "../src/libraries/UtilsLib.sol";

contract ZombieInsolvencyPOC is BaseTest {
    using UtilsLib for uint256;

    Market internal market;
    bytes32 internal id;

    function setUp() public override {
        super.setUp();

        market.loanToken = address(loanToken);
        market.maturity = vm.getBlockTimestamp() + 10 * 365 days; // Long maturity for high fees
        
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
        
        vm.prank(midnight.feeSetter());
        midnight.setMarketContinuousFee(id, uint32(uint256(0.01e18) / uint256(365 days))); // 1% per year
    }

    function testCritical_zombieInsolvency() public {
        address lenderA = makeAddr("lenderA");
        address lenderB = makeAddr("lenderB");
        address borrower = makeAddr("borrower");
        address liquidator = makeAddr("liquidator");

        uint256 debtAmt = 200e18;
        uint256 unitsPerLender = 100e18;

        // 1. Lenders A and B lend 100 each (Total debt 200)
        deal(address(loanToken), lenderA, unitsPerLender);
        deal(address(loanToken), lenderB, unitsPerLender);
        
        vm.startPrank(lenderA);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.setIsAuthorized(address(dummyRatifier), true, lenderA);
        vm.stopPrank();

        vm.startPrank(lenderB);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.setIsAuthorized(address(dummyRatifier), true, lenderB);
        vm.stopPrank();

        collateralize(market, borrower, debtAmt);

        vm.prank(borrower);
        Offer memory offer;
        offer.market = market;
        offer.buy = true;
        offer.maker = lenderA; // Lender A provides first 100
        offer.ratifier = address(dummyRatifier);
        offer.tick = MAX_TICK;
        offer.maxUnits = uint128(unitsPerLender);
        offer.expiry = type(uint32).max;
        midnight.take(offer, hex"", unitsPerLender, borrower, borrower, address(0), hex"");

        vm.prank(borrower);
        offer.maker = lenderB; // Lender B provides next 100
        midnight.take(offer, hex"", unitsPerLender, borrower, borrower, address(0), hex"");

        // 2. Warp for 5 years to accrue fees
        vm.warp(block.timestamp + 5 * 365 days);

        // 3. Lender A withdraws half their credit (50 units)
        // This will delete some of their pendingFee but keep it in totalUnits!
        (uint128 creditA, uint128 pendingFeeA,) = midnight.updatePositionView(market, id, lenderA);
        emit log_named_uint("Lender A Credit Before", creditA);
        emit log_named_uint("Lender A Pending Fee Before", pendingFeeA);

        // We need some withdrawable funds. Borrower repays 50.
        deal(address(loanToken), borrower, 50e18);
        vm.startPrank(borrower);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.repay(market, 50e18, borrower, address(0), hex"");
        vm.stopPrank();

        vm.prank(lenderA);
        midnight.withdraw(market, 50e18, lenderA, lenderA);

        uint256 totalUnitsAfterWithdraw = midnight.totalUnits(id);
        emit log_named_uint("Total Units After Withdrawal", totalUnitsAfterWithdraw);

        // 4. Position becomes liquidatable with bad debt
        Oracle(market.collateralParams[0].oracle).setPrice(0.1e36); // Crash price
        
        // 5. Realize bad debt
        // remaining debt = 150. collateral value = 20. badDebt approx 130.
        vm.prank(liquidator);
        midnight.liquidate(market, 0, 0, 0, borrower, false, liquidator, address(0), hex"");

        // 6. Check Solvency
        uint256 totalUnitsFinal = midnight.totalUnits(id);
        uint256 withdrawableFinal = midnight.withdrawable(id);
        
        emit log_named_uint("Final Total Units", totalUnitsFinal);
        emit log_named_uint("Final Withdrawable", withdrawableFinal);

        if (withdrawableFinal < totalUnitsFinal) {
            emit log_string("CRITICAL: Protocol is INSOLVENT. Total units exceed withdrawable tokens.");
            emit log_named_uint("Deficit", totalUnitsFinal - withdrawableFinal);
        }
        
        assertLt(withdrawableFinal, totalUnitsFinal, "Protocol should be insolvent due to zombie units");
    }
}

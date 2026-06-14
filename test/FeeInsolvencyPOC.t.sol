// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";

contract FeeInsolvencyPOC is BaseTest {

    Market internal market;
    bytes32 internal id;

    function setUp() public override {
        super.setUp();

        market.loanToken = address(loanToken);
        market.maturity = vm.getBlockTimestamp() + 1000;
        market.collateralParams.push(CollateralParams({
            token: address(collateralToken1),
            lltv: 0.77e18,
            maxLif: maxLif(0.77e18, 0.25e18),
            oracle: address(oracle1)
        }));
        market.collateralParams = sortCollateralParams(market.collateralParams);
        market.rcfThreshold = 0;

        id = midnight.touchMarket(market);
        
        // Set a high continuous fee for demonstration: 10% per maturity period
        // The fee setter is the address(this) in BaseTest? Let's check who the feeSetter is.
    }

    function testCritical_feeInsolvency() public {
        uint256 maxContinuousFee = uint256(0.01e18) / uint256(365 days);
        
        // 1. Setup market with fee
        vm.prank(midnight.feeSetter());
        midnight.setMarketContinuousFee(id, maxContinuousFee); // 1% per year

        address attackerLender = makeAddr("attackerLender");
        address victimBorrower = makeAddr("victimBorrower");

        uint256 units = 100e18;
        
        // Lender needs loanToken to take buy offer
        deal(address(loanToken), attackerLender, 100e18);
        vm.startPrank(attackerLender);
        loanToken.approve(address(midnight), type(uint256).max);
        
        Offer memory offer;
        offer.market = market;
        offer.buy = true;
        offer.maker = attackerLender;
        offer.ratifier = address(dummyRatifier);
        offer.tick = MAX_TICK; // price = 1 WAD
        offer.maxUnits = uint128(units);
        offer.expiry = type(uint256).max;

        midnight.setIsAuthorized(address(dummyRatifier), true, attackerLender);
        vm.stopPrank();

        // 2. Borrower takes offer (borrows 100e18)
        collateralize(market, victimBorrower, 200e18);
        vm.prank(victimBorrower);
        midnight.take(offer, hex"", units, victimBorrower, victimBorrower, address(0), hex"");

        // 3. Warp for 10 years to accrue 10% fee (1% per year * 10 years)
        vm.warp(block.timestamp + 10 * 365 days);

        // 4. Borrower repays (funding withdrawable with 100e18)
        deal(address(loanToken), victimBorrower, units);
        vm.startPrank(victimBorrower);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.repay(market, units, victimBorrower, address(0), hex"");
        vm.stopPrank();

        // Check fee accrual
        (uint128 credit, uint128 pendingFee,) = midnight.updatePositionView(market, id, attackerLender);
        emit log_named_uint("Lender Credit", credit);
        emit log_named_uint("Lender Pending Fee", pendingFee);
        assertGt(pendingFee, 0, "Fee should have accrued");

        // 5. Fee claimer claims the fee
        address recipient = makeAddr("feeRecipient");
        uint256 feeToClaim = pendingFee;
        vm.prank(midnight.feeClaimer());
        midnight.claimContinuousFee(market, feeToClaim, recipient);
        
        emit log_named_uint("Tokens in contract", loanToken.balanceOf(address(midnight)));
        emit log_named_uint("Lender claimable", credit);

        // 6. Lender attempts to withdraw their FULL credit
        // This should fail because the fee claimer already took some of the backing tokens!
        vm.startPrank(attackerLender);
        vm.expectRevert(); // Should revert due to ERC20 transfer failure (insufficient balance)
        midnight.withdraw(market, credit, attackerLender, attackerLender);
        vm.stopPrank();
        
        emit log_string("CRITICAL: Lender cannot withdraw full credit because fees were claimed from the same pool.");
    }
}

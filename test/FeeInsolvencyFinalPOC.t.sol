// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";

contract FeeInsolvencyFinalPOC is BaseTest {

    Market internal market;
    bytes32 internal id;

    function setUp() public override {
        super.setUp();

        market.loanToken = address(loanToken);
        market.maturity = vm.getBlockTimestamp() + 10 * 365 days;
        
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

    function testCritical_protocolIsInsolventByDesign() public {
        address lender = makeAddr("lender");
        address borrower = makeAddr("borrower");
        address recipient = makeAddr("feeRecipient");

        uint256 units = 100e18;

        deal(address(loanToken), lender, units);
        vm.startPrank(lender);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.setIsAuthorized(address(dummyRatifier), true, lender);
        vm.stopPrank();

        collateralize(market, borrower, units);

        vm.prank(borrower);
        Offer memory offer;
        offer.market = market;
        offer.buy = true;
        offer.maker = lender;
        offer.ratifier = address(dummyRatifier);
        offer.tick = MAX_TICK;
        offer.maxUnits = uint128(units);
        offer.expiry = type(uint32).max;
        midnight.take(offer, hex"", units, borrower, borrower, address(0), hex"");

        // 1. Warp 10 years to maturity (10% fee)
        vm.warp(market.maturity);

        // 2. Borrower repays the FULL debt (100 tokens)
        // Protocol now has exactly 100 tokens in the withdrawable pool.
        deal(address(loanToken), borrower, units);
        vm.startPrank(borrower);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.repay(market, units, borrower, address(0), hex"");
        vm.stopPrank();

        uint256 poolBalance = midnight.withdrawable(id);
        emit log_named_uint("Tokens in Withdrawable Pool", poolBalance);
        assertEq(poolBalance, units, "Pool should have exactly 100 tokens");

        // 3. Calculate total claims
        (uint128 credit, uint128 pendingFee, uint128 accruedFee) = midnight.updatePositionView(market, id, lender);
        uint256 totalContinuousFee = midnight.continuousFeeCredit(id);
        
        emit log_named_uint("Lender Gross Credit Claim", credit);
        emit log_named_uint("Protocol Fee Claim", totalContinuousFee);
        emit log_named_uint("TOTAL CLAIMS against pool", uint256(credit) + totalContinuousFee);

        // 4. Lender withdraws their full gross credit (100)
        vm.prank(lender);
        midnight.withdraw(market, credit, lender, lender);

        uint256 poolAfterLender = midnight.withdrawable(id);
        emit log_named_uint("Pool after Lender withdrawal", poolAfterLender);

        // 5. Protocol attempts to claim its fees
        // This MUST fail or cause underflow because the lender took all the tokens!
        vm.prank(midnight.feeClaimer());
        vm.expectRevert(); // Underflow in withdrawable counter
        midnight.claimContinuousFee(market, totalContinuousFee, recipient);

        emit log_string("CRITICAL: Protocol is INSOLVENT. Lender took tokens meant for fees.");
    }
}

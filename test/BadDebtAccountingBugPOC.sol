// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import "forge-std/console.sol";

contract BadDebtAccountingBugPOC is BaseTest {
    function test_BadDebtAccounting() public {
        CollateralParams[] memory collaterals = new CollateralParams[](1);
        collaterals[0] = CollateralParams({
            token: address(collateralToken1),
            oracle: address(oracle1),
            lltv: LLTV_4,
            maxLif: _maxLif(LLTV_4, LIQUIDATION_CURSOR_LOW)
        });
        Market memory market = Market({
            loanToken: address(loanToken),
            collateralParams: collaterals,
            maturity: block.timestamp + 30 days,
            enterGate: address(0),
            liquidatorGate: address(0),
            rcfThreshold: 1e6
        });
        bytes32 marketId = midnight.toId(market);

        deal(address(loanToken), lender, 1000e18);
        vm.prank(lender);
        loanToken.approve(address(midnight), type(uint256).max);

        Offer memory offer = Offer({
            maker: lender,
            market: market,
            tick: 0,
            group: bytes32(0),
            start: uint32(block.timestamp),
            expiry: uint32(block.timestamp + 1 days),
            maxAssets: 0,
            maxUnits: type(uint256).max,
            buy: true,
            reduceOnly: false,
            receiverIfMakerIsSeller: lender,
            ratifier: address(dummyRatifier),
            callback: address(0),
            callbackData: ""
        });

        // Borrower takes offer
        deal(address(loanToken), borrower, 1000e18);
        deal(address(collateralToken1), borrower, 1000e18);
        vm.startPrank(borrower);
        loanToken.approve(address(midnight), type(uint256).max);
        collateralToken1.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(market, 0, 100e18, borrower);
        
        // Take 120 units -> creates bad debt
        midnight.take(offer, "", 120e18, borrower, borrower, address(0), "");
        vm.stopPrank();

        // Price crashes
        oracle1.setPrice(1e36); // 1:1

        // Let's create a *second* lender who lends AFTER the first one, but BEFORE liquidation
        address lender2 = address(0x2222);
        deal(address(loanToken), lender2, 1000e18);
        vm.startPrank(lender2);
        loanToken.approve(address(midnight), type(uint256).max);
        Offer memory offer2 = Offer({
            maker: lender2,
            market: market,
            tick: 0,
            group: bytes32(0),
            start: uint32(block.timestamp),
            expiry: uint32(block.timestamp + 1 days),
            maxAssets: 0,
            maxUnits: type(uint256).max,
            buy: true,
            reduceOnly: false,
            receiverIfMakerIsSeller: lender2,
            ratifier: address(dummyRatifier),
            callback: address(0),
            callbackData: ""
        });
        
        // Let's say borrower2 takes from lender2
        address borrower2 = address(0x3333);
        deal(address(collateralToken1), borrower2, 1000e18);
        vm.startPrank(borrower2);
        collateralToken1.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(market, 0, 100e18, borrower2);
        midnight.take(offer2, "", 50e18, borrower2, borrower2, address(0), "");
        vm.stopPrank();

        console.log("Total units before liquidation:", midnight.totalUnits(marketId));

        // Now liquidate the FIRST borrower to realize bad debt
        vm.warp(market.maturity + 1); // Post maturity
        
        // Calculate max_value = 100 * 1 / maxLif
        uint256 maxLif = _maxLif(LLTV_4, LIQUIDATION_CURSOR_LOW);
        uint256 expectedNewDebt = 120e18 - uint256(100e18 * 1e18) / maxLif;

        deal(address(loanToken), borrower, expectedNewDebt);
        vm.startPrank(borrower);
        loanToken.approve(address(midnight), type(uint256).max);
        midnight.liquidate(
            market,
            0,
            0, // seizedAssets
            expectedNewDebt, // repaidUnits
            borrower,
            true, // postMaturityMode
            borrower, // receiver
            address(0),
            ""
        );
        vm.stopPrank();

        console.log("Total units after liquidation:", midnight.totalUnits(marketId));
        console.log("Withdrawable:", midnight.withdrawable(marketId));
        
        // Let's check lender credits
        (uint128 credit1,,) = midnight.updatePositionView(market, marketId, lender);
        (uint128 credit2,,) = midnight.updatePositionView(market, marketId, lender2);

        console.log("Lender1 Credit:", credit1);
        console.log("Lender2 Credit:", credit2);
        
        console.log("Sum of credits:", uint256(credit1) + uint256(credit2));
        console.log("Sum credits + withdrawable:", uint256(credit1) + uint256(credit2) + midnight.withdrawable(marketId));
        
        uint256 borrower1Debt = midnight.debtOf(marketId, borrower);
        uint256 borrower2Debt = midnight.debtOf(marketId, borrower2);
        console.log("Borrower1 Debt:", borrower1Debt);
        console.log("Borrower2 Debt:", borrower2Debt);
        
        console.log("Total debt:", borrower1Debt + borrower2Debt);
        console.log("Total debt + total units:", borrower1Debt + borrower2Debt + midnight.totalUnits(marketId));
    }
}

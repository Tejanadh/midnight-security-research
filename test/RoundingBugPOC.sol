// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import "forge-std/console.sol";

contract RoundingBugPOC is BaseTest {
    function test_RoundingBug() public {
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

        // offer.buy = false: Maker wants to sell debt (receive assets, give units of credit)
        // Wait, offer.buy = false means maker is *seller*. Maker pays sellerAssets?
        // Let's check Midnight.sol:
        // (address buyer, address seller) = offer.buy ? (offer.maker, taker) : (taker, offer.maker);
        // So if offer.buy = false, maker is seller.
        Offer memory offer = Offer({
            maker: lender,
            market: market,
            tick: 0, // small price
            group: bytes32(0),
            start: uint32(block.timestamp),
            expiry: uint32(block.timestamp + 1 days),
            maxAssets: 0,
            maxUnits: type(uint256).max,
            buy: false, // Maker is seller
            reduceOnly: false,
            receiverIfMakerIsSeller: lender,
            ratifier: address(dummyRatifier),
            callback: address(0),
            callbackData: ""
        });

        // Taker (borrower) buys debt (receives credit, pays buyerAssets). Taker is buyer.
        // If offer.buy = false:
        // buyerAssets = units.mulDivUp(buyerPrice, WAD)
        // sellerAssets = units.mulDivUp(sellerPrice, WAD)
        
        deal(address(loanToken), borrower, 1000e18);
        vm.startPrank(borrower);
        loanToken.approve(address(midnight), type(uint256).max);

        // Let's test the precision loss by taking a small amount of units
        midnight.take(
            offer,
            "",
            1, // 1 wei unit
            borrower, // taker
            address(0),
            address(0),
            ""
        );
        vm.stopPrank();

        console.log("Debt of lender (seller):", midnight.debtOf(marketId, lender));
        console.log("Credit of borrower (buyer):", midnight.creditOf(marketId, borrower));
    }
}
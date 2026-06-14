// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";
import {MidnightBundles} from "../src/periphery/MidnightBundles.sol";
import {Take, CollateralWithdrawal, TokenPermit, PermitKind} from "../src/periphery/interfaces/IMidnightBundles.sol";

contract TakeAmountsBugPOC is BaseTest {
    MidnightBundles bundles;

    function setUp() public override {
        super.setUp();
        bundles = new MidnightBundles(address(midnight));
    }

    function test_TakeAmountsBug() public {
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

        // Set up offer with non-round price
        deal(address(loanToken), lender, 1000e18);
        vm.prank(lender);
        loanToken.approve(address(midnight), type(uint256).max);

        Offer memory offer = Offer({
            maker: lender,
            market: market,
            tick: 1, // Tick 1 gives a slightly non-round price. LN_ONE_PLUS_DELTA is small.
            group: bytes32(0),
            start: uint32(block.timestamp),
            expiry: uint32(block.timestamp + 1 days),
            maxAssets: 0,
            maxUnits: type(uint256).max,
            buy: false, // Taker is buyer, Maker is seller
            reduceOnly: false,
            receiverIfMakerIsSeller: lender,
            ratifier: address(dummyRatifier),
            callback: address(0),
            callbackData: ""
        });

        deal(address(loanToken), borrower, 1000e18);
        vm.startPrank(borrower);
        loanToken.approve(address(bundles), type(uint256).max);
        
        Take[] memory takes = new Take[](1);
        takes[0] = Take({
            offer: offer,
            units: type(uint256).max, // We just want targetBuyerAssets
            ratifierData: ""
        });
        
        CollateralWithdrawal[] memory cw = new CollateralWithdrawal[](0);
        
        // We want to fill exactly 100 loan tokens
        // Due to rounding, it might overfill and revert!
        bundles.buyWithAssetsTargetAndWithdrawCollateral(
            100, // targetBuyerAssets = 100 wei
            0,
            borrower,
            TokenPermit({kind: PermitKind.None, data: ""}),
            takes,
            cw,
            address(0),
            0,
            address(0)
        );
        vm.stopPrank();
    }
}
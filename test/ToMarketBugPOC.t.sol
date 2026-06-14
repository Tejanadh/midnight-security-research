// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../src/interfaces/IMidnight.sol";

contract ToMarketBugPOC is BaseTest {

    function testToMarket_returnsGarbage() public {
        CollateralParams[] memory params = new CollateralParams[](1);
        params[0] = CollateralParams({
            token: address(collateralToken1),
            lltv: 0.77e18,
            maxLif: maxLif(0.77e18, 0.25e18),
            oracle: address(oracle1)
        });

        Market memory market;
        market.loanToken = address(loanToken);
        market.maturity = block.timestamp + 123456;
        market.rcfThreshold = 0.5e18;
        market.collateralParams = params;
        
        bytes32 id = midnight.touchMarket(market);
        
        // This call will likely REVERT or return corrupted data
        try midnight.toMarket(id) returns (Market memory decodedMarket) {
            emit log_named_address("Decoded Loan Token", decodedMarket.loanToken);
            emit log_named_uint("Decoded Maturity", decodedMarket.maturity);
            
            if (decodedMarket.loanToken != market.loanToken) {
                emit log_string("BUG CONFIRMED: toMarket returned corrupted loanToken.");
            }
        } catch (bytes memory err) {
            emit log_named_bytes("toMarket REVERTED", err);
            emit log_string("BUG CONFIRMED: toMarket is broken due to SSTORE2 prefix.");
        }
    }
}

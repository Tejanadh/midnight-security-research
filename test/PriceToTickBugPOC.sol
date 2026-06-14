// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "forge-std/Test.sol";
import {TickLib} from "../src/libraries/TickLib.sol";

contract PriceToTickBugPOC is Test {
    function test_PriceToTick() public {
        uint256 price1 = TickLib.tickToPrice(100);
        uint256 price2 = TickLib.tickToPrice(1000);
        
        console.log("Tick 100 price:", price1);
        console.log("Tick 1000 price:", price2);
        
        // Try to reverse price2 to tick
        uint256 tick = TickLib.priceToTick(price2, 1);
        console.log("Reversed tick:", tick);
    }
}
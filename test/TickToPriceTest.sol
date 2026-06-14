// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "forge-std/Test.sol";
import {TickLib} from "../src/libraries/TickLib.sol";

contract TickToPriceTest is Test {
    function testTick() public {
        uint256 price = TickLib.tickToPrice(1);
        console.log("Price:", price);
    }
}
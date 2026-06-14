// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "./BaseTest.sol";
import {TickLib, MAX_TICK} from "../src/libraries/TickLib.sol";

contract PriceCheck is BaseTest {
    function testSmallestPrice() public {
        uint256 p0 = TickLib.tickToPrice(0);
        emit log_named_uint("Price at Tick 0", p0);
    }
}

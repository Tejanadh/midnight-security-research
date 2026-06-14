// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.0;

import "forge-std/Test.sol";
import {Authorization, AUTHORIZATION_TYPEHASH} from "../src/periphery/interfaces/IEcrecoverAuthorizer.sol";

contract EIP712EncodeTest is Test {
    function testEncode() public {
        Authorization memory auth = Authorization({
            authorizer: address(1),
            authorized: address(2),
            isAuthorized: true,
            nonce: 3,
            deadline: 4
        });
        
        bytes memory enc1 = abi.encode(AUTHORIZATION_TYPEHASH, auth);
        bytes memory enc2 = abi.encode(AUTHORIZATION_TYPEHASH, auth.authorizer, auth.authorized, auth.isAuthorized, auth.nonce, auth.deadline);
        
        assertEq(enc1, enc2);
    }
}
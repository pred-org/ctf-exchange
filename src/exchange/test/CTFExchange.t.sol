// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import {
    Order, OrderIntent, Side, MatchType, OrderStatus, SignatureType, Intent, ORDER_TYPEHASH
} from "exchange/libraries/OrderStructs.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

contract CTFExchangeTest is BaseExchangeTest {
    function testSetup() public {
        assertTrue(exchange.isAdmin(admin));
        assertTrue(exchange.isOperator(admin));
        assertFalse(exchange.isAdmin(brian));
        assertFalse(exchange.isOperator(brian));
    }

    function testAuth() public {
        vm.expectEmit(true, true, true, true);
        emit NewAdmin(henry, admin);
        emit NewOperator(henry, admin);

        vm.startPrank(admin);
        exchange.addAdmin(henry);
        exchange.addOperator(henry);
        vm.stopPrank();

        assertTrue(exchange.isOperator(henry));
        assertTrue(exchange.isAdmin(henry));
    }

    function testAuthRemoveAdmin() public {
        vm.expectEmit(true, true, true, true);
        emit RemovedAdmin(henry, admin);
        emit RemovedOperator(henry, admin);

        vm.startPrank(admin);
        exchange.removeAdmin(henry);
        exchange.removeOperator(henry);
        vm.stopPrank();

        assertFalse(exchange.isAdmin(henry));
        assertFalse(exchange.isOperator(henry));
    }

    function testAuthNotAdmin() public {
        vm.expectRevert(NotAdmin.selector);
        exchange.addAdmin(address(1));
    }

    function testAuthRenounce() public {
        // Non admin cannot renounce
        vm.expectRevert(NotAdmin.selector);
        vm.prank(address(12));
        exchange.renounceAdminRole();

        assertTrue(exchange.isAdmin(admin));
        assertTrue(exchange.isOperator(admin));

        // Successfully renounces the admin role
        vm.prank(admin);
        exchange.renounceAdminRole();
        assertFalse(exchange.isAdmin(admin));
        assertTrue(exchange.isOperator(admin));

        // Successfully renounces the operator role
        vm.prank(admin);
        exchange.renounceOperatorRole();
        assertFalse(exchange.isOperator(admin));
    }

    function testPause() public {
        vm.expectEmit(true, true, true, false);
        emit TradingPaused(admin);

        vm.prank(admin);
        exchange.pauseTrading();

        _mintTestTokens(bob, address(exchange), 1_000_000_000);
        _mintTestTokens(carla, address(exchange), 1_000_000_000);

        OrderIntent memory order = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        (OrderIntent[] memory makerOrders, uint256[] memory fillAmounts) = _carlaSellsYes();

        vm.expectRevert(Paused.selector);
        vm.prank(carla);
        _match(order, makerOrders, 50_000_000, fillAmounts);

        vm.expectEmit(true, true, true, true);
        emit TradingUnpaused(admin);

        vm.prank(admin);
        exchange.unpauseTrading();

        // Order can be filled after unpausing
        vm.prank(carla);
        _match(order, makerOrders, 50_000_000, fillAmounts);
        emit OrderFilled(exchange.hashOrder(order.order), bob, carla, 0, yes, 50_000_000, 100_000_000, 0);
    }

    function testRegisterToken(uint256 _token0, uint256 _token1, uint256 _conditionId, bytes32 _questionId) public {
        vm.assume(
            _token0 != yes && _token0 != no && _token1 != yes && _token1 != no && _token1 != _token0 && _token0 > 0
                && _token1 > 0
        );
        bytes32 tokenConditionId = bytes32(_conditionId);

        vm.expectEmit(true, true, true, false);
        emit TokenRegistered(_token0, _token1, tokenConditionId);
        emit TokenRegistered(_token1, _token0, tokenConditionId);
        vm.prank(admin);
        exchange.registerToken(_token0, _token1, tokenConditionId, _questionId);

        assertEq(exchange.getComplement(_token0), _token1);
        assertEq(exchange.getComplement(_token1), _token0);
        assertEq(exchange.getConditionId(_token0), tokenConditionId);
    }

    function testRegisterTokenRevertCases() public {
        vm.startPrank(admin);
        vm.expectRevert(InvalidTokenId.selector);
        exchange.registerToken(0, 0, bytes32(0), bytes32(0));

        vm.expectRevert(AlreadyRegistered.selector);
        exchange.registerToken(no, yes, bytes32(0), bytes32(0));
    }

    // TODO: Need to update the expected hash for new order struct
    // function testHashOrder() public {
    //     OrderIntent memory order = _createOrder(bob, 1, 50_000_000, 100_000_000, Side.BUY);

    //     bytes32 expectedHash = 0xea9d5909ecf95a08c9906dc3cfafa62ca6b505f5e1c37c33e0d01099c0565c8f;

    //     assertEq(exchange.hashOrder(order.order), expectedHash);
    // }

    function testValidate() public {
        OrderIntent memory order = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        exchange.validateOrder(order);
    }

    function testValidateInvalidSig() public {
        OrderIntent memory order = _createOrder(bob, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        // Incorrect signature(note: signed by carla)
        order.order.signature = _signMessage(carlaPK, exchange.hashOrder(order.order));
        vm.expectRevert(InvalidSignature.selector);
        exchange.validateOrder(order);
    }

    function testValidateInvalidSigLength() public {
        OrderIntent memory order = _createOrder(bob, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        order.order.signature = hex"";
        vm.expectRevert("ECDSA: invalid signature length");
        exchange.validateOrder(order);
    }

    function testValidateInvalidNonce() public {
        OrderIntent memory order = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        vm.prank(bob);
        exchange.incrementNonce();
        vm.expectRevert(InvalidNonce.selector);
        exchange.validateOrder(order);

        order.order.nonce = 1;
        order.order.signature = _signMessage(bobPK, exchange.hashOrder(order.order));
        exchange.validateOrder(order);
    }

    function testValidateInvalidSignerMaker() public {
        OrderIntent memory order = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        // For EOA signature type, signer and maker MUST be the same
        order.order.maker = carla;
        order.order.signatureType = SignatureType.EOA;
        order.order.signature = _signMessage(bobPK, exchange.hashOrder(order.order));

        vm.expectRevert(InvalidSignature.selector);
        exchange.validateOrder(order);
    }

    function testValidateInvalidExpiration() public {
        OrderIntent memory order = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        vm.warp(block.timestamp + 1000);
        order.order.expiration = 50;
        vm.expectRevert(OrderExpired.selector);
        exchange.validateOrder(order);
    }

    function testValidateDuplicateOrder() public {
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        _mintTestTokens(bob, address(exchange), 1_000_000_000);
        _mintTestTokens(carla, address(exchange), 1_000_000_000);
        (OrderIntent[] memory makerOrders, uint256[] memory fillAmounts) = _carlaSellsYes();

        vm.prank(admin);
        _match(buy, makerOrders, 50_000_000, fillAmounts);

        // attempting to fill the fully filled taker order again reverts
        vm.expectRevert(OrderFilledOrCancelled.selector);
        vm.prank(admin);
        _match(buy, makerOrders, 50_000_000, fillAmounts);
    }

    function test_orderTypehash_hasNoFeeRateBps() public {
        assertEq(
            ORDER_TYPEHASH,
            keccak256(
                "Order(uint256 salt,address maker,address signer,address taker,uint256 price,uint256 quantity,uint256 expiration,uint256 nonce,bytes32 questionId,uint8 intent,uint8 signatureType)"
            )
        );
    }

    /// An order signed over the previous typehash (which carried feeRateBps) must never verify.
    function test_oldTypehashSignature_rejected() public {
        OrderIntent memory order = _createOrder(bob, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        bytes32 oldTypehash = keccak256(
            "Order(uint256 salt,address maker,address signer,address taker,uint256 price,uint256 quantity,uint256 expiration,uint256 nonce,bytes32 questionId,uint256 feeRateBps,uint8 intent,uint8 signatureType)"
        );
        Order memory o = order.order;
        bytes32 structHash = keccak256(
            abi.encode(
                oldTypehash,
                o.salt,
                o.maker,
                o.signer,
                o.taker,
                o.price,
                o.quantity,
                o.expiration,
                o.nonce,
                o.questionId,
                uint256(0),
                o.intent,
                o.signatureType
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", exchange.domainSeparator(), structHash));
        order.order.signature = _signMessage(bobPK, digest);

        vm.expectRevert(InvalidSignature.selector);
        exchange.validateOrder(order);
    }

    /// fillOrder, fillOrders and setFeeRatio no longer exist on the exchange.
    function test_removedSelectorsAbsent() public {
        bytes memory code = address(exchange).code;
        assertFalse(_codeHasPush4(code, 0x5d2c8deb), "fillOrder present");
        assertFalse(_codeHasPush4(code, 0x6d231797), "fillOrders present");
        assertFalse(_codeHasPush4(code, 0x19f4ff2f), "setFeeRatio present");
    }

    function testCancelOrder(uint256 makerAmount, uint256 takerAmount, uint256 tokenId) public {
        vm.assume(tokenId > 0);

        OrderIntent memory order = _createAndSignOrder(bobPK, tokenId, makerAmount, takerAmount, Side.BUY, questionID, Intent.LONG);
        bytes32 orderHash = exchange.hashOrder(order.order);

        vm.expectEmit(true, true, true, true);
        emit OrderCancelled(orderHash);
        vm.prank(bob);
        exchange.cancelOrder(order.order);
    }

    function testCancelOrders(uint256 makerAmount, uint256 takerAmount, uint256 tokenId) public {
        vm.assume(tokenId > 0);

        OrderIntent memory o1 = _createAndSignOrder(bobPK, tokenId, makerAmount, takerAmount, Side.BUY, questionID, Intent.LONG);
        bytes32 o1Hash = exchange.hashOrder(o1.order);

        OrderIntent memory o2 = _createAndSignOrder(bobPK, tokenId, makerAmount, takerAmount, Side.SELL, questionID, Intent.SHORT);
        bytes32 o2Hash = exchange.hashOrder(o2.order);

        OrderIntent[] memory orders = new OrderIntent[](2);
        orders[0] = o1;
        orders[1] = o2;

        vm.expectEmit(true, true, true, true);
        emit OrderCancelled(o1Hash);
        emit OrderCancelled(o2Hash);

        vm.prank(bob);
        exchange.cancelOrders(orders);
    }

    function testCancelOrderNotOwner() public {
        OrderIntent memory order = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        vm.expectRevert(NotOwner.selector);
        vm.prank(carla);
        exchange.cancelOrder(order.order);
    }

    function testCancelOrderOrderFilledOrCancelled() public {
        _mintTestTokens(bob, address(exchange), 1_000_000_000);
        _mintTestTokens(carla, address(exchange), 1_000_000_000);

        OrderIntent memory order = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        (OrderIntent[] memory makerOrders, uint256[] memory fillAmounts) = _carlaSellsYes();
        vm.prank(carla);
        _match(order, makerOrders, 50_000_000, fillAmounts);

        vm.expectRevert(OrderFilledOrCancelled.selector);
        vm.prank(bob);
        exchange.cancelOrder(order.order);
    }

    function testCancelOrderNonExistent() public {
        OrderIntent memory order = _createAndSignOrder(bobPK, 1, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        // Cancelling a new order is valid, the order will now be unfillable
        vm.prank(bob);
        exchange.cancelOrder(order.order);

        OrderStatus memory status = exchange.getOrderStatus(exchange.hashOrder(order.order));
        assertTrue(status.isFilledOrCancelled);
        assertEq(status.remaining, 0);

        vm.expectRevert(OrderFilledOrCancelled.selector);
        vm.prank(bob);
        exchange.cancelOrder(order.order);
    }

    // function testIntentValidation() public {
    //     // Test SHORT intent with BUY side and NO token - should fail if user holds YES token
    //     OrderIntent memory shortBuyNoOrder = _createOrder(bob, no, 50_000_000, 100_000_000, Side.BUY);
    //     shortBuyNoOrder.order.intent = Intent.SHORT;
    //     shortBuyNoOrder.order.signature = _signMessage(bobPK, exchange.hashOrder(shortBuyNoOrder.order));

    //     // Give bob some YES tokens (conflicting token)
    //     _mintSpecificToken(bob, yes, 10_000_000);
        
    //     // Should revert because bob holds YES tokens while trying to SHORT BUY NO tokens
    //     vm.expectRevert(UserHoldsConflictingToken.selector);
    //     vm.prank(carla);
    //     exchange.fillOrder(shortBuyNoOrder, 50_000_000);

    //     // Remove bob's YES tokens
    //     vm.prank(bob);
    //     IERC1155(address(ctf)).safeTransferFrom(bob, address(0), yes, 10_000_000, "");

    //     // Now should succeed
    //     vm.prank(carla);
    //     exchange.fillOrder(shortBuyNoOrder, 50_000_000);
    // }

    // function testIntentValidationLongIntent() public {
    //     // Test LONG intent with BUY side and YES token - should fail if user holds NO token
    //     OrderIntent memory longBuyYesOrder = _createOrder(bob, yes, 50_000_000, 100_000_000, Side.BUY);
    //     longBuyYesOrder.order.intent = Intent.LONG;
    //     longBuyYesOrder.order.signature = _signMessage(bobPK, exchange.hashOrder(longBuyYesOrder.order));

    //     // Give bob some NO tokens (conflicting token)
    //     _mintSpecificToken(bob, no, 10_000_000);
        
    //     // Should revert because bob holds NO tokens while trying to LONG BUY YES tokens
    //     vm.expectRevert(UserHoldsConflictingToken.selector);
    //     vm.prank(carla);
    //     exchange.fillOrder(longBuyYesOrder, 50_000_000);

    //     // Remove bob's NO tokens
    //     vm.prank(bob);
    //     IERC1155(address(ctf)).safeTransferFrom(bob, address(0), no, 10_000_000, "");

    //     // Now should succeed
    //     vm.prank(carla);
    //     exchange.fillOrder(longBuyYesOrder, 50_000_000);
    // }

    // function testIntentValidationShortSell() public {
    //     // Test SHORT intent with SELL side and YES token - should fail if user holds NO token
    //     OrderIntent memory shortSellYesOrder = _createOrder(bob, yes, 50_000_000, 100_000_000, Side.SELL);
    //     shortSellYesOrder.order.intent = Intent.SHORT;
    //     shortSellYesOrder.order.signature = _signMessage(bobPK, exchange.hashOrder(shortSellYesOrder.order));

    //     // Give bob some NO tokens (conflicting token)
    //     _mintSpecificToken(bob, no, 10_000_000);
        
    //     // Should revert because bob holds NO tokens while trying to SHORT SELL YES tokens
    //     vm.expectRevert(UserHoldsConflictingToken.selector);
    //     vm.prank(carla);
    //     exchange.fillOrder(shortSellYesOrder, 50_000_000);

    //     // Remove bob's NO tokens
    //     vm.prank(bob);
    //     IERC1155(address(ctf)).safeTransferFrom(bob, address(0), no, 10_000_000, "");

    //     // Now should succeed
    //     vm.prank(carla);
    //     exchange.fillOrder(shortSellYesOrder, 50_000_000);
    // }

    // function testIntentValidationLongSell() public {
    //     // Test LONG intent with SELL side and NO token - should fail if user holds YES token
    //     OrderIntent memory longSellNoOrder = _createOrder(bob, no, 50_000_000, 100_000_000, Side.SELL);
    //     longSellNoOrder.order.intent = Intent.LONG;
    //     longSellNoOrder.order.signature = _signMessage(bobPK, exchange.hashOrder(longSellNoOrder.order));

    //     // Give bob some YES tokens (conflicting token)
    //     _mintSpecificToken(bob, yes, 10_000_000);
        
    //     // Should revert because bob holds YES tokens while trying to LONG SELL NO tokens
    //     vm.expectRevert(UserHoldsConflictingToken.selector);
    //     vm.prank(carla);
    //     exchange.fillOrder(longSellNoOrder, 50_000_000);

    //     // Remove bob's YES tokens
    //     vm.prank(bob);
    //     IERC1155(address(ctf)).safeTransferFrom(bob, address(0), yes, 10_000_000, "");

    //     // Now should succeed
    //     vm.prank(carla);
    //     exchange.fillOrder(longSellNoOrder, 50_000_000);
    // }

    // function testIntentValidationNoConflicts() public {
    //     // Test that orders without conflicting tokens succeed
    //     OrderIntent memory shortBuyNoOrder = _createOrder(bob, no, 50_000_000, 100_000_000, Side.BUY);
    //     shortBuyNoOrder.order.intent = Intent.SHORT;
    //     shortBuyNoOrder.order.signature = _signMessage(bobPK, exchange.hashOrder(shortBuyNoOrder.order));

    //     // Bob has no conflicting tokens, so this should succeed
    //     vm.prank(carla);
    //     exchange.fillOrder(shortBuyNoOrder, 50_000_000);

    //     // Verify the order was filled
    //     OrderStatus memory status = exchange.getOrderStatus(exchange.hashOrder(shortBuyNoOrder.order));
    //     assertTrue(status.isFilledOrCancelled);
    // }

    /// @dev Carla's SELL of 100 YES at 0.50, sized to fully fill a 50 USDC BUY.
    function _carlaSellsYes() internal returns (OrderIntent[] memory makerOrders, uint256[] memory fillAmounts) {
        makerOrders = new OrderIntent[](1);
        makerOrders[0] = _createAndSignOrder(carlaPK, yes, 100_000_000, 50_000_000, Side.SELL, questionID, Intent.SHORT);
        fillAmounts = new uint256[](1);
        fillAmounts[0] = 100_000_000;

        // Let the exchange move tokens it holds through the ExtendedCTF wrapper (same as MatchOrders.t.sol setUp)
        address baseCtf = address(ExtendedCTF(address(ctf)).baseCTF());
        vm.prank(address(exchange));
        IERC1155(baseCtf).setApprovalForAll(address(ctf), true);
    }
}

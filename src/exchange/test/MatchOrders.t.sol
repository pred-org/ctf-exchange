// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

import { Order, OrderIntent, Side, MatchType, OrderStatus, Intent } from "exchange/libraries/OrderStructs.sol";

contract MatchOrdersTest is BaseExchangeTest {
    function setUp() public override {
        super.setUp();
        _mintTestTokens(bob, address(exchange), 20_000_000_000);
        _mintTestTokens(carla, address(exchange), 20_000_000_000);
        
        // Approve ExtendedCTF on base CTF contract for the exchange
        // This allows the exchange to transfer tokens from itself to users
        // We impersonate the exchange to set the approval
        vm.startPrank(address(exchange));
        IERC1155(address(ExtendedCTF(address(ctf)).baseCTF())).setApprovalForAll(address(ctf), true);
        vm.stopPrank();
    }

    function testMatchTypeComplementary() public {
        // Init a match with a yes buy against a list of yes sells
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 60_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        OrderIntent memory sellA = _createAndSignOrder(carlaPK, yes, 50_000_000, 25_000_000, Side.SELL, questionID, Intent.SHORT);
        OrderIntent memory sellB = _createAndSignOrder(carlaPK, yes, 100_000_000, 50_000_000, Side.SELL, questionID, Intent.SHORT);
        OrderIntent[] memory makerOrders = new OrderIntent[](2);
        makerOrders[ 0] = sellA;
        makerOrders[ 1] = sellB;

        uint256[] memory fillAmounts = new uint256[](2);
        fillAmounts[ 0] = 50_000_000;
        fillAmounts[ 1] = 70_000_000;

        checkpointCollateral(carla);
        checkpointCTF(bob, yes);

        // Check fill events
        // First maker order is filled completely
        vm.expectEmit(true, true, true, false);
        emit OrderFilled(exchange.hashOrder(sellA.order), carla, bob, yes, 0, 50_000_000, 25_000_000, 0);

        // Second maker order is partially filled
        vm.expectEmit(true, true, true, false);
        emit OrderFilled(exchange.hashOrder(sellB.order), carla, bob, yes, 0, 70_000_000, 35_000_000, 0);

        // The taker order is filled completely
        vm.expectEmit(true, true, true, false);
        emit OrderFilled(exchange.hashOrder(buy.order), bob, address(exchange), 0, yes, 60_000_000, 120_000_000, 0);

        vm.expectEmit(true, true, true, false);
        emit OrdersMatched(exchange.hashOrder(buy.order), bob, 0, yes, 60_000_000, 120_000_000);

        vm.prank(admin);
        _match(buy, makerOrders, 60_000_000, fillAmounts);

        // Ensure balances have been updated post match
        assertCollateralBalance(carla, 60_000_000);
        assertCTFBalance(bob, yes, 120_000_000);

        // Ensure onchain state for orders is as expected
        bytes32 buyHash = exchange.hashOrder(buy.order);
        assertEq(exchange.getOrderStatus(buyHash).remaining, 0);
        assertTrue(exchange.getOrderStatus(buyHash).isFilledOrCancelled);
    }

    function testMatchTypeMint() public {
        // Init Match with YES buy against a YES sell and a NO buy
        // To match the YES buy with the NO buy, CTF Exchange will MINT new Outcome tokens using it's collateral
        // balance. Then will fill the YES buy and NO buy with the resulting Outcome tokens
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 60_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        OrderIntent memory yesSell = _createAndSignOrder(carlaPK, yes, 50_000_000, 25_000_000, Side.SELL, questionID, Intent.SHORT);
        OrderIntent memory noBuy = _createAndSignOrder(carlaPK, no, 16_000_000, 40_000_000, Side.BUY, questionID, Intent.SHORT);
        OrderIntent[] memory makerOrders = new OrderIntent[](2);
        makerOrders[0] = yesSell;
        makerOrders[1] = noBuy;

        uint256[] memory fillAmounts = new uint256[](2);
        fillAmounts[0] = 50_000_000;
        fillAmounts[1] = 16_000_000;

        uint256 takerOrderFillAmount = 49_000_000;

        checkpointCollateral(carla);
        checkpointCTF(bob, yes);
        checkpointCTF(carla, no);

        vm.prank(admin);
        _match(buy, makerOrders, takerOrderFillAmount, fillAmounts);

        // Ensure balances have been updated post match
        assertCTFBalance(bob, yes, 90_000_000);

        assertCollateralBalance(carla, 9_000_000);
        assertCTFBalance(carla, no, 40_000_000);

        // Ensure onchain state for orders is as expected
        // The taker order is partially filled
        // For BUY orders, remaining is in taker amount terms, and the amount used rounds up
        // Filled 49M maker amount = 49M * 100M / 60M = 81,666,666.67 taker amount, used as 81,666,667
        // Remaining = 100M - 81,666,667 = 18,333,333
        uint256 expectedUsed = (takerOrderFillAmount * buy.takerAmount + buy.makerAmount - 1) / buy.makerAmount;
        uint256 expectedRemaining = buy.takerAmount - expectedUsed;
        assertEq(exchange.getOrderStatus(exchange.hashOrder(buy.order)).remaining, expectedRemaining);
        assertFalse(exchange.getOrderStatus(exchange.hashOrder(buy.order)).isFilledOrCancelled);

        // The maker orders get completely filled
        assertEq(exchange.getOrderStatus(exchange.hashOrder(yesSell.order)).remaining, 0);
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(yesSell.order)).isFilledOrCancelled);

        assertEq(exchange.getOrderStatus(exchange.hashOrder(noBuy.order)).remaining, 0);
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(noBuy.order)).isFilledOrCancelled);
    }

    function testMatchTypeMerge() public {
        // Init Match with YES sell against a NO sell and a Yes buy
        // To match the YES sell with the NO sell, CTF Exchange will MERGE Outcome tokens into collateral
        // Then will fill the YES sell and the NO sell with the resulting collateral
        OrderIntent memory yesSell = _createAndSignOrder(bobPK, yes, 100_000_000, 60_000_000, Side.SELL, questionID, Intent.SHORT);

        OrderIntent memory noSell = _createAndSignOrder(carlaPK, no, 75_000_000, 30_000_000, Side.SELL, questionID, Intent.LONG);

        OrderIntent memory yesBuy = _createAndSignOrder(carlaPK, yes, 24_000_000, 40_000_000, Side.BUY, questionID, Intent.LONG);
        OrderIntent[] memory makerOrders = new OrderIntent[](2);
        makerOrders[0] = noSell;
        makerOrders[1] = yesBuy;

        uint256[] memory fillAmounts = new uint256[](2);
        fillAmounts[0] = 75_000_000;
        fillAmounts[1] = 15_000_000;

        uint256 takerOrderFillAmount = 100_000_000;

        checkpointCollateral(bob);

        checkpointCTF(carla, yes);
        checkpointCollateral(carla);

        vm.prank(admin);
        _match(yesSell, makerOrders, takerOrderFillAmount, fillAmounts);

        // Ensure balances have been updated post match
        assertCollateralBalance(bob, 60_000_000);

        assertCTFBalance(carla, yes, 25_000_000);
        assertCollateralBalance(carla, 15_000_000);

        // Ensure onchain state for orders is as expected
        // The taker order is fully filled
        assertEq(exchange.getOrderStatus(exchange.hashOrder(yesSell.order)).remaining, 0);
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(yesSell.order)).isFilledOrCancelled);

        // The first maker order gets completely filled
        assertEq(exchange.getOrderStatus(exchange.hashOrder(noSell.order)).remaining, 0);
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(noSell.order)).isFilledOrCancelled);

        // The second maker order is partially filled
        // For BUY orders, remaining is in taker amount terms
        // Filled 15M maker amount = 15M * 40M / 24M = 25M taker amount
        // Remaining = 40M - 25M = 15M
        uint256 yesBuyTaking = fillAmounts[1] * yesBuy.takerAmount / yesBuy.makerAmount;
        uint256 yesBuyRemaining = yesBuy.takerAmount - yesBuyTaking;
        assertEq(exchange.getOrderStatus(exchange.hashOrder(yesBuy.order)).remaining, yesBuyRemaining);
        assertFalse(exchange.getOrderStatus(exchange.hashOrder(yesBuy.order)).isFilledOrCancelled);
    }

    function testMatchTypeComplementaryFuzz(uint128 fillAmount) public {
        uint256 makerAmount = 50_000_000;
        uint256 takerAmount = 100_000_000;

        vm.assume(fillAmount > 0 && fillAmount <= makerAmount);

        // Init a match with a yes buy against a yes sell
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, makerAmount, takerAmount, Side.BUY, questionID, Intent.LONG);
        OrderIntent memory sell =
            _createAndSignOrder(carlaPK, yes, takerAmount, makerAmount, Side.SELL, questionID, Intent.SHORT);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = sell;

        uint256[] memory fillAmounts = new uint256[](1);
        uint256 makerFillAmount = _getTakingAmount(fillAmount, makerAmount, takerAmount);
        fillAmounts[0] = makerFillAmount;

        checkpointCollateral(carla);
        checkpointCTF(bob, yes);

        vm.prank(admin);
        _match(buy, makerOrders, fillAmount, fillAmounts);

        // Ensure balances have been updated post match
        assertCollateralBalance(carla, fillAmount);
        assertGe(getCTFBalance(bob, yes), makerFillAmount);
    }

    function testMatchTypeMintFuzz(uint128 fillAmount) public {
        uint256 makerAmount = 50_000_000;
        uint256 takerAmount = 100_000_000;

        vm.assume(fillAmount > 0 && fillAmount <= makerAmount);

        // Init a match with a YES buy against a NO buy
        OrderIntent memory yesBuy =
            _createAndSignOrder(bobPK, yes, makerAmount, takerAmount, Side.BUY, questionID, Intent.LONG);

        OrderIntent memory noBuy =
            _createAndSignOrder(carlaPK, no, makerAmount, takerAmount, Side.BUY, questionID, Intent.SHORT);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = noBuy;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = fillAmount;

        uint256 taking = _getTakingAmount(fillAmount, makerAmount, takerAmount);

        checkpointCTF(carla, no);
        checkpointCTF(bob, yes);

        vm.prank(admin);
        _match(yesBuy, makerOrders, fillAmount, fillAmounts);

        // Ensure balances have been updated post match
        assertCTFBalance(carla, no, taking);
        assertCTFBalance(bob, yes, taking);
    }

    function testMatchTypeMergeFuzz(uint128 fillAmount) public {
        uint256 makerAmount = 100_000_000;
        uint256 takerAmount = 50_000_000;

        vm.assume(fillAmount > 0 && fillAmount <= makerAmount);

        // Init a match with a YES sell against a NO sell
        OrderIntent memory yesSell =
            _createAndSignOrder(bobPK, yes, makerAmount, takerAmount, Side.SELL, questionID, Intent.SHORT);

        OrderIntent memory noSell =
            _createAndSignOrder(carlaPK, no, makerAmount, takerAmount, Side.SELL, questionID, Intent.LONG);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = noSell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = fillAmount;
        uint256 taking = _getTakingAmount(fillAmount, makerAmount, takerAmount);

        checkpointCollateral(carla);
        checkpointCollateral(bob);

        vm.prank(admin);
        _match(yesSell, makerOrders, fillAmount, fillAmounts);

        // Ensure balances have been updated post match
        assertCollateralBalance(carla, taking);
        assertGe(usdc.balanceOf(bob), taking);
    }

    function testTakerRefund() public {
        // Init match with takerFillAmount >> amount needed to fill the maker orders
        // The excess tokens should be refunded to the taker
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        OrderIntent memory sell = _createAndSignOrder(carlaPK, yes, 100_000_000, 40_000_000, Side.SELL, questionID, Intent.SHORT);
        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = sell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 100_000_000;

        // If fill amount is miscalculated, refund the caller any leftover tokens
        // In this test, 40 USDC is needed to fill the sell.
        // The Exchange will refund the taker order maker 10 USDC
        uint256 takerFillAmount = 50_000_000;
        uint256 expectedRefund = 10_000_000;

        vm.expectEmit(true, true, true, false);
        // Assert the refund transfer to the taker order maker
        emit Transfer(address(exchange), bob, expectedRefund);

        vm.prank(admin);
        _match(buy, makerOrders, takerFillAmount, fillAmounts);
    }

    function testNotCrossingSells() public {
        // 60c YES sell
        OrderIntent memory yesSell = _createAndSignOrder(bobPK, yes, 100_000_000, 60_000_000, Side.SELL, questionID, Intent.SHORT);

        // 60c NO sell
        OrderIntent memory noSell = _createAndSignOrder(carlaPK, no, 100_000_000, 60_000_000, Side.SELL, questionID, Intent.LONG);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = noSell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 100_000_000;

        uint256 takerOrderFillAmount = 100_000_000;

        // Sells can only match if priceYesSell + priceNoSell < 1
        vm.expectRevert(NotCrossing.selector);
        vm.prank(admin);
        _match(yesSell, makerOrders, takerOrderFillAmount, fillAmounts);
    }

    function testNotCrossingBuys() public {
        // 50c YES buy
        OrderIntent memory yesBuy = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        // 40c NO buy
        OrderIntent memory noBuy = _createAndSignOrder(carlaPK, no, 40_000_000, 100_000_000, Side.BUY, questionID, Intent.SHORT);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = noBuy;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 40_000_000;

        uint256 takerOrderFillAmount = 50_000_000;

        // Buys can only match if priceYesBuy + priceNoBuy > 1
        vm.expectRevert(NotCrossing.selector);
        vm.prank(admin);
        _match(yesBuy, makerOrders, takerOrderFillAmount, fillAmounts);
    }

    function testNotCrossingBuyVsSell() public {
        // 50c YES buy
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        // 60c YES sell
        OrderIntent memory sell = _createAndSignOrder(carlaPK, no, 100_000_000, 60_000_000, Side.SELL, questionID, Intent.LONG);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = sell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 100_000_000;

        uint256 takerOrderFillAmount = 50_000_000;

        vm.expectRevert(NotCrossing.selector);
        vm.prank(admin);
        _match(buy, makerOrders, takerOrderFillAmount, fillAmounts);
    }

    function testInvalidTrade() public {
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        OrderIntent memory sell = _createAndSignOrder(carlaPK, no, 100_000_000, 50_000_000, Side.SELL, questionID, Intent.LONG);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = sell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 100_000_000;

        uint256 takerOrderFillAmount = 50_000_000;

        // Attempt to match a yes buy with a no sell, reverts as this is invalid
        vm.expectRevert(MismatchedTokenIds.selector);
        vm.prank(admin);
        _match(buy, makerOrders, takerOrderFillAmount, fillAmounts);
    }

    function testMatchNonTaker() public {
        uint256 randomPK = 0x1234;
        address randomAddress = vm.addr(randomPK);

        OrderIntent memory buy = _createAndSignOrder(randomPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        buy.order.taker = carla;
        buy.order.signature = _signMessage(randomPK, exchange.hashOrder(buy.order));

        usdc.mint(randomAddress, 50_000_000);
        vm.prank(randomAddress);
        usdc.approve(address(exchange), 50_000_000);

        // Sell with taker zero
        OrderIntent memory sell = _createAndSignOrder(carlaPK, yes, 100_000_000, 50_000_000, Side.SELL, questionID, Intent.SHORT);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = sell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 100_000_000;

        uint256 takerOrderFillAmount = 50_000_000;

        // Attempt to match orders with admin, incompatible with the taker for the buy order
        // Reverts
        vm.expectRevert(NotTaker.selector);
        vm.prank(admin);
        _match(buy, makerOrders, takerOrderFillAmount, fillAmounts);

        // Matching with carla suceeds as expected
        vm.expectEmit(true, true, true, true);
        emit OrdersMatched(exchange.hashOrder(buy.order), randomAddress, 0, yes, 50_000_000, 100_000_000);
        vm.prank(carla);
        _match(buy, makerOrders, takerOrderFillAmount, fillAmounts);
    }

    function testMatchZeroTakerAmount() public {
        // Create a non-standard buy order with zero taker amount
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 50_000_000, 0, Side.BUY, questionID, Intent.LONG);

        // Any valid sell order will be able to drain the buy order
        // Init a sell order priced absurdly high
        OrderIntent memory sell = _createAndSignOrder(carlaPK, yes, 1, 50_000_000, Side.SELL, questionID, Intent.SHORT);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = sell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 1;

        uint256 takerOrderFillAmount = 50_000_000;

        // An order with a zero taker amount is rejected before any other validation
        vm.expectRevert(ZeroTakerAmount.selector);
        vm.prank(admin);
        _match(buy, makerOrders, takerOrderFillAmount, fillAmounts);
    }

    function testMatchInvalidFillAmount() public {
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);

        OrderIntent memory sell = _createAndSignOrder(carlaPK, yes, 1_000_000_000, 500_000_000, Side.SELL, questionID, Intent.SHORT);

        OrderIntent[] memory makerOrders = new OrderIntent[](1);
        makerOrders[0] = sell;

        uint256[] memory fillAmounts = new uint256[](1);
        fillAmounts[0] = 1_000_000_000;

        uint256 takerOrderFillAmount = 500_000_000;

        // Attempt to match the above buy and sell, with fillAmount >>> the maker amount of the buy
        // Reverts
        vm.expectRevert(MakingGtRemaining.selector);
        vm.prank(admin);
        _match(buy, makerOrders, takerOrderFillAmount, fillAmounts);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { OrderIntent, Side, Intent } from "exchange/libraries/OrderStructs.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

/// @notice Market BUYs ("spend $100") need no special order type. A market BUY is a BUY signed at the worst
/// acceptable price with makerAmount = the budget (price 0.50, quantity 200 -> $100). The taker pays only what the
/// makers take, gets every share they produce (so a better price means more shares), and pays its fee on top.
/// Bob is the market buyer; Carla's resting orders are the book.
contract MarketBuyTest is BaseExchangeTest {
    uint256 internal constant BUDGET = 100_000_000; // $100
    uint256 internal constant WORST_PRICE_SHARES = 200_000_000; // $100 / 0.50

    function setUp() public override {
        super.setUp();
        _mintTestTokens(bob, address(exchange), 1_000_000_000);
        _mintTestTokens(carla, address(exchange), 1_000_000_000);
        // Let the exchange move tokens it holds through the ExtendedCTF wrapper
        address baseCtf = address(ExtendedCTF(address(ctf)).baseCTF());
        vm.prank(address(exchange));
        IERC1155(baseCtf).setApprovalForAll(address(ctf), true);
    }

    /// $100 at a worst price of 0.50 against a seller at 0.40: 250 shares, not 200. The fee is on top.
    function test_marketBuy_betterPrice_getsAllShares_feeOnTop() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = _one(_sellYes(250_000_000, 100_000_000)); // 250 YES for $100 (0.40)

        uint256 bobUsdc = usdc.balanceOf(bob);
        uint256 bobYes = getCTFBalance(bob, yes);
        uint256 carlaUsdc = usdc.balanceOf(carla);
        uint256 receiverUsdc = usdc.balanceOf(feeReceiver);

        _matchFees(buy, sells, BUDGET, _u(250_000_000), 5_000_000);

        assertEq(bobUsdc - usdc.balanceOf(bob), BUDGET + 5_000_000, "taker: budget + fee on top");
        assertEq(getCTFBalance(bob, yes) - bobYes, 250_000_000, "taker: every share the $100 bought");
        assertEq(usdc.balanceOf(carla) - carlaUsdc, BUDGET, "maker paid");
        assertEq(usdc.balanceOf(feeReceiver) - receiverUsdc, 5_000_000, "fee");
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(buy.order)).isFilledOrCancelled, "budget used up");
    }

    /// Walking the book: $50 at 0.40 and $50 at 0.50 buy 125 + 100 = 225 shares.
    function test_marketBuy_acrossTwoPriceLevels() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = new OrderIntent[](2);
        sells[0] = _sellYes(125_000_000, 50_000_000); // 0.40
        sells[1] = _sellYes(100_000_000, 50_000_000); // 0.50

        uint256 bobYes = getCTFBalance(bob, yes);
        _matchFees(buy, sells, BUDGET, _pairU(125_000_000, 100_000_000), 0);
        assertEq(getCTFBalance(bob, yes) - bobYes, 225_000_000);
    }

    /// Against a NO buyer at 0.60 (YES at 0.40), shares are minted: 250 YES for $100.
    function test_marketBuy_mintPath_betterPrice() public {
        OrderIntent memory buy = _marketBuy();
        // Carla buys 250 NO for $150 (0.60)
        OrderIntent memory noBuy =
            _createAndSignOrder(carlaPK, no, 150_000_000, 250_000_000, Side.BUY, questionID, Intent.SHORT);

        uint256 bobUsdc = usdc.balanceOf(bob);
        uint256 bobYes = getCTFBalance(bob, yes);
        _matchFees(buy, _one(noBuy), BUDGET, _u(150_000_000), 0);
        assertEq(bobUsdc - usdc.balanceOf(bob), BUDGET, "taker: $100");
        assertEq(getCTFBalance(bob, yes) - bobYes, 250_000_000, "taker: 250 YES");
    }

    /// The operator may send more than the book takes: $100 sent, the book takes $60 (150 YES at 0.40). The taker is
    /// settled and recorded on the $60; the other $40 is refunded in the same transaction and stays on the order.
    function test_marketBuy_overSend_settlesOnExecuted() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = _one(_sellYes(150_000_000, 60_000_000)); // 150 YES for $60 (0.40)

        uint256 bobUsdc = usdc.balanceOf(bob);
        uint256 bobYes = getCTFBalance(bob, yes);
        uint256 carlaUsdc = usdc.balanceOf(carla);

        _matchFees(buy, sells, BUDGET, _u(150_000_000), 0);

        assertEq(bobUsdc - usdc.balanceOf(bob), 60_000_000, "taker: pays only what executed");
        assertEq(getCTFBalance(bob, yes) - bobYes, 150_000_000, "taker: every share");
        assertEq(usdc.balanceOf(carla) - carlaUsdc, 60_000_000, "maker paid");
        // $60 at the worst price 0.50 uses 120 of 200: $40 of budget left
        assertEq(exchange.getOrderStatus(exchange.hashOrder(buy.order)).remaining, 80_000_000, "$40 budget left");
    }

    /// The taker's events report what executed ($60), not what was sent ($100)
    function test_marketBuy_overSend_eventsReportExecuted() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = _one(_sellYes(150_000_000, 60_000_000));
        bytes32 hash = exchange.hashOrder(buy.order);

        vm.expectEmit(true, true, true, true, address(exchange));
        emit OrderFilled(hash, bob, address(exchange), 0, yes, 60_000_000, 150_000_000, 0);
        vm.expectEmit(true, true, true, true, address(exchange));
        emit OrdersMatched(hash, bob, 0, yes, 60_000_000, 150_000_000);
        _matchFees(buy, sells, BUDGET, _u(150_000_000), 0);
    }

    /// If the makers consume nothing (a 1-unit fill whose cash rounds to 0), the match reverts instead of recording an
    /// empty fill
    function test_marketBuy_nothingExecutes_reverts() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = _one(_sellYes(150_000_000, 60_000_000));

        vm.expectRevert(ZeroMakerAmount.selector);
        _matchFees(buy, sells, BUDGET, _u(1), 0);
    }

    /// The budget is checked on what executes: with $40 left, sending the whole $100 settles when the book takes $40
    function test_marketBuy_sendAboveRemaining_executedWithinIt_settles() public {
        OrderIntent memory buy = _marketBuy();
        _matchFees(buy, _one(_sellYes(150_000_000, 60_000_000)), 60_000_000, _u(150_000_000), 0);

        uint256 bobUsdc = usdc.balanceOf(bob);
        uint256 bobYes = getCTFBalance(bob, yes);
        _matchFees(buy, _one(_sellYes(100_000_000, 40_000_000)), BUDGET, _u(100_000_000), 0); // 100 YES for $40

        assertEq(bobUsdc - usdc.balanceOf(bob), 40_000_000, "taker: the $40 left");
        assertEq(getCTFBalance(bob, yes) - bobYes, 100_000_000, "taker: 100 YES");
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(buy.order)).isFilledOrCancelled, "budget used up");
    }

    /// Over-sending on the MINT path (against a NO buyer) refunds the same way: $100 sent, the NO buyer at 0.60 pays $90
    /// of 150 sets, so the taker funds $60
    function test_marketBuy_mintPath_overSend_refunds() public {
        OrderIntent memory buy = _marketBuy();
        // Carla buys 150 NO for $90 (0.60)
        OrderIntent memory noBuy =
            _createAndSignOrder(carlaPK, no, 90_000_000, 150_000_000, Side.BUY, questionID, Intent.SHORT);

        uint256 bobUsdc = usdc.balanceOf(bob);
        uint256 bobYes = getCTFBalance(bob, yes);
        _matchFees(buy, _one(noBuy), BUDGET, _u(90_000_000), 0);

        assertEq(bobUsdc - usdc.balanceOf(bob), 60_000_000, "taker: $60");
        assertEq(getCTFBalance(bob, yes) - bobYes, 150_000_000, "taker: 150 YES");
        assertEq(exchange.getOrderStatus(exchange.hashOrder(buy.order)).remaining, 80_000_000, "$40 budget left");
    }

    /// ...while sending exactly the $60 the makers take settles: 150 shares, and $40 of budget left on the order.
    function test_marketBuy_fillEqualToMakersTake_settles() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = _one(_sellYes(150_000_000, 60_000_000));

        uint256 bobUsdc = usdc.balanceOf(bob);
        uint256 bobYes = getCTFBalance(bob, yes);
        _matchFees(buy, sells, 60_000_000, _u(150_000_000), 0);
        assertEq(bobUsdc - usdc.balanceOf(bob), 60_000_000, "taker: $60");
        assertEq(getCTFBalance(bob, yes) - bobYes, 150_000_000, "taker: 150 YES");
        // Capacity is tracked in shares at the worst price: $60 / 0.50 = 120 of 200 used, i.e. $40 left
        assertEq(exchange.getOrderStatus(exchange.hashOrder(buy.order)).remaining, 80_000_000, "$40 budget left");
    }

    /// The budget can't be exceeded across fills: after $60, a further $50 is over the $40 left.
    function test_marketBuy_cannotExceedBudget() public {
        OrderIntent memory buy = _marketBuy();
        _matchFees(buy, _one(_sellYes(150_000_000, 60_000_000)), 60_000_000, _u(150_000_000), 0);

        OrderIntent[] memory more = _one(_sellYes(125_000_000, 50_000_000)); // 125 YES for $50 (0.40)
        vm.expectRevert(MakingGtRemaining.selector);
        _matchFees(buy, more, 50_000_000, _u(125_000_000), 0);
    }

    /// A seller above the worst price never fills the market BUY.
    function test_marketBuy_worsePriceThanLimit_reverts() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = _one(_sellYes(100_000_000, 55_000_000)); // 0.55 > 0.50

        vm.expectRevert(NotCrossing.selector);
        _matchFees(buy, sells, 55_000_000, _u(100_000_000), 0);
    }

    /// The taker fee is capped on the cash actually spent ($100 -> at most $5), and comes on top of it.
    function test_marketBuy_feeCappedOnCashSpent() public {
        OrderIntent memory buy = _marketBuy();
        OrderIntent[] memory sells = _one(_sellYes(250_000_000, 100_000_000));

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchFees(buy, sells, BUDGET, _u(250_000_000), 5_000_001);
    }

    /// "$10 including fees" needs no contract change: sign the budget as X / (1 + 5%) and the 5% cap on cash spent
    /// keeps cash + fee within X
    function test_marketBuy_feeInclusiveBudget_neverExceedsX() public {
        uint256 x = 10_000_000;
        uint256 budget = x * 10_000 / 10_500; // 9_523_809
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, budget, budget * 2, Side.BUY, questionID, Intent.LONG);
        OrderIntent[] memory sells = _one(_sellYes(25_000_000, 10_000_000)); // 0.40
        uint256 executed = 9_523_808; // 23_809_522 YES at 0.40, rounded down
        uint256 fee = executed * 500 / 10_000; // 476_190, the most the 5% cap allows

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchFees(buy, sells, budget, _u(23_809_522), fee + 1);

        uint256 bobUsdc = usdc.balanceOf(bob);
        _matchFees(buy, sells, budget, _u(23_809_522), fee);
        assertEq(bobUsdc - usdc.balanceOf(bob), executed + fee, "taker: cash spent + fee");
        assertLe(bobUsdc - usdc.balanceOf(bob), x, "never more than X");
    }

    /// Near the end of a budget at a non-round price, with the whole budget sent each time: cash executed up to
    /// floor(remaining * makerAmount / takerAmount) settles and one unit more reverts, measured on what executed
    function test_marketBuy_overSend_nearBudgetEnd_nonRound() public {
        // Bob BUYs at 0.333 ($3.33 for 10 YES); Carla sells at 0.25
        OrderIntent memory buy =
            _createAndSignOrder(bobPK, yes, 3_330_000, 10_000_000, Side.BUY, questionID, Intent.LONG);
        OrderIntent[] memory sells =
            _one(_createAndSignOrder(carlaPK, yes, 40_000_000, 10_000_000, Side.SELL, questionID, Intent.SHORT));
        bytes32 hash = exchange.hashOrder(buy.order);
        uint256 bobUsdc = usdc.balanceOf(bob);

        // 4_000_004 YES for 1_000_001: uses ceil(1_000_001 / 0.333) = 3_003_007 of 10_000_000
        _matchFees(buy, sells, 3_330_000, _u(4_000_004), 0);
        assertEq(exchange.getOrderStatus(hash).remaining, 6_996_993, "after the first fill");

        // spendable = floor(6_996_993 * 0.333) = 2_329_998; one unit more is over budget
        vm.expectRevert(MakingGtRemaining.selector);
        _matchFees(buy, sells, 3_330_000, _u(4 * 2_329_999), 0);

        _matchFees(buy, sells, 3_330_000, _u(4 * 2_329_998), 0);
        assertEq(exchange.getOrderStatus(hash).remaining, 2, "dust left");
        assertEq(bobUsdc - usdc.balanceOf(bob), 3_329_999, "never more than the 3_330_000 signed");
        assertEq(usdc.balanceOf(address(exchange)), 0, "the over-sent cash was refunded");
    }

    /// A BUY order's used capacity rounds up, so tiny fills can never spend more than it signed. Bob BUYs 10 base units
    /// of YES at 0.60 (6 base units of cash) and is filled 1 cash at a time: each fill uses 2 of his 10 (1 / 0.60 =
    /// 1.67, rounded up), so he stops at 5 spent. Rounding down would let ten fills spend 10.
    function test_buyCapacity_roundsUp_neverOverspends() public {
        OrderIntent memory bobBuy = _createAndSignOrder(bobPK, yes, 6, 10, Side.BUY, questionID, Intent.LONG);
        OrderIntent memory carlaSell = _createAndSignOrder(carlaPK, yes, 10, 1, Side.SELL, questionID, Intent.SHORT);

        uint256 bobUsdc = usdc.balanceOf(bob);
        for (uint256 i = 0; i < 5; ++i) {
            _matchFees(carlaSell, _one(bobBuy), 1, _u(1), 0);
        }
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(bobBuy.order)).isFilledOrCancelled, "capacity used up");

        vm.expectRevert(OrderFilledOrCancelled.selector);
        _matchFees(carlaSell, _one(bobBuy), 1, _u(1), 0);
        assertEq(bobUsdc - usdc.balanceOf(bob), 5, "never more than the 6 signed");
    }

    /// The most cash a BUY order can still take is floor(remaining * makerAmount / takerAmount); one unit more reverts.
    /// What stays unspendable is less than (fills + 1) base units of cash (spec X6).
    function test_buyCapacity_maxCashForRemaining() public {
        OrderIntent memory bobBuy = _createAndSignOrder(bobPK, yes, 6, 10, Side.BUY, questionID, Intent.LONG);
        OrderIntent memory carlaSell = _createAndSignOrder(carlaPK, yes, 10, 1, Side.SELL, questionID, Intent.SHORT);
        bytes32 hash = exchange.hashOrder(bobBuy.order);
        uint256 bobUsdc = usdc.balanceOf(bob);

        _matchFees(carlaSell, _one(bobBuy), 1, _u(1), 0);
        _assertSpendable(hash, bobUsdc, 1);
        _matchFees(carlaSell, _one(bobBuy), 1, _u(1), 0);
        _assertSpendable(hash, bobUsdc, 2);
        assertEq(exchange.getOrderStatus(hash).remaining, 6, "two fills use 2 each");

        // 4 cash would use ceil(4 * 10 / 6) = 7 of the 6 left
        vm.expectRevert(MakingGtRemaining.selector);
        _matchFees(carlaSell, _one(bobBuy), 6, _u(4), 0);

        // 3 cash = floor(6 * 6 / 10) is the most it can still take
        _matchFees(carlaSell, _one(bobBuy), 5, _u(3), 0);
        _assertSpendable(hash, bobUsdc, 3);
        assertEq(exchange.getOrderStatus(hash).remaining, 1, "1 left, worth 0 cash");

        vm.expectRevert(MakingGtRemaining.selector);
        _matchFees(carlaSell, _one(bobBuy), 1, _u(1), 0);
        assertEq(bobUsdc - usdc.balanceOf(bob), 5, "never more than the 6 signed");
    }

    /// Fills of whole 0.001 shares (what order-service sends) up to the signed quantity never revert under the round-up:
    /// a fill's used capacity, ceil(cash / worst price), is never more than the shares it bought (spec X10)
    function test_buyCapacity_threeDecimalFills_neverRevertUpToQuantity() public {
        // Bob BUYs 10.000 YES at 0.600 ($6); each fill is sent as quantity x 0.600, as order-service does
        OrderIntent memory buy = _createAndSignOrder(bobPK, yes, 6_000_000, 10_000_000, Side.BUY, questionID, Intent.LONG);
        OrderIntent memory atLimit = _sellYes(6_666_000, 3_999_600); // 0.600, filled twice
        OrderIntent memory cheaper = _sellYes(3_334_000, 1_336_934); // 0.401

        uint256 bobUsdc = usdc.balanceOf(bob);
        uint256 bobYes = getCTFBalance(bob, yes);
        _matchFees(buy, _one(atLimit), 1_999_800, _u(3_333_000), 0); // 3.333 @ 0.600 uses 3.333000
        _matchFees(buy, _one(cheaper), 2_000_400, _u(3_334_000), 0); // 3.334 @ 0.401 uses 2.2282233.. -> 2.228224
        _matchFees(buy, _one(atLimit), 1_999_800, _u(3_333_000), 0); // 3.333 @ 0.600 uses 3.333000

        bytes32 hash = exchange.hashOrder(buy.order);
        assertEq(getCTFBalance(bob, yes) - bobYes, 10_000_000, "taker: the signed quantity");
        assertEq(bobUsdc - usdc.balanceOf(bob), 5_336_534, "taker: cash actually spent");
        assertEq(exchange.getOrderStatus(hash).remaining, 1_105_776, "the 0.401 fill rounds up by one unit");
        assertFalse(exchange.getOrderStatus(hash).isFilledOrCancelled, "not used up");
    }

    /// @dev Spec X6 for Bob's 0.60 x 10 order: what it can still spend never exceeds what is left of the 6 signed, and
    /// falls short of it by less than (fills + 1) base units
    function _assertSpendable(bytes32 hash, uint256 usdcBefore, uint256 fills) internal {
        uint256 spent = usdcBefore - usdc.balanceOf(bob);
        uint256 spendable = exchange.getOrderStatus(hash).remaining * 6 / 10;
        assertLe(spendable, 6 - spent, "never more than signed");
        assertLt(6 - spent - spendable, fills + 1, "unspendable dust under fills + 1");
    }

    /// @dev Bob's market BUY: $100 at a worst price of 0.50
    function _marketBuy() internal returns (OrderIntent memory) {
        return _createAndSignOrder(bobPK, yes, BUDGET, WORST_PRICE_SHARES, Side.BUY, questionID, Intent.LONG);
    }

    /// @dev Carla sells `shares` YES for `cash`
    function _sellYes(uint256 shares, uint256 cash) internal returns (OrderIntent memory) {
        return _createAndSignOrder(carlaPK, yes, shares, cash, Side.SELL, questionID, Intent.SHORT);
    }

    function _matchFees(
        OrderIntent memory taker,
        OrderIntent[] memory makers,
        uint256 takerFill,
        uint256[] memory makerFills,
        uint256 takerFee
    ) internal {
        vm.prank(admin);
        exchange.matchOrders(taker, makers, takerFill, makerFills, takerFee, new uint256[](makers.length));
    }

    function _one(OrderIntent memory o) internal pure returns (OrderIntent[] memory a) {
        a = new OrderIntent[](1);
        a[0] = o;
    }

    function _u(uint256 x) internal pure returns (uint256[] memory a) {
        a = new uint256[](1);
        a[0] = x;
    }

    function _pairU(uint256 x, uint256 y) internal pure returns (uint256[] memory a) {
        a = new uint256[](2);
        a[0] = x;
        a[1] = y;
    }
}

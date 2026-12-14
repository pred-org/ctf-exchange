// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { Vm } from "forge-std/Vm.sol";
import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { OrderIntent, Side, Intent } from "exchange/libraries/OrderStructs.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

/// @notice Operator-supplied USDC fees on matchOrders.
/// Prices are 6-decimal USDC per share; every fee in these tests is at the 500 bps cap unless stated.
contract MatchOrdersFeesTest is BaseExchangeTest {
    struct Snap {
        uint256 bobUsdc;
        uint256 carlaUsdc;
        uint256 bobYes;
        uint256 bobNo;
        uint256 carlaYes;
        uint256 carlaNo;
        uint256 recvUsdc;
    }

    function setUp() public override {
        super.setUp();
        _mintTestTokens(bob, address(exchange), 20_000_000_000);
        _mintTestTokens(carla, address(exchange), 20_000_000_000);

        // Let the exchange move tokens it holds through the ExtendedCTF wrapper
        address baseCtf = address(ExtendedCTF(address(ctf)).baseCTF());
        vm.prank(address(exchange));
        IERC1155(baseCtf).setApprovalForAll(address(ctf), true);
    }

    /*//////////////////////////////////////////////////////////////
                        PRICE IMPROVEMENT AND MATCH TYPES
    //////////////////////////////////////////////////////////////*/

    /// Taker BUY at 0.55 meets a maker SELL at 0.50: the cap is on the 50 USDC actually spent,
    /// not the 55 pulled, and the 5 USDC improvement is refunded without the fee.
    function test_takerBuy_priceImprovement_feeOnNetSpent() public {
        OrderIntent memory buy = _buyYes(bobPK, 55_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);

        // A cap on the 55 pulled would allow 2.75; on the 50 spent the max is 2.5
        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 2_500_001, _u(0));

        Snap memory b = _snap();
        vm.expectEmit(true, true, true, true, address(exchange));
        emit FeeCharged(feeReceiver, 2_500_000);
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 2_500_000, _u(0));
        Snap memory a = _snap();

        assertEq(_d(a.bobUsdc, b.bobUsdc), -52_500_000);
        assertEq(_d(a.bobYes, b.bobYes), 100_000_000);
        assertEq(_d(a.carlaUsdc, b.carlaUsdc), 50_000_000);
        assertEq(_d(a.carlaYes, b.carlaYes), -100_000_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 2_500_000);
        _assertSettledClean();
    }

    /// Taker SELL at 0.45 meets a maker BUY at 0.50: the cap and the proceeds check use the 50 actually received.
    function test_takerSell_priceImprovement_feeOnActualProceeds() public {
        OrderIntent memory sell = _sellYes(bobPK, 100_000_000, 45_000_000);
        OrderIntent memory buy = _buyYes(carlaPK, 50_000_000, 100_000_000);

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 2_500_001, _u(0));

        // With the cap off, the fee is still bounded by the actual proceeds
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        vm.expectRevert(FeeExceedsProceeds.selector);
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 50_000_001, _u(0));
        vm.prank(admin);
        exchange.setMaxFeeRate(500);

        Snap memory b = _snap();
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 2_500_000, _u(0));
        Snap memory a = _snap();

        assertEq(_d(a.bobUsdc, b.bobUsdc), 47_500_000);
        assertEq(_d(a.bobYes, b.bobYes), -100_000_000);
        assertEq(_d(a.carlaUsdc, b.carlaUsdc), -50_000_000);
        assertEq(_d(a.carlaYes, b.carlaYes), 100_000_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 2_500_000);
        _assertSettledClean();
    }

    /// MINT: taker BUY YES 0.60 + maker BUY NO 0.45. The taker's net spend is 55 (5 refunded);
    /// the maker pays its fee on top; both fees leave before the refund and never fund the mint.
    function test_mint_feesLeaveBeforeRefund() public {
        OrderIntent memory yesBuy = _buyYes(bobPK, 60_000_000, 100_000_000);
        OrderIntent memory noBuy = _buyNo(carlaPK, 45_000_000, 100_000_000);

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(yesBuy, _one(noBuy), 60_000_000, _u(45_000_000), 2_250_001, _u(2_250_000));
        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(yesBuy, _one(noBuy), 60_000_000, _u(45_000_000), 2_250_000, _u(2_250_001));

        Snap memory b = _snap();
        _matchWithFees(yesBuy, _one(noBuy), 60_000_000, _u(45_000_000), 2_250_000, _u(2_250_000));
        Snap memory a = _snap();

        assertEq(_d(a.bobUsdc, b.bobUsdc), -57_250_000);
        assertEq(_d(a.bobYes, b.bobYes), 100_000_000);
        assertEq(_d(a.carlaUsdc, b.carlaUsdc), -47_250_000);
        assertEq(_d(a.carlaNo, b.carlaNo), 100_000_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 4_500_000);
        _assertSettledClean();
    }

    /// MERGE: taker SELL YES 0.40 + maker SELL NO 0.55. Merge yields 100; the maker gets 55 - fee,
    /// the taker the remaining 45 - fee (actual proceeds, above its signed 40).
    function test_merge_proceedsMinusFees() public {
        OrderIntent memory yesSell = _sellYes(bobPK, 100_000_000, 40_000_000);
        OrderIntent memory noSell = _sellNo(carlaPK, 100_000_000, 55_000_000);

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(yesSell, _one(noSell), 100_000_000, _u(100_000_000), 2_250_001, _u(2_250_000));
        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(yesSell, _one(noSell), 100_000_000, _u(100_000_000), 2_250_000, _u(2_250_001));

        Snap memory b = _snap();
        _matchWithFees(yesSell, _one(noSell), 100_000_000, _u(100_000_000), 2_250_000, _u(2_250_000));
        Snap memory a = _snap();

        assertEq(_d(a.carlaUsdc, b.carlaUsdc), 52_750_000);
        assertEq(_d(a.carlaNo, b.carlaNo), -100_000_000);
        assertEq(_d(a.bobUsdc, b.bobUsdc), 42_750_000);
        assertEq(_d(a.bobYes, b.bobYes), -100_000_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 4_500_000);
        _assertSettledClean();
    }

    /*//////////////////////////////////////////////////////////////
                        FEE MONEY MUST NOT LEAK
    //////////////////////////////////////////////////////////////*/

    /// Each fee is pulled into the Exchange (a BUY fee with its fill; a SELL fee is part of the proceeds),
    /// then paid out to the receiver as its own transfer: a maker BUY fee before its mint, the taker BUY fee
    /// before the refund, a SELL fee at payout. No fee is ever refunded or swept.
    function test_eachFeePulledThenPaidOutSeparately() public {
        // MINT: both sides BUY; each buyer's single pull carries its fill plus its fee
        OrderIntent memory yesBuy = _buyYes(bobPK, 60_000_000, 100_000_000);
        OrderIntent memory noBuy = _buyNo(carlaPK, 45_000_000, 100_000_000);
        vm.recordLogs();
        _matchWithFees(yesBuy, _one(noBuy), 60_000_000, _u(45_000_000), 2_250_000, _u(2_250_000));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        _assertPulled(logs, bob, 60_000_000 + 2_250_000);
        _assertPulled(logs, carla, 45_000_000 + 2_250_000);
        // Makers settle first, so the maker's fee is paid out before the taker's
        _assertFeeTransfers(logs, address(exchange), 2_250_000, address(exchange), 2_250_000);

        // MERGE: both sides SELL; both fees come out of the proceeds held by the Exchange
        OrderIntent memory yesSell = _sellYes(bobPK, 100_000_000, 40_000_000);
        OrderIntent memory noSell = _sellNo(carlaPK, 100_000_000, 55_000_000);
        vm.recordLogs();
        _matchWithFees(yesSell, _one(noSell), 100_000_000, _u(100_000_000), 2_250_000, _u(2_250_000));
        _assertFeeTransfers(vm.getRecordedLogs(), address(exchange), 2_250_000, address(exchange), 2_250_000); // maker, taker
        _assertSettledClean();
    }

    /// @dev Exactly one USDC transfer from `payer` to the Exchange, of `amount`.
    function _assertPulled(Vm.Log[] memory logs, address payer, uint256 amount) internal {
        bytes32 transferTopic = keccak256("Transfer(address,address,uint256)");
        uint256 pulls;
        for (uint256 i = 0; i < logs.length; i++) {
            if (
                logs[i].topics[0] == transferTopic && logs[i].topics.length == 3
                    && address(uint160(uint256(logs[i].topics[1]))) == payer
                    && address(uint160(uint256(logs[i].topics[2]))) == address(exchange)
            ) {
                assertEq(abi.decode(logs[i].data, (uint256)), amount, "pulled amount");
                pulls++;
            }
        }
        assertEq(pulls, 1, "one pull per buyer");
    }

    /// @dev Exactly two USDC transfers reach the receiver, in order, from the given payers, plus two FeeCharged.
    function _assertFeeTransfers(Vm.Log[] memory logs, address payerA, uint256 feeA, address payerB, uint256 feeB)
        internal
    {
        bytes32 transferTopic = keccak256("Transfer(address,address,uint256)");
        bytes32 feeChargedTopic = keccak256("FeeCharged(address,uint256)");
        address[2] memory payers = [payerA, payerB];
        uint256[2] memory fees = [feeA, feeB];
        uint256 transfers;
        uint256 feeEvents;
        for (uint256 i = 0; i < logs.length; i++) {
            // Only USDC emits Transfer(address,address,uint256) to the receiver; only the Exchange emits FeeCharged
            if (logs[i].topics[0] == transferTopic && address(uint160(uint256(logs[i].topics[2]))) == feeReceiver) {
                assertLt(transfers, 2, "more than two fee transfers");
                assertEq(address(uint160(uint256(logs[i].topics[1]))), payers[transfers], "fee payer");
                assertEq(abi.decode(logs[i].data, (uint256)), fees[transfers], "fee amount");
                transfers++;
            }
            if (logs[i].topics[0] == feeChargedTopic) feeEvents++;
        }
        assertEq(transfers, 2, "one transfer per fee");
        assertEq(feeEvents, 2, "one FeeCharged per fee");
    }

    /// The same match with fee 0 and fee f: shares are identical, each party's USDC differs by exactly its fee.
    function testFuzz_feeOnlyChangesUsdc(uint8 kind, uint256 takerFee, uint256 makerFee) public {
        (
            OrderIntent memory taker,
            OrderIntent memory maker,
            uint256 takerFill,
            uint256 makerFill,
            uint256 takerMax,
            uint256 makerMax
        ) = _shape(kind % 4);
        takerFee = bound(takerFee, 0, takerMax);
        makerFee = bound(makerFee, 0, makerMax);

        uint256 snapshot = vm.snapshot();
        _matchWithFees(taker, _one(maker), takerFill, _u(makerFill), 0, _u(0));
        Snap memory free = _snap();
        vm.revertTo(snapshot);

        _matchWithFees(taker, _one(maker), takerFill, _u(makerFill), takerFee, _u(makerFee));
        Snap memory paid = _snap();

        assertEq(paid.bobYes, free.bobYes, "bob yes");
        assertEq(paid.bobNo, free.bobNo, "bob no");
        assertEq(paid.carlaYes, free.carlaYes, "carla yes");
        assertEq(paid.carlaNo, free.carlaNo, "carla no");
        assertEq(free.bobUsdc - paid.bobUsdc, takerFee, "taker usdc");
        assertEq(free.carlaUsdc - paid.carlaUsdc, makerFee, "maker usdc");
        assertEq(paid.recvUsdc - free.recvUsdc, takerFee + makerFee, "receiver");
        _assertSettledClean();
    }

    /// Taker BUY with price improvement, fees and a stray: every USDC unit is accounted for
    /// and the exchange ends empty.
    function testFuzz_usdcConservation_takerBuy(
        uint256 shares,
        uint256 makerCents,
        uint256 improveCents,
        uint256 takerFee,
        uint256 makerFee,
        uint256 stray
    ) public {
        shares = bound(shares, 1, 1_000) * 1_000_000;
        makerCents = bound(makerCents, 1, 98);
        improveCents = bound(improveCents, 0, 99 - makerCents);
        uint256 cost = shares * makerCents / 100;
        uint256 limit = shares * (makerCents + improveCents) / 100;
        // Cap basis is min(cash, shares - cash); cost < shares since makerCents <= 98. Inlined to limit stack depth.
        takerFee = bound(takerFee, 0, (cost < shares - cost ? cost : shares - cost) * 500 / 10_000);
        makerFee = bound(makerFee, 0, (cost < shares - cost ? cost : shares - cost) * 500 / 10_000);
        stray = bound(stray, 0, 1_000_000_000);

        OrderIntent memory buy = _buyYes(bobPK, limit, shares);
        OrderIntent memory sell = _sellYes(carlaPK, shares, cost);
        deal(address(usdc), address(exchange), stray);

        Snap memory b = _snap();
        _matchWithFees(buy, _one(sell), limit, _u(shares), takerFee, _u(makerFee));
        Snap memory a = _snap();

        assertEq(_d(a.bobUsdc, b.bobUsdc), int256(stray) - int256(cost + takerFee), "taker usdc");
        assertEq(_d(a.bobYes, b.bobYes), int256(shares), "taker shares");
        assertEq(_d(a.carlaUsdc, b.carlaUsdc), int256(cost - makerFee), "maker usdc");
        assertEq(_d(a.recvUsdc, b.recvUsdc), int256(takerFee + makerFee), "receiver");
        _assertSettledClean();
    }

    /// A stray already in the exchange goes to this match's taker, and does not change the cap basis.
    function test_strayUsdc_sweptToTaker_capUnchanged() public {
        OrderIntent memory buy = _buyYes(bobPK, 55_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);
        deal(address(usdc), address(exchange), 7_000_000);

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 2_500_001, _u(0));

        Snap memory b = _snap();
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 2_500_000, _u(0));
        Snap memory a = _snap();

        assertEq(_d(a.bobUsdc, b.bobUsdc), -52_500_000 + 7_000_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 2_500_000);
        _assertSettledClean();
    }

    /// A stray already in the exchange also goes to a SELL taker, and changes neither its cap nor the
    /// proceeds check: both use the 50 actually received, never the swept balance.
    function test_takerSell_strayUsdc_capUnchanged() public {
        OrderIntent memory sell = _sellYes(bobPK, 100_000_000, 45_000_000);
        OrderIntent memory buy = _buyYes(carlaPK, 50_000_000, 100_000_000);
        deal(address(usdc), address(exchange), 100_000_000);

        // A cap on the 150 balance would allow 7.5; on the 50 received the max is 2.5
        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 2_500_001, _u(0));

        // With the cap off, the fee is still bounded by the 50 received and is never paid out of the stray
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        vm.expectRevert(FeeExceedsProceeds.selector);
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 50_000_001, _u(0));
        vm.prank(admin);
        exchange.setMaxFeeRate(500);

        Snap memory b = _snap();
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 2_500_000, _u(0));
        Snap memory a = _snap();

        assertEq(_d(a.bobUsdc, b.bobUsdc), 47_500_000 + 100_000_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 2_500_000);
        _assertSettledClean();
    }

    /// Makers owed more collateral than the taker brought: a stray must not cover the gap.
    function test_takerBuy_overfill_reverts() public {
        OrderIntent memory buy = _buyYes(bobPK, 50_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 120_000_000, 60_000_000);
        deal(address(usdc), address(exchange), 100_000_000);

        vm.expectRevert(AssetAccountingMismatch.selector);
        _matchWithFees(buy, _one(sell), 50_000_000, _u(120_000_000), 0, _u(0));
    }

    /// Makers take more tokens than the taker sold: stray tokens must not cover the gap.
    function test_takerSell_overfill_reverts() public {
        OrderIntent memory sell = _sellYes(bobPK, 50_000_000, 25_000_000);
        OrderIntent memory buy = _buyYes(carlaPK, 50_000_000, 100_000_000);
        vm.prank(carla);
        IERC1155(address(ctf)).safeTransferFrom(carla, address(exchange), yes, 100_000_000, "");

        vm.expectRevert(AssetAccountingMismatch.selector);
        _matchWithFees(sell, _one(buy), 50_000_000, _u(50_000_000), 0, _u(0));
    }

    /*//////////////////////////////////////////////////////////////
                        CAP
    //////////////////////////////////////////////////////////////*/

    /// A 38-share fill pays the maker 19 units; 19 * 500 / 10_000 floors to 0, so any fee fails.
    function test_tinyFill_capFloorsToZero() public {
        OrderIntent memory buy = _buyYes(bobPK, 50_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(buy, _one(sell), 19, _u(38), 0, _u(1));

        _matchWithFees(buy, _one(sell), 19, _u(38), 0, _u(0));
        _assertSettledClean();
    }

    function test_capZero_noLimit() public {
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        OrderIntent memory buy = _buyYes(bobPK, 55_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);

        Snap memory b = _snap();
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 25_000_000, _u(0));
        Snap memory a = _snap();

        assertEq(_d(a.bobUsdc, b.bobUsdc), -75_000_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 25_000_000);
    }

    function test_capLoweredBeforeMatch_reverts() public {
        vm.prank(admin);
        exchange.setMaxFeeRate(100);
        OrderIntent memory buy = _buyYes(bobPK, 55_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);

        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 2_500_000, _u(0));
    }

    /// The same orders filled across three transactions, each fee at its own fill's cap.
    function test_repeatedPartialFills_capPerFill() public {
        OrderIntent memory buy = _buyYes(bobPK, 150_000_000, 300_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 300_000_000, 150_000_000);
        bytes32 sellHash = exchange.hashOrder(sell.order);

        for (uint256 i = 1; i <= 3; i++) {
            _matchWithFees(buy, _one(sell), 50_000_000, _u(100_000_000), 2_500_000, _u(2_500_000));
            assertEq(exchange.getOrderStatus(sellHash).remaining, 300_000_000 - i * 100_000_000);
        }
        assertEq(usdc.balanceOf(feeReceiver), 15_000_000);
        _assertSettledClean();
    }

    /*//////////////////////////////////////////////////////////////
                        INPUTS
    //////////////////////////////////////////////////////////////*/

    function test_arrays_revert() public {
        OrderIntent memory buy = _buyYes(bobPK, 55_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);
        uint256[] memory two = new uint256[](2);

        vm.expectRevert(MismatchedArrayLengths.selector);
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 0, two);

        vm.expectRevert(MismatchedArrayLengths.selector);
        _matchWithFees(buy, _one(sell), 55_000_000, two, 0, _u(0));

        vm.expectRevert(NoMakerOrders.selector);
        _matchWithFees(buy, new OrderIntent[](0), 55_000_000, new uint256[](0), 0, new uint256[](0));
    }

    /// With the cap off, a zero taker fill must not charge a fee for no shares (it could be repeated forever,
    /// since a zero fill consumes none of the order).
    function test_zeroTakerFill_reverts() public {
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        OrderIntent memory buy = _buyYes(bobPK, 50_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);

        vm.expectRevert(ZeroMakerAmount.selector);
        _matchWithFees(buy, _one(sell), 0, _u(0), 1_000_000, _u(0));
    }

    /// With the cap off, a zero-fill maker BUY next to a real fill must not be charged a fee on top.
    /// (A zero-fill maker SELL was already stopped by FeeExceedsProceeds: its proceeds are 0.)
    function test_zeroMakerFill_withFee_capZero_reverts() public {
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        OrderIntent memory sell = _sellYes(bobPK, 100_000_000, 50_000_000);
        OrderIntent memory buyA = _buyYes(carlaPK, 50_000_000, 100_000_000);
        OrderIntent memory buyB = _buyYes(carlaPK, 60_000_000, 120_000_000);

        OrderIntent[] memory makers = new OrderIntent[](2);
        makers[0] = buyA;
        makers[1] = buyB;
        uint256[] memory fills = new uint256[](2);
        fills[0] = 50_000_000;
        fills[1] = 0;
        uint256[] memory fees = new uint256[](2);
        fees[1] = 1_000_000;

        vm.expectRevert(ZeroMakerAmount.selector);
        _matchWithFees(sell, makers, 100_000_000, fills, 0, fees);
    }

    /// An order signed with a zero amount (a BUY at price 0) is rejected before anything else.
    function test_zeroMakerAmountOrder_reverts() public {
        OrderIntent memory freeBuy = _createOrder(bob, yes, 0, 100_000_000, Side.BUY, questionID, Intent.LONG);
        freeBuy.order.quantity = 100_000_000; // _createOrder zeroes the quantity when an amount is 0
        freeBuy.order.signature = _signMessage(bobPK, exchange.hashOrder(freeBuy.order));
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);

        vm.expectRevert(ZeroMakerAmount.selector);
        _matchWithFees(freeBuy, _one(sell), 1, _u(100_000_000), 0, _u(0));
    }

    /// The same maker order twice in one call: each entry capped and charged on its own fill.
    function test_sameMakerTwice_chargedIndependently() public {
        OrderIntent memory buy = _buyYes(bobPK, 80_000_000, 160_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 200_000_000, 100_000_000);

        OrderIntent[] memory makers = new OrderIntent[](2);
        makers[0] = sell;
        makers[1] = sell;
        uint256[] memory fills = new uint256[](2);
        fills[0] = 100_000_000; // proceeds 50, cap 2.5
        fills[1] = 60_000_000; // proceeds 30, cap 1.5
        uint256[] memory fees = new uint256[](2);
        fees[0] = 1_000_000;
        fees[1] = 1_500_000;

        Snap memory b = _snap();
        _matchWithFees(buy, makers, 80_000_000, fills, 0, fees);
        Snap memory a = _snap();

        assertEq(_d(a.carlaUsdc, b.carlaUsdc), 77_500_000);
        assertEq(_d(a.recvUsdc, b.recvUsdc), 2_500_000);
        assertEq(exchange.getOrderStatus(exchange.hashOrder(sell.order)).remaining, 40_000_000);
        _assertSettledClean();
    }

    /*//////////////////////////////////////////////////////////////
                        BALANCES, RECEIVERS, SIDES, PRICES
    //////////////////////////////////////////////////////////////*/

    /// A BUY funded for the fill but not the fee reverts (balance short as taker, allowance short as maker).
    function test_buyerLacksFeeUsdc_reverts() public {
        uint256 danPK = 0xDA4;
        address dan = vm.addr(danPK);

        // Taker BUY holding exactly the 55 fill
        deal(address(usdc), dan, 55_000_000);
        vm.prank(dan);
        usdc.approve(address(exchange), type(uint256).max);
        OrderIntent memory buy = _buyYes(danPK, 55_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);

        uint256 snapshot = vm.snapshot();
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 0, _u(0)); // control: fill alone succeeds
        vm.revertTo(snapshot);
        vm.expectRevert();
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), 2_500_000, _u(0));

        // Maker BUY whose allowance covers the 50 fill but not the fee
        deal(address(usdc), dan, 1_000_000_000);
        vm.prank(dan);
        usdc.approve(address(exchange), 50_000_000);
        OrderIntent memory makerBuy = _buyYes(danPK, 50_000_000, 100_000_000);
        OrderIntent memory takerSell = _sellYes(bobPK, 100_000_000, 45_000_000);

        snapshot = vm.snapshot();
        _matchWithFees(takerSell, _one(makerBuy), 100_000_000, _u(50_000_000), 0, _u(0)); // control
        vm.revertTo(snapshot);
        vm.expectRevert();
        _matchWithFees(takerSell, _one(makerBuy), 100_000_000, _u(50_000_000), 0, _u(2_500_000));
    }

    function test_receiverChangedBetweenMatches() public {
        OrderIntent memory sell = _sellYes(carlaPK, 300_000_000, 150_000_000);
        OrderIntent memory buy1 = _buyYes(bobPK, 55_000_000, 100_000_000);
        OrderIntent memory buy2 = _buyYes(bobPK, 110_000_000, 200_000_000);

        _matchWithFees(buy1, _one(sell), 55_000_000, _u(100_000_000), 2_500_000, _u(0));
        assertEq(usdc.balanceOf(feeReceiver), 2_500_000);

        address receiver2 = makeAddr("receiver2");
        vm.prank(admin);
        exchange.setFeeReceiver(receiver2);

        _matchWithFees(buy2, _one(sell), 110_000_000, _u(200_000_000), 5_000_000, _u(0));
        assertEq(usdc.balanceOf(feeReceiver), 2_500_000);
        assertEq(usdc.balanceOf(receiver2), 5_000_000);
    }

    /// The side is not signed: one LONG order at 0.40 is filled as a maker BUY YES, then as a maker SELL NO.
    /// Each fill's cap follows that fill's side.
    /// The same signed order filled as a BUY of one outcome at p or a SELL of the other at 1 - p is capped on the
    /// same basis, min(p, 1 - p) per share, not on the side's raw cash. Here p = 0.40, so both legs cap on 0.40.
    function test_sameSignedOrder_buyThenSell_symmetricBasis() public {
        OrderIntent memory asBuyYes = _buyYes(carlaPK, 40_000_000, 100_000_000);
        OrderIntent memory asSellNo = OrderIntent({
            tokenId: no,
            side: Side.SELL,
            order: asBuyYes.order,
            makerAmount: 100_000_000,
            takerAmount: 60_000_000
        });
        bytes32 orderHash = exchange.hashOrder(asBuyYes.order);

        // 40 shares as a maker BUY YES at 0.40: basis min(16 paid, 24) = 16, max fee 0.8
        OrderIntent memory takerSellYes = _sellYes(bobPK, 40_000_000, 16_000_000);
        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(takerSellYes, _one(asBuyYes), 40_000_000, _u(16_000_000), 0, _u(800_001));
        _matchWithFees(takerSellYes, _one(asBuyYes), 40_000_000, _u(16_000_000), 0, _u(800_000));
        assertEq(exchange.getOrderStatus(orderHash).remaining, 60_000_000);

        // The other 60 shares as a maker SELL NO at 0.60: basis min(36 received, 24) = 24, max fee 1.2 (not 1.8),
        // i.e. the same 0.40 per-share basis as the BUY leg, so the complementary fill is not capped more loosely.
        OrderIntent memory takerBuyNo = _buyNo(bobPK, 36_000_000, 60_000_000);
        vm.expectRevert(FeeExceedsMaxRate.selector);
        _matchWithFees(takerBuyNo, _one(asSellNo), 36_000_000, _u(60_000_000), 0, _u(1_200_001));
        _matchWithFees(takerBuyNo, _one(asSellNo), 36_000_000, _u(60_000_000), 0, _u(1_200_000));
        assertTrue(exchange.getOrderStatus(orderHash).isFilledOrCancelled);
        _assertSettledClean();
    }

    /// A curve fee of 500 * min(p, 1 - p) * shares / (10_000 * 1e6) stays within the cap at 0.01 and 0.99.
    function test_curveFeeWithinCap_extremePrices() public {
        uint256 curveFee = 500 * 10_000 * 100_000_000 / (10_000 * 1_000_000); // 0.05 USDC at both extremes

        // p = 0.01: maker proceeds 1 USDC, cap 0.05 = curve fee
        OrderIntent memory sellLow = _sellYes(carlaPK, 100_000_000, 1_000_000);
        OrderIntent memory buyLow = _buyYes(bobPK, 1_000_000, 100_000_000);
        _matchWithFees(buyLow, _one(sellLow), 1_000_000, _u(100_000_000), curveFee, _u(curveFee));

        // p = 0.99: cap 4.95
        OrderIntent memory sellHigh = _sellYes(carlaPK, 100_000_000, 99_000_000);
        OrderIntent memory buyHigh = _buyYes(bobPK, 99_000_000, 100_000_000);
        _matchWithFees(buyHigh, _one(sellHigh), 99_000_000, _u(100_000_000), curveFee, _u(curveFee));

        assertEq(usdc.balanceOf(feeReceiver), 4 * curveFee);
        _assertSettledClean();
    }

    /*//////////////////////////////////////////////////////////////
                        EXTERNAL ORDER CHECKS (CROSS-MATCHER)
    //////////////////////////////////////////////////////////////*/

    /// The cross-matcher's order check caps a maker fee exactly like matchOrders does:
    /// BUY on the collateral paid, SELL on the proceeds. A fee of 0 skips the check
    /// (a taker's fee is capped after settlement, on what it actually spent or received).
    function test_performOrderChecks_validatesFee() public {
        OrderIntent memory buy = _buyYes(carlaPK, 50_000_000, 100_000_000); // pays 50 -> max fee 2.5
        OrderIntent memory sell = _sellYes(bobPK, 100_000_000, 40_000_000); // receives 40 -> max fee 2.0
        OrderIntent memory noFee = _buyYes(carlaPK, 10_000_000, 20_000_000);

        vm.expectRevert(NotOperator.selector);
        vm.prank(address(0xBEEF));
        exchange.performOrderChecks(buy, 50_000_000, 0);

        vm.startPrank(admin);
        vm.expectRevert(FeeExceedsMaxRate.selector);
        exchange.performOrderChecks(buy, 50_000_000, 2_500_001);
        vm.expectRevert(FeeExceedsMaxRate.selector);
        exchange.performOrderChecks(sell, 100_000_000, 2_000_001);

        (uint256 buyTaking,) = exchange.performOrderChecks(buy, 50_000_000, 2_500_000);
        (uint256 sellTaking,) = exchange.performOrderChecks(sell, 100_000_000, 2_000_000);
        (uint256 noFeeTaking,) = exchange.performOrderChecks(noFee, 10_000_000, 0);
        vm.stopPrank();

        assertEq(buyTaking, 100_000_000);
        assertEq(sellTaking, 40_000_000);
        assertEq(noFeeTaking, 20_000_000);
    }

    /*//////////////////////////////////////////////////////////////
                        HELPERS
    //////////////////////////////////////////////////////////////*/

    function _matchWithFees(
        OrderIntent memory takerOrder,
        OrderIntent[] memory makerOrders,
        uint256 takerFillAmount,
        uint256[] memory makerFillAmounts,
        uint256 takerFeeAmount,
        uint256[] memory makerFeeAmounts
    ) internal {
        vm.prank(admin);
        exchange.matchOrders(
            takerOrder, makerOrders, takerFillAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts
        );
    }

    /// @dev Fixed single-maker shapes: 0 = BUY vs SELL, 1 = SELL vs BUY, 2 = MINT, 3 = MERGE
    function _shape(uint8 kind)
        internal
        returns (
            OrderIntent memory taker,
            OrderIntent memory maker,
            uint256 takerFill,
            uint256 makerFill,
            uint256 takerMax,
            uint256 makerMax
        )
    {
        if (kind == 0) {
            return (
                _buyYes(bobPK, 55_000_000, 100_000_000),
                _sellYes(carlaPK, 100_000_000, 50_000_000),
                55_000_000,
                100_000_000,
                2_500_000,
                2_500_000
            );
        }
        if (kind == 1) {
            return (
                _sellYes(bobPK, 100_000_000, 45_000_000),
                _buyYes(carlaPK, 50_000_000, 100_000_000),
                100_000_000,
                50_000_000,
                2_500_000,
                2_500_000
            );
        }
        if (kind == 2) {
            return (
                _buyYes(bobPK, 60_000_000, 100_000_000),
                _buyNo(carlaPK, 45_000_000, 100_000_000),
                60_000_000,
                45_000_000,
                2_250_000,
                2_250_000
            );
        }
        return (
            _sellYes(bobPK, 100_000_000, 40_000_000),
            _sellNo(carlaPK, 100_000_000, 55_000_000),
            100_000_000,
            100_000_000,
            2_250_000,
            2_250_000
        );
    }

    function _buyYes(uint256 pk, uint256 usdcAmount, uint256 shares) internal returns (OrderIntent memory) {
        return _createAndSignOrder(pk, yes, usdcAmount, shares, Side.BUY, questionID, Intent.LONG);
    }

    function _sellYes(uint256 pk, uint256 shares, uint256 usdcAmount) internal returns (OrderIntent memory) {
        return _createAndSignOrder(pk, yes, shares, usdcAmount, Side.SELL, questionID, Intent.SHORT);
    }

    function _buyNo(uint256 pk, uint256 usdcAmount, uint256 shares) internal returns (OrderIntent memory) {
        return _createAndSignOrder(pk, no, usdcAmount, shares, Side.BUY, questionID, Intent.SHORT);
    }

    function _sellNo(uint256 pk, uint256 shares, uint256 usdcAmount) internal returns (OrderIntent memory) {
        return _createAndSignOrder(pk, no, shares, usdcAmount, Side.SELL, questionID, Intent.LONG);
    }

    function _one(OrderIntent memory order) internal pure returns (OrderIntent[] memory orders) {
        orders = new OrderIntent[](1);
        orders[0] = order;
    }

    function _u(uint256 value) internal pure returns (uint256[] memory values) {
        values = new uint256[](1);
        values[0] = value;
    }

    function _snap() internal view returns (Snap memory s) {
        s.bobUsdc = usdc.balanceOf(bob);
        s.carlaUsdc = usdc.balanceOf(carla);
        s.bobYes = getCTFBalance(bob, yes);
        s.bobNo = getCTFBalance(bob, no);
        s.carlaYes = getCTFBalance(carla, yes);
        s.carlaNo = getCTFBalance(carla, no);
        s.recvUsdc = usdc.balanceOf(feeReceiver);
    }

    function _d(uint256 afterValue, uint256 beforeValue) internal pure returns (int256) {
        return int256(afterValue) - int256(beforeValue);
    }

    /// @dev The exchange keeps nothing, and the receiver only ever gets collateral.
    function _assertSettledClean() internal {
        assertEq(usdc.balanceOf(address(exchange)), 0, "exchange usdc");
        assertEq(getCTFBalance(address(exchange), yes), 0, "exchange yes");
        assertEq(getCTFBalance(address(exchange), no), 0, "exchange no");
        assertEq(getCTFBalance(feeReceiver, yes), 0, "receiver yes");
        assertEq(getCTFBalance(feeReceiver, no), 0, "receiver no");
    }
}

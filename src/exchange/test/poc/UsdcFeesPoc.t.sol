// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { OrderIntent, Side, Intent } from "exchange/libraries/OrderStructs.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

interface IERC20Transfer {
    function transfer(address to, uint256 amount) external returns (bool);
}

/// @notice POC tests trying to break P1, P2, P3, P7, P9 of the USDC-only operator fee change (exchange side).
/// Prices are 6-decimal USDC per share. The default cap is 500 bps.
contract ExchangeUsdcFeesPocTest is BaseExchangeTest {
    function setUp() public override {
        super.setUp();
        _mintTestTokens(bob, address(exchange), 20_000_000_000);
        _mintTestTokens(carla, address(exchange), 20_000_000_000);
        address baseCtf = address(ExtendedCTF(address(ctf)).baseCTF());
        vm.prank(address(exchange));
        IERC1155(baseCtf).setApprovalForAll(address(ctf), true);
    }

    /*//////////////////////////////////////////////////////////////
                        EXTREME VALUES WITH THE CAP OFF
    //////////////////////////////////////////////////////////////*/

    /// Cap off: a taker BUY fee with `fill + fee` above uint256 max reverts on overflow; nothing moves.
    function test_poc_capOff_takerBuyFeeOverflow_reverts() public {
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        OrderIntent memory buy = _buyYes(bobPK, 55_000_000, 100_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        _matchWithFees(buy, _one(sell), 55_000_000, _u(100_000_000), type(uint256).max - 55_000_000 + 1, _u(0));
    }

    /// Cap off: a maker BUY fee with `making + fee` above uint256 max reverts on overflow.
    function test_poc_capOff_makerBuyFeeOverflow_reverts() public {
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        OrderIntent memory sell = _sellYes(bobPK, 100_000_000, 45_000_000);
        OrderIntent memory buy = _buyYes(carlaPK, 50_000_000, 100_000_000);
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 0, _u(type(uint256).max));
    }

    /// Cap off: a SELL fee equal to the proceeds leaves the seller 0 and is allowed; one more unit reverts.
    function test_poc_capOff_sellFeeEqualsProceeds() public {
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        OrderIntent memory sell = _sellYes(bobPK, 100_000_000, 45_000_000);
        OrderIntent memory buy = _buyYes(carlaPK, 50_000_000, 100_000_000);

        uint256 snapshot = vm.snapshot();
        vm.expectRevert(FeeExceedsProceeds.selector);
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 50_000_001, _u(0));
        vm.revertTo(snapshot);

        uint256 bobBefore = usdc.balanceOf(bob);
        _matchWithFees(sell, _one(buy), 100_000_000, _u(50_000_000), 50_000_000, _u(0));
        assertEq(usdc.balanceOf(bob), bobBefore, "taker SELL: proceeds fully taken as fee");
        assertEq(usdc.balanceOf(feeReceiver), 50_000_000, "receiver");
        _assertExchangeEmpty();
    }

    /*//////////////////////////////////////////////////////////////
                        RECEIVER, PAUSE
    //////////////////////////////////////////////////////////////*/

    /// A receiver that rejects USDC (e.g. blacklisted) blocks every match that charges a fee; a fee-free match
    /// still settles.
    function test_poc_blacklistedReceiver_blocksFeeMatches() public {
        // this forge-std's Vm interface predates mockCallRevert; call the cheatcode by signature
        (bool ok,) = address(vm).call(
            abi.encodeWithSignature(
                "mockCallRevert(address,bytes,bytes)",
                address(usdc),
                abi.encodeWithSelector(IERC20Transfer.transfer.selector, feeReceiver),
                bytes("blacklisted")
            )
        );
        assertTrue(ok, "mockCallRevert");
        for (uint8 kind = 0; kind < 4; kind++) {
            uint256 snapshot = vm.snapshot();
            (OrderIntent memory taker, OrderIntent memory maker, uint256 tf, uint256 mf,,) = _shape(kind);
            vm.expectRevert();
            _matchWithFees(taker, _one(maker), tf, _u(mf), 1, _u(0));
            vm.expectRevert();
            _matchWithFees(taker, _one(maker), tf, _u(mf), 0, _u(1));
            _matchWithFees(taker, _one(maker), tf, _u(mf), 0, _u(0)); // fee-free settles
            vm.revertTo(snapshot);
        }
    }

    /// While paused, matchOrders and performOrderChecks both revert.
    function test_poc_paused_blocksMatchAndChecks() public {
        vm.prank(admin);
        exchange.pauseTrading();
        (OrderIntent memory taker, OrderIntent memory maker, uint256 tf, uint256 mf,,) = _shape(0);
        vm.expectRevert(Paused.selector);
        _matchWithFees(taker, _one(maker), tf, _u(mf), 0, _u(0));
        vm.prank(admin);
        vm.expectRevert(Paused.selector);
        exchange.performOrderChecks(maker, mf, 0);
    }

    /*//////////////////////////////////////////////////////////////
                        ORDER STATUS
    //////////////////////////////////////////////////////////////*/

    /// The same maker order twice in one call: the second fill overfills it and the call reverts.
    function test_poc_sameMakerOrderTwice_overfill_reverts() public {
        OrderIntent memory buy = _buyYes(bobPK, 80_000_000, 160_000_000);
        OrderIntent memory sell = _sellYes(carlaPK, 100_000_000, 50_000_000);
        OrderIntent[] memory makers = new OrderIntent[](2);
        makers[0] = sell;
        makers[1] = sell;
        uint256[] memory fills = new uint256[](2);
        fills[0] = 60_000_000;
        fills[1] = 60_000_000; // 120 > 100
        vm.expectRevert(MakingGtRemaining.selector);
        _matchWithFees(buy, makers, 60_000_000, fills, 0, new uint256[](2));
    }

    /*//////////////////////////////////////////////////////////////
                        FUZZ: CAP AND CONSERVATION ON EVERY MATCH TYPE
    //////////////////////////////////////////////////////////////*/

    /// Any fees within the caps, on every match type: USDC is conserved across all parties, the receiver gets
    /// exactly the fees, each fee is within 5% of that party's actual cash, and the exchange ends empty.
    struct Case {
        OrderIntent taker;
        OrderIntent maker;
        uint256 tf;
        uint256 mf;
        uint256 takerFee;
        uint256 makerFee;
        uint256 total;
        uint256 bob;
        uint256 carla;
        uint256 recv;
    }

    function testFuzz_poc_conservationAndCap_allMatchTypes(uint8 kind, uint256 takerFee, uint256 makerFee) public {
        Case memory c;
        uint256 tMax;
        uint256 mMax;
        (c.taker, c.maker, c.tf, c.mf, tMax, mMax) = _shape(kind % 4);
        c.takerFee = bound(takerFee, 0, tMax);
        c.makerFee = bound(makerFee, 0, mMax);
        c.total = _usdcTotal();
        c.bob = usdc.balanceOf(bob);
        c.carla = usdc.balanceOf(carla);
        c.recv = usdc.balanceOf(feeReceiver);
        _matchWithFees(c.taker, _one(c.maker), c.tf, _u(c.mf), c.takerFee, _u(c.makerFee));
        _checkCase(c);
    }

    /// @dev USDC is conserved, the receiver gets exactly the fees, each fee is within 5% of that party's actual
    /// cash (net of its own fee), and the exchange ends empty.
    function _checkCase(Case memory c) internal {
        assertEq(_usdcTotal(), c.total, "USDC conserved");
        assertEq(usdc.balanceOf(feeReceiver) - c.recv, c.takerFee + c.makerFee, "receiver gets exactly the fees");
        uint256 bobCash = c.taker.side == Side.BUY
            ? c.bob - usdc.balanceOf(bob) - c.takerFee
            : usdc.balanceOf(bob) + c.takerFee - c.bob;
        uint256 carlaCash = c.maker.side == Side.BUY
            ? c.carla - usdc.balanceOf(carla) - c.makerFee
            : usdc.balanceOf(carla) + c.makerFee - c.carla;
        assertLe(c.takerFee, bobCash * 500 / 10_000, "taker fee within cap of actual cash");
        assertLe(c.makerFee, carlaCash * 500 / 10_000, "maker fee within cap of actual cash");
        _assertExchangeEmpty();
    }

    /*//////////////////////////////////////////////////////////////
                        HELPERS
    //////////////////////////////////////////////////////////////*/

    function _usdcTotal() internal view returns (uint256) {
        return usdc.balanceOf(bob) + usdc.balanceOf(carla) + usdc.balanceOf(feeReceiver)
            + usdc.balanceOf(address(exchange)) + usdc.balanceOf(address(ctf))
            + usdc.balanceOf(address(ExtendedCTF(address(ctf)).baseCTF()));
    }

    function _assertExchangeEmpty() internal {
        assertEq(usdc.balanceOf(address(exchange)), 0, "exchange USDC");
        assertEq(getCTFBalance(address(exchange), yes), 0, "exchange YES");
        assertEq(getCTFBalance(address(exchange), no), 0, "exchange NO");
    }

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

    /// @dev Fixed single-maker shapes (same as MatchOrdersFees): 0 = BUY vs SELL, 1 = SELL vs BUY, 2 = MINT, 3 = MERGE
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
            return (_buyYes(bobPK, 55_000_000, 100_000_000), _sellYes(carlaPK, 100_000_000, 50_000_000), 55_000_000,
                100_000_000, 2_500_000, 2_500_000);
        }
        if (kind == 1) {
            return (_sellYes(bobPK, 100_000_000, 45_000_000), _buyYes(carlaPK, 50_000_000, 100_000_000), 100_000_000,
                50_000_000, 2_500_000, 2_500_000);
        }
        if (kind == 2) {
            return (_buyYes(bobPK, 60_000_000, 100_000_000), _buyNo(carlaPK, 45_000_000, 100_000_000), 60_000_000,
                45_000_000, 2_250_000, 2_250_000);
        }
        return (_sellYes(bobPK, 100_000_000, 40_000_000), _sellNo(carlaPK, 100_000_000, 55_000_000), 100_000_000,
            100_000_000, 2_250_000, 2_250_000);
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

    function _u(uint256 a) internal pure returns (uint256[] memory values) {
        values = new uint256[](1);
        values[0] = a;
    }
}

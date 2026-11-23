// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { CTFExchange } from "exchange/CTFExchange.sol";

contract FeesTest is BaseExchangeTest {
    function test_defaults() public {
        assertEq(exchange.getMaxFeeRate(), 500);
        assertEq(exchange.getFeeReceiver(), feeReceiver);
    }

    function test_constructor_zeroReceiver_reverts() public {
        vm.expectRevert(InvalidFeeReceiver.selector);
        new CTFExchange(address(usdc), address(ctf), address(0), address(0), address(0));
    }

    function test_setFeeReceiver() public {
        address newReceiver = makeAddr("newReceiver");

        vm.expectRevert(NotAdmin.selector);
        vm.prank(bob);
        exchange.setFeeReceiver(newReceiver);

        vm.expectRevert(InvalidFeeReceiver.selector);
        vm.prank(admin);
        exchange.setFeeReceiver(address(0));

        vm.expectEmit(true, true, true, true, address(exchange));
        emit FeeReceiverUpdated(newReceiver);
        vm.prank(admin);
        exchange.setFeeReceiver(newReceiver);
        assertEq(exchange.getFeeReceiver(), newReceiver);
    }

    function test_setMaxFeeRate() public {
        vm.expectRevert(NotAdmin.selector);
        vm.prank(bob);
        exchange.setMaxFeeRate(100);

        vm.expectEmit(true, true, true, true, address(exchange));
        emit MaxFeeRateUpdated(9_999);
        vm.prank(admin);
        exchange.setMaxFeeRate(9_999);
        assertEq(exchange.getMaxFeeRate(), 9_999);

        vm.expectRevert(MaxFeeRateExceedsCeiling.selector);
        vm.prank(admin);
        exchange.setMaxFeeRate(10_000);
    }

    function test_validateFee_boundaries() public {
        // cap 500 bps (default)
        exchange.validateFee(0, 0);
        exchange.validateFee(5, 100);

        vm.expectRevert(FeeExceedsMaxRate.selector);
        exchange.validateFee(6, 100);

        // 19 * 500 / 10_000 floors to 0, so any non-zero fee fails
        vm.expectRevert(FeeExceedsMaxRate.selector);
        exchange.validateFee(1, 19);

        // cap 0 = no limit
        vm.prank(admin);
        exchange.setMaxFeeRate(0);
        exchange.validateFee(1e30, 1);
    }

    function testFuzz_validateFee(uint256 fee, uint256 cash, uint256 rate) public {
        rate = bound(rate, 0, 9_999);
        cash = bound(cash, 0, type(uint128).max);
        vm.prank(admin);
        exchange.setMaxFeeRate(rate);

        bool allowed = fee == 0 || rate == 0 || fee <= cash * rate / 10_000;
        if (!allowed) vm.expectRevert(FeeExceedsMaxRate.selector);
        exchange.validateFee(fee, cash);
    }
}

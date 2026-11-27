// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { OrderIntent } from "exchange/libraries/OrderStructs.sol";

/// @notice Market creation is separate from administration: a market creator can only register tokens, and admins
/// manage creators and keep every other privilege. (The base setup makes `admin` a creator for the other tests.)
contract MarketCreatorTest is BaseExchangeTest {
    address internal creator = address(0xC1EA7);
    address internal otherAdmin = address(0xAD2); // an admin without the creator role

    function setUp() public override {
        super.setUp();
        vm.prank(admin);
        exchange.addAdmin(otherAdmin);
    }

    function test_admin_addsAndRemovesCreator() public {
        vm.expectEmit(true, true, false, false, address(exchange));
        emit NewMarketCreator(creator, admin);
        vm.prank(admin);
        exchange.addMarketCreator(creator);
        assertTrue(exchange.isMarketCreator(creator), "added");
        assertEq(exchange.marketCreators(creator), 1, "stored");

        vm.expectEmit(true, true, false, false, address(exchange));
        emit RemovedMarketCreator(creator, admin);
        vm.prank(admin);
        exchange.removeMarketCreator(creator);
        assertFalse(exchange.isMarketCreator(creator), "removed");
    }

    function test_nonAdmin_cannotManageCreators() public {
        _addCreator();
        vm.startPrank(creator);
        vm.expectRevert(NotAdmin.selector);
        exchange.addMarketCreator(address(0xD00D));
        vm.expectRevert(NotAdmin.selector);
        exchange.removeMarketCreator(creator);
        vm.stopPrank();

        vm.expectRevert(NotAdmin.selector);
        vm.prank(bob); // an operator
        exchange.addMarketCreator(bob);
    }

    function test_addZeroCreator_reverts() public {
        vm.expectRevert(InvalidMarketCreator.selector);
        vm.prank(admin);
        exchange.addMarketCreator(address(0));
    }

    function test_creator_canRegisterToken() public {
        _addCreator();
        vm.prank(creator);
        exchange.registerToken(1001, 1002, bytes32(uint256(7)), bytes32(uint256(8)));
        assertEq(exchange.getComplement(1001), 1002, "registered");
        assertEq(exchange.getComplement(1002), 1001, "registered");
    }

    /// No admin bypass: an admin without the creator role can't register tokens
    function test_admin_cannotRegisterToken() public {
        vm.expectRevert(NotMarketCreator.selector);
        vm.prank(otherAdmin);
        exchange.registerToken(1001, 1002, bytes32(uint256(7)), bytes32(uint256(8)));
    }

    /// The creator role grants nothing else: every admin and operator function reverts for it
    function test_creator_cannotAdminOrOperate() public {
        _addCreator();
        OrderIntent memory none;
        vm.startPrank(creator);
        vm.expectRevert(NotAdmin.selector);
        exchange.addAdmin(creator);
        vm.expectRevert(NotAdmin.selector);
        exchange.removeAdmin(admin);
        vm.expectRevert(NotAdmin.selector);
        exchange.addOperator(creator);
        vm.expectRevert(NotAdmin.selector);
        exchange.removeOperator(bob);
        vm.expectRevert(NotAdmin.selector);
        exchange.pauseTrading();
        vm.expectRevert(NotAdmin.selector);
        exchange.unpauseTrading();
        vm.expectRevert(NotAdmin.selector);
        exchange.setUserPauseBlockInterval(1);
        vm.expectRevert(NotAdmin.selector);
        exchange.setFeeReceiver(creator);
        vm.expectRevert(NotAdmin.selector);
        exchange.setMaxFeeRate(1);
        vm.expectRevert(NotAdmin.selector);
        exchange.setProxyFactory(creator);
        vm.expectRevert(NotAdmin.selector);
        exchange.setSafeFactory(creator);
        vm.expectRevert(NotAdmin.selector);
        exchange.renounceAdminRole();
        vm.expectRevert(NotOperator.selector);
        exchange.renounceOperatorRole();
        vm.expectRevert(NotOperator.selector);
        exchange.matchOrders(none, new OrderIntent[](0), 0, new uint256[](0), 0, new uint256[](0));
        vm.expectRevert(NotOperator.selector);
        exchange.performOrderChecks(none, 0, 0);
        vm.stopPrank();
        assertFalse(exchange.isAdmin(creator), "not an admin");
        assertFalse(exchange.isOperator(creator), "not an operator");
    }

    /// A removed creator is blocked at once; tokens it registered earlier stay registered
    function test_removedCreator_cannotRegister() public {
        _addCreator();
        vm.prank(creator);
        exchange.registerToken(1001, 1002, bytes32(uint256(7)), bytes32(uint256(8)));

        vm.prank(admin);
        exchange.removeMarketCreator(creator);
        vm.expectRevert(NotMarketCreator.selector);
        vm.prank(creator);
        exchange.registerToken(2001, 2002, bytes32(uint256(9)), bytes32(uint256(10)));
        assertEq(exchange.getComplement(1001), 1002, "earlier registration stays");
    }

    function _addCreator() internal {
        vm.prank(admin);
        exchange.addMarketCreator(creator);
    }
}

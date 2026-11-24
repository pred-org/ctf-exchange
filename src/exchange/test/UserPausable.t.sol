// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { OrderIntent, Side, Intent } from "exchange/libraries/OrderStructs.sol";
import { IUserPausableEE } from "exchange/interfaces/IUserPausable.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

/// @notice A user can pause its own account on-chain. The pause only takes effect `userPauseBlockInterval` blocks
/// later, so it can't make a match that is already in flight revert; once effective, none of the user's orders
/// can be filled until it unpauses.
contract UserPausableTest is BaseExchangeTest, IUserPausableEE {
    function setUp() public override {
        super.setUp();
        _mintTestTokens(bob, address(exchange), 1_000_000_000);
        _mintTestTokens(carla, address(exchange), 1_000_000_000);
        // Let the exchange move tokens it holds through the ExtendedCTF wrapper
        address baseCtf = address(ExtendedCTF(address(ctf)).baseCTF());
        vm.prank(address(exchange));
        IERC1155(baseCtf).setApprovalForAll(address(ctf), true);
    }

    function test_defaults() public {
        assertEq(exchange.userPauseBlockInterval(), 100);
        assertEq(exchange.userPausedBlockAt(bob), 0);
        assertFalse(exchange.isUserPaused(bob));
    }

    function test_pauseUser_schedulesAndEmits() public {
        uint256 start = block.number;
        vm.expectEmit(true, true, true, true, address(exchange));
        emit UserPaused(bob, start + 100);
        vm.prank(bob);
        exchange.pauseUser();
        assertEq(exchange.userPausedBlockAt(bob), start + 100);

        vm.roll(start + 99);
        assertFalse(exchange.isUserPaused(bob), "not yet effective");
        vm.roll(start + 100);
        assertTrue(exchange.isUserPaused(bob), "effective");
    }

    function test_pauseUser_twice_reverts() public {
        vm.startPrank(bob);
        exchange.pauseUser();
        vm.expectRevert(UserAlreadyPaused.selector);
        exchange.pauseUser();

        vm.roll(block.number + 100);
        vm.expectRevert(UserAlreadyPaused.selector);
        exchange.pauseUser();
        vm.stopPrank();
    }

    /// The maker pauses while its order is on the book: a match before the pause takes effect still settles, one at
    /// the effective block reverts.
    function test_pausedMaker_onlyAfterInterval() public {
        (OrderIntent memory buy, OrderIntent[] memory sells) = _orders();
        uint256 start = block.number;
        vm.prank(carla);
        exchange.pauseUser();

        vm.roll(start + 99);
        _fillQuarter(buy, sells);

        vm.roll(start + 100);
        vm.expectRevert(UserIsPaused.selector);
        _fillQuarter(buy, sells);
    }

    /// The taker pauses: a match one block before the pause takes effect still settles, one at the effective
    /// block reverts.
    function test_pausedTaker_onlyAfterInterval() public {
        (OrderIntent memory buy, OrderIntent[] memory sells) = _orders();
        uint256 start = block.number;
        vm.prank(bob);
        exchange.pauseUser();

        vm.roll(start + 99);
        _fillQuarter(buy, sells);

        vm.roll(start + 100);
        vm.expectRevert(UserIsPaused.selector);
        _fillQuarter(buy, sells);
    }

    /// Lowering the interval applies to pauses requested after the change.
    function test_lowerInterval_appliesToNewPauses() public {
        vm.prank(admin);
        exchange.setUserPauseBlockInterval(10);
        uint256 start = block.number;
        vm.prank(bob);
        exchange.pauseUser();
        assertEq(exchange.userPausedBlockAt(bob), start + 10);

        vm.roll(start + 9);
        assertFalse(exchange.isUserPaused(bob), "not yet effective");
        vm.roll(start + 10);
        assertTrue(exchange.isUserPaused(bob), "effective");
    }

    function test_validateOrder_pausedUser_reverts() public {
        (OrderIntent memory buy,) = _orders();
        vm.prank(bob);
        exchange.pauseUser();
        vm.roll(block.number + 100);

        vm.expectRevert(UserIsPaused.selector);
        exchange.validateOrder(buy);
    }

    function test_unpause_restoresAndEmits() public {
        (OrderIntent memory buy, OrderIntent[] memory sells) = _orders();
        vm.prank(bob);
        exchange.pauseUser();
        vm.roll(block.number + 100);

        vm.expectEmit(true, true, true, true, address(exchange));
        emit UserUnpaused(bob);
        vm.prank(bob);
        exchange.unpauseUser();
        assertEq(exchange.userPausedBlockAt(bob), 0);
        _fillQuarter(buy, sells);
    }

    /// Unpausing before the pause takes effect cancels it.
    function test_unpause_beforeEffective_cancelsSchedule() public {
        (OrderIntent memory buy, OrderIntent[] memory sells) = _orders();
        uint256 start = block.number;
        vm.prank(bob);
        exchange.pauseUser();

        vm.roll(start + 50);
        vm.prank(bob);
        exchange.unpauseUser();

        vm.roll(start + 100);
        assertFalse(exchange.isUserPaused(bob));
        _fillQuarter(buy, sells);
    }

    function test_setUserPauseBlockInterval_adminOnly_max_emits() public {
        vm.expectRevert(NotAdmin.selector);
        vm.prank(bob);
        exchange.setUserPauseBlockInterval(10);

        vm.expectEmit(true, true, true, true, address(exchange));
        emit UserPauseBlockIntervalUpdated(100, 302_400);
        vm.prank(admin);
        exchange.setUserPauseBlockInterval(302_400);
        assertEq(exchange.userPauseBlockInterval(), 302_400);

        vm.expectRevert(ExceedsMaxPauseInterval.selector);
        vm.prank(admin);
        exchange.setUserPauseBlockInterval(302_401);
    }

    /// A pause already scheduled keeps its block when the admin changes the interval.
    function test_intervalChange_doesNotMoveScheduledPause() public {
        uint256 start = block.number;
        vm.prank(bob);
        exchange.pauseUser();
        vm.prank(admin);
        exchange.setUserPauseBlockInterval(1000);

        vm.roll(start + 100);
        assertTrue(exchange.isUserPaused(bob));
    }

    /// @dev Bob buys 100 YES at 0.50 from Carla
    function _orders() internal returns (OrderIntent memory buy, OrderIntent[] memory sells) {
        buy = _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
        sells = new OrderIntent[](1);
        sells[0] = _createAndSignOrder(carlaPK, yes, 100_000_000, 50_000_000, Side.SELL, questionID, Intent.SHORT);
    }

    /// @dev Fills a quarter of both orders: 25 YES for 12.5 USDC
    function _fillQuarter(OrderIntent memory buy, OrderIntent[] memory sells) internal {
        uint256[] memory makerFills = new uint256[](1);
        makerFills[0] = 25_000_000;
        vm.prank(admin);
        _match(buy, sells, 12_500_000, makerFills);
    }
}

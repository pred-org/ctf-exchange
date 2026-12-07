// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { BaseExchangeTest } from "exchange/test/BaseExchangeTest.sol";
import { OrderIntent, Side, Intent, SignatureType } from "exchange/libraries/OrderStructs.sol";
import { IUserPausableEE } from "exchange/interfaces/IUserPausable.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

contract MockProxyFactory {
    address internal immutable impl;

    constructor(address _impl) {
        impl = _impl;
    }

    function getImplementation() external view returns (address) {
        return impl;
    }
}

contract MockSafeFactory {
    address public immutable masterCopy;

    constructor(address _masterCopy) {
        masterCopy = _masterCopy;
    }
}

/// @notice A pause stops an order if either its maker (the funds holder) or its signer has paused. For a proxy or Safe
/// order the maker is the wallet and the signer is the EOA that owns it, so a pause from either one stops the order.
/// Dave signs for his wallet; Bob is the counterparty.
contract UserPausableSignerTest is BaseExchangeTest, IUserPausableEE {
    uint256 internal davePK = 0xDA7E;
    address internal dave;

    function setUp() public override {
        super.setUp();
        dave = vm.addr(davePK);
        vm.label(dave, "dave");
        _mintTestTokens(bob, address(exchange), 1_000_000_000);
        // Let the exchange move tokens it holds through the ExtendedCTF wrapper
        address baseCtf = address(ExtendedCTF(address(ctf)).baseCTF());
        vm.prank(address(exchange));
        IERC1155(baseCtf).setApprovalForAll(address(ctf), true);
    }

    function test_signerPause_blocksProxyWalletOrder() public {
        _signerPauseBlocks(_proxyWallet(), SignatureType.POLY_PROXY);
    }

    function test_signerPause_blocksSafeOrder() public {
        _signerPauseBlocks(_safe(), SignatureType.POLY_GNOSIS_SAFE);
    }

    /// A pause from the wallet itself still stops its orders, as before
    function test_walletPause_blocksWalletOrder() public {
        address wallet = _proxyWallet();
        OrderIntent memory sell = _walletSell(wallet, SignatureType.POLY_PROXY);
        OrderIntent memory buy = _buy();
        uint256 start = block.number;
        vm.prank(wallet);
        exchange.pauseUser();

        vm.roll(start + 100);
        vm.expectRevert(UserIsPaused.selector);
        _fillQuarter(buy, sell);
    }

    /// Unpausing the signer makes its wallet's orders fillable again
    function test_signerUnpause_restoresWalletOrder() public {
        address wallet = _proxyWallet();
        OrderIntent memory sell = _walletSell(wallet, SignatureType.POLY_PROXY);
        OrderIntent memory buy = _buy();
        vm.prank(dave);
        exchange.pauseUser();
        vm.roll(block.number + 100);
        vm.expectRevert(UserIsPaused.selector);
        _fillQuarter(buy, sell);

        vm.prank(dave);
        exchange.unpauseUser();
        _fillQuarter(buy, sell);
    }

    /// A signer's pause only covers orders it signed: other users' orders still fill
    function test_signerPause_doesNotAffectOtherUsers() public {
        _mintTestTokens(carla, address(exchange), 1_000_000_000);
        OrderIntent memory sell =
            _createAndSignOrder(carlaPK, yes, 100_000_000, 50_000_000, Side.SELL, questionID, Intent.SHORT);
        vm.prank(dave);
        exchange.pauseUser();
        vm.roll(block.number + 100);
        _fillQuarter(_buy(), sell);
    }

    /// @dev Dave (the signer) pauses: his wallet's order fills at +99 and is blocked from +100, on matchOrders and
    /// validateOrder
    function _signerPauseBlocks(address wallet, SignatureType sigType) internal {
        OrderIntent memory sell = _walletSell(wallet, sigType);
        OrderIntent memory buy = _buy();
        uint256 start = block.number;
        vm.prank(dave);
        exchange.pauseUser();

        vm.roll(start + 99);
        _fillQuarter(buy, sell);

        vm.roll(start + 100);
        vm.expectRevert(UserIsPaused.selector);
        _fillQuarter(buy, sell);
        vm.expectRevert(UserIsPaused.selector);
        exchange.validateOrder(sell);
    }

    function _proxyWallet() internal returns (address wallet) {
        MockProxyFactory factory = new MockProxyFactory(address(0xBEEF));
        vm.prank(admin);
        exchange.setProxyFactory(address(factory));
        wallet = exchange.getPolyProxyWalletAddress(dave);
        _mintTestTokens(wallet, address(exchange), 1_000_000_000);
    }

    function _safe() internal returns (address safe) {
        MockSafeFactory factory = new MockSafeFactory(address(0xCAFE));
        vm.prank(admin);
        exchange.setSafeFactory(address(factory));
        safe = exchange.getSafeAddress(dave);
        _mintTestTokens(safe, address(exchange), 1_000_000_000);
    }

    /// @dev The wallet SELLs 100 YES at 0.50; Dave signs for it
    function _walletSell(address wallet, SignatureType sigType) internal returns (OrderIntent memory o) {
        o = _createOrder(wallet, yes, 100_000_000, 50_000_000, Side.SELL, questionID, Intent.SHORT);
        o.order.signer = dave;
        o.order.signatureType = sigType;
        o.order.signature = _signMessage(davePK, exchange.hashOrder(o.order));
    }

    /// @dev Bob BUYs 100 YES at 0.50
    function _buy() internal returns (OrderIntent memory) {
        return _createAndSignOrder(bobPK, yes, 50_000_000, 100_000_000, Side.BUY, questionID, Intent.LONG);
    }

    /// @dev Fills a quarter of both orders: 25 YES for 12.5 USDC
    function _fillQuarter(OrderIntent memory buy, OrderIntent memory sell) internal {
        OrderIntent[] memory sells = new OrderIntent[](1);
        sells[0] = sell;
        uint256[] memory makerFills = new uint256[](1);
        makerFills[0] = 25_000_000;
        vm.prank(admin);
        _match(buy, sells, 12_500_000, makerFills);
    }
}

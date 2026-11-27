// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { TestHelper } from "dev/TestHelper.sol";
import { USDC } from "dev/mocks/USDC.sol";
import { Deployer } from "dev/util/Deployer.sol";

import { IERC20 } from "openzeppelin-contracts/token/ERC20/IERC20.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";

import { CTFExchange } from "exchange/CTFExchange.sol";
import { IAuthEE } from "exchange/interfaces/IAuth.sol";
import { IFeesEE } from "exchange/interfaces/IFees.sol";
import { ITradingEE } from "exchange/interfaces/ITrading.sol";
import { IPausableEE } from "exchange/interfaces/IPausable.sol";
import { IRegistryEE } from "exchange/interfaces/IRegistry.sol";
import { ISignaturesEE } from "exchange/interfaces/ISignatures.sol";

import { IConditionalTokens } from "exchange/interfaces/IConditionalTokens.sol";

import { CalculatorHelper } from "exchange/libraries/CalculatorHelper.sol";
import { Order, OrderIntent, Side, MatchType, OrderStatus, SignatureType, Intent } from "exchange/libraries/OrderStructs.sol";

import { ExtendedCTF } from "dev/mocks/ExtendedCTF.sol";

// import { ConditionalTokens } from "conditional-tokens-contracts-private/contracts/ConditionalTokens.sol";

contract BaseExchangeTest is TestHelper, IAuthEE, IFeesEE, IRegistryEE, IPausableEE, ITradingEE, ISignaturesEE {
    mapping(address => mapping(address => mapping(uint256 => uint256))) private _checkpoints1155;

    USDC public usdc;
    IConditionalTokens public ctf;
    CTFExchange public exchange;

    bytes32 public constant questionID = hex"1234";
    bytes32 public conditionId;
    uint256 public yes;
    uint256 public no;

    address public admin = alice;
    address public feeReceiver;
    uint256 internal bobPK = 0xB0B;
    uint256 internal carlaPK = 0xCA414;
    address public bob;
    address public carla;

    // ERC20 transfer event
    event Transfer(address indexed from, address indexed to, uint256 value);

    // ERC1155 transfer event
    event TransferSingle(
        address indexed operator, address indexed from, address indexed to, uint256 id, uint256 amount
    );

    function setUp() public virtual {
        bob = vm.addr(bobPK);
        vm.label(bob, "bob");
        carla = vm.addr(carlaPK);
        vm.label(carla, "carla");

        usdc = new USDC();
        vm.label(address(usdc), "USDC");
        address baseCTF = Deployer.ConditionalTokens();
        ctf = IConditionalTokens(address(new ExtendedCTF(baseCTF)));
        vm.label(address(ctf), "CTF");

        // Set the collateral token and oracle for the ExtendedCTF
        vm.startPrank(admin);
        ExtendedCTF(address(ctf)).setWcol(IERC20(address(usdc)));
        ExtendedCTF(address(ctf)).setOracle(admin);
        vm.stopPrank();

        conditionId = _prepareCondition(admin, questionID);
        yes = _getPositionId(2);
        no = _getPositionId(1);

        // Dedicated fee receiver that never trades
        feeReceiver = makeAddr("feeReceiver");

        vm.startPrank(admin);
        exchange = new CTFExchange(address(usdc), address(ctf), address(0), address(0), feeReceiver);
        exchange.addMarketCreator(admin); // registering tokens takes the market creator role
        exchange.registerToken(yes, no, conditionId, questionID);
        exchange.addOperator(bob);
        exchange.addOperator(carla);
        vm.stopPrank();
    }

    function _prepareCondition(address oracle, bytes32 _questionId) internal returns (bytes32) {
        ctf.prepareCondition(oracle, _questionId, 2);
        return ctf.getConditionId(oracle, _questionId, 2);
    }

    function _getPositionId(uint256 indexSet) internal view returns (uint256) {
        return ctf.getPositionId(IERC20(address(usdc)), ctf.getCollectionId(bytes32(0), conditionId, indexSet));
    }

    function _createAndSignOrder(uint256 pk, uint256 tokenId, uint256 makerAmount, uint256 takerAmount, Side side, bytes32 questionId, Intent intent)
        internal
        returns (OrderIntent memory)
    {
        address maker = vm.addr(pk);
        OrderIntent memory orderIntent = _createOrder(maker, tokenId, makerAmount, takerAmount, side, questionId, intent);
        orderIntent.order.signature = _signMessage(pk, exchange.hashOrder(orderIntent.order));
        return orderIntent;
    }

    function _createOrder(address maker, uint256 tokenId, uint256 makerAmount, uint256 takerAmount, Side side, bytes32 questionId, Intent intent)
        internal
        pure
        returns (OrderIntent memory)
    {
        uint256 price;
        uint256 quantity;
        if (makerAmount == 0 || takerAmount == 0) {
            price = 0;
            quantity = 0;
        } else if (side == Side.BUY) {
            // Check for overflow: if makerAmount * 1e6 would overflow, cap the price to 1e6
            if (makerAmount > type(uint256).max / 1e6) {
                price = 1e6;
            } else {
                price = (makerAmount * 1e6) / takerAmount;
                // Cap price to 1e6 to prevent issues later
                if (price > 1e6) price = 1e6;
            }
            quantity = takerAmount;
        } else {
            // Check for overflow: if takerAmount * 1e6 would overflow, cap the price to 1e6
            if (takerAmount > type(uint256).max / 1e6) {
                price = 1e6;
            } else {
                price = (takerAmount * 1e6) / makerAmount;
                // Cap price to 1e6 to prevent issues later
                if (price > 1e6) price = 1e6;
            }
            quantity = makerAmount;
        }

        bool isYes = true;
        if (intent == Intent.LONG) {
            if (side == Side.BUY) {
                isYes = true;
            } else {
                isYes = false;
            }
        } else {
            if (side == Side.SELL) {
                isYes = true;
            } else {
                isYes = false;
            }
        }
        if (!isYes) {
            // Ensure price doesn't exceed 1e6 to prevent underflow
            if (price > 1e6) {
                price = 0;
            } else {
                price = 1e6 - price;
            }
        }

        Order memory order = Order({
            salt: 1,
            signer: maker,
            maker: maker,
            taker: address(0),
            price: price,
            quantity: quantity,
            intent: intent,
            questionId: questionId,
            signatureType: SignatureType.EOA,
            signature: new bytes(0)
        });
        OrderIntent memory orderIntent = OrderIntent({
            order: order,
            tokenId: tokenId,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            side: side
        });
        return orderIntent;
    }

    function _signMessage(uint256 pk, bytes32 message) internal returns (bytes memory sig) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, message);
        sig = abi.encodePacked(r, s, v);
    }

    function _mintTestTokens(address to, address spender, uint256 amount) internal {
        uint256[] memory partition = new uint256[](2);
        partition[0] = 1;
        partition[1] = 2;

        vm.startPrank(to);
        approve(address(usdc), address(ctf), type(uint256).max);

        dealAndApprove(address(usdc), to, spender, amount);
        IERC1155(address(ctf)).setApprovalForAll(spender, true);
        // Also set approval on the base CTF contract for ExtendedCTF wrapper
        // since ExtendedCTF will be calling baseCTF's safeTransferFrom on behalf of the exchange
        IERC1155(address(ExtendedCTF(address(ctf)).baseCTF())).setApprovalForAll(address(ctf), true);

        uint256 splitAmount = amount / 2;
        IConditionalTokens(ctf).splitPosition(IERC20(address(usdc)), bytes32(0), conditionId, partition, splitAmount);
        vm.stopPrank();
    }

    function _mintSpecificToken(address to, uint256 tokenId, uint256 amount) internal {
        // For testing, we'll mint the specific token by splitting and then transferring the desired amount
        uint256[] memory partition = new uint256[](2);
        partition[0] = 1;
        partition[1] = 2;

        vm.startPrank(to);
        approve(address(usdc), address(ctf), type(uint256).max);
        
        // Mint both tokens first
        dealAndApprove(address(usdc), to, address(ctf), amount * 2);
        IConditionalTokens(ctf).splitPosition(IERC20(address(usdc)), bytes32(0), conditionId, partition, amount);
        
        // Transfer the opposite token to a burn address to simulate only having the desired token
        if (tokenId == yes) {
            // Keep YES tokens, burn NO tokens
            IERC1155(address(ctf)).safeTransferFrom(to, address(0), no, amount, "");
        } else if (tokenId == no) {
            // Keep NO tokens, burn YES tokens
            IERC1155(address(ctf)).safeTransferFrom(to, address(0), yes, amount, "");
        }
        vm.stopPrank();
    }

    function assertCollateralBalance(address _who, uint256 _amount) public {
        assertBalance(address(usdc), _who, _amount);
    }

    function assertCTFBalance(address _who, uint256 _tokenId, uint256 _amount) public {
        assertBalance1155(address(ctf), _who, _tokenId, _amount);
    }

    function checkpointCollateral(address _who) public {
        checkpointBalance(address(usdc), _who);
    }

    function checkpointCTF(address _who, uint256 _tokenId) public {
        checkpointBalance1155(address(ctf), _who, _tokenId);
    }

    function getCTFBalance(address _who, uint256 _tokenId) public view returns (uint256) {
        return IERC1155(address(ctf)).balanceOf(_who, _tokenId);
    }

    function assertBalance1155(address _token, address _who, uint256 _tokenId, uint256 _amount) public {
        assertEq(getCTFBalance(_who, _tokenId), _checkpoints1155[_token][_who][_tokenId] + _amount);
    }

    function checkpointBalance1155(address _token, address _who, uint256 _tokenId) public {
        _checkpoints1155[_token][_who][_tokenId] = getCTFBalance(_who, _tokenId);
    }

    function calculatePrice(uint256 makerAmount, uint256 takerAmount, Side side) public pure returns (uint256) {
        return CalculatorHelper._calculatePrice(makerAmount, takerAmount, side);
    }

    /// @dev matchOrders with zero taker and maker fees
    function _match(
        OrderIntent memory takerOrder,
        OrderIntent[] memory makerOrders,
        uint256 takerFillAmount,
        uint256[] memory makerFillAmounts
    ) internal {
        exchange.matchOrders(
            takerOrder, makerOrders, takerFillAmount, makerFillAmounts, 0, new uint256[](makerOrders.length)
        );
    }

    /// @dev True if `code` contains a PUSH4 (0x63) of `sel`, i.e. the selector is in the function dispatcher.
    function _codeHasPush4(bytes memory code, bytes4 sel) internal pure returns (bool) {
        if (code.length < 5) return false;
        for (uint256 i = 0; i + 4 < code.length; i++) {
            if (
                code[i] == 0x63 && code[i + 1] == sel[0] && code[i + 2] == sel[1] && code[i + 3] == sel[2]
                    && code[i + 4] == sel[3]
            ) return true;
        }
        return false;
    }

    function _getTakingAmount(uint256 _making, uint256 _makerAmount, uint256 _takerAmount)
        internal
        pure
        returns (uint256)
    {
        return _making * _takerAmount / _makerAmount;
    }
}

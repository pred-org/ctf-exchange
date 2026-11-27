// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import { Auth } from "./mixins/Auth.sol";
import { Fees } from "./mixins/Fees.sol";
import { Assets } from "./mixins/Assets.sol";
import { Hashing } from "./mixins/Hashing.sol";
import { Trading } from "./mixins/Trading.sol";
import { Registry } from "./mixins/Registry.sol";
import { Pausable } from "./mixins/Pausable.sol";
import { Signatures } from "./mixins/Signatures.sol";
import { UserPausable } from "./mixins/UserPausable.sol";
import { AssetOperations } from "./mixins/AssetOperations.sol";

import { BaseExchange } from "./BaseExchange.sol";

import { Order, OrderIntent } from "./libraries/OrderStructs.sol";

/// @title CTF Exchange
/// @notice Implements logic for trading CTF assets
/// @author Pred
contract CTFExchange is
    BaseExchange,
    Auth,
    Assets,
    Fees,
    Pausable,
    AssetOperations,
    Hashing("Pred CTF Exchange", "2"),
    Registry,
    Signatures,
    UserPausable,
    Trading
{
    constructor(address _collateral, address _ctf, address _proxyFactory, address _safeFactory, address _feeReceiver)
        Assets(_collateral, _ctf)
        Signatures(_proxyFactory, _safeFactory)
        Fees(_feeReceiver)
    { }

    /*//////////////////////////////////////////////////////////////
                        PAUSE
    //////////////////////////////////////////////////////////////*/

    /// @notice Pause trading on the Exchange
    function pauseTrading() external onlyAdmin {
        _pauseTrading();
    }

    /// @notice Unpause trading on the Exchange
    function unpauseTrading() external onlyAdmin {
        _unpauseTrading();
    }

    /// @notice Sets the number of blocks after which a user's pause becomes effective
    /// @param _interval - The new user pause block interval
    function setUserPauseBlockInterval(uint256 _interval) external onlyAdmin {
        _setUserPauseBlockInterval(_interval);
    }

    /*//////////////////////////////////////////////////////////////
                        TRADING
    //////////////////////////////////////////////////////////////*/

    /// @notice Matches a taker order against a list of maker orders
    /// @param takerOrder       - The active order to be matched
    /// @param makerOrders      - The array of maker orders to be matched against the active order
    /// @param takerFillAmount  - The amount to fill on the taker order, always in terms of the maker amount. For a BUY
    /// taker it is the most it may spend: it is settled and recorded on what the makers consume and the rest is
    /// refunded. A SELL taker's whole amount is recorded.
    /// @param makerFillAmounts - The array of amounts to fill on the maker orders, always in terms of the maker amount
    /// @param takerFeeAmount   - The fee charged to the taker order, in collateral
    /// @param makerFeeAmounts  - The fees charged to the maker orders, in collateral
    function matchOrders(
        OrderIntent memory takerOrder,
        OrderIntent[] memory makerOrders,
        uint256 takerFillAmount,
        uint256[] memory makerFillAmounts,
        uint256 takerFeeAmount,
        uint256[] memory makerFeeAmounts
    ) external nonReentrant onlyOperator notPaused {
        _matchOrders(takerOrder, makerOrders, takerFillAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts);
    }

    /// @notice Validates an order and records its fill, for operators that settle orders themselves
    /// @param orderIntent  - The order being filled
    /// @param makingAmount - The amount to fill, always in terms of the maker amount
    /// @param fee          - The fee charged to the order, in collateral; validated against the max fee rate
    /// (BUY: on the collateral paid; SELL: on the proceeds). Pass 0 for a taker whose fee is validated after settlement.
    function performOrderChecks(OrderIntent memory orderIntent, uint256 makingAmount, uint256 fee)
        external
        onlyOperator
        notPaused
        returns (uint256, bytes32)
    {
        (uint256 takingAmount, bytes32 orderHash) = _performOrderChecks(orderIntent, makingAmount, fee);
        return (takingAmount, orderHash);
    }

    /*//////////////////////////////////////////////////////////////
                        FEES
    //////////////////////////////////////////////////////////////*/

    /// @notice Sets the address that receives every fee
    /// @param receiver - The new fee receiver, never the zero address
    function setFeeReceiver(address receiver) external onlyAdmin {
        _setFeeReceiver(receiver);
    }

    /// @notice Sets the maximum fee rate for trades
    /// @param rate - The new max fee rate in basis points, below 10_000; 0 disables the cap
    function setMaxFeeRate(uint256 rate) external onlyAdmin {
        _setMaxFeeRate(rate);
    }

    /*//////////////////////////////////////////////////////////////
                        CONFIGURATION
    //////////////////////////////////////////////////////////////*/

    /// @notice Sets a new Proxy Wallet factory for the Exchange
    /// @param _newProxyFactory - The new Proxy Wallet factory
    function setProxyFactory(address _newProxyFactory) external onlyAdmin {
        _setProxyFactory(_newProxyFactory);
    }

    /// @notice Sets a new safe factory for the Exchange
    /// @param _newSafeFactory  - The new Safe wallet factory
    function setSafeFactory(address _newSafeFactory) external onlyAdmin {
        _setSafeFactory(_newSafeFactory);
    }

    /// @notice Registers a tokenId, its complement, conditionId, and questionId for trading on the Exchange
    /// @param token        - The tokenId being registered
    /// @param complement   - The complement of the tokenId
    /// @param conditionId  - The CTF conditionId
    /// @param questionId   - The questionId associated with this token pair
    function registerToken(uint256 token, uint256 complement, bytes32 conditionId, bytes32 questionId)
        external
        onlyMarketCreator
    {
        _registerToken(token, complement, conditionId, questionId);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { IFees } from "../interfaces/IFees.sol";
import { IHashing } from "../interfaces/IHashing.sol";
import { ITrading } from "../interfaces/ITrading.sol";
import { IRegistry } from "../interfaces/IRegistry.sol";
import { ISignatures } from "../interfaces/ISignatures.sol";
import { IUserPausable } from "../interfaces/IUserPausable.sol";
import { IAssetOperations } from "../interfaces/IAssetOperations.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";

import { CalculatorHelper } from "../libraries/CalculatorHelper.sol";
import { Side, MatchType, OrderStatus, Intent, OrderIntent } from "../libraries/OrderStructs.sol";

/// @title Trading
/// @notice Implements logic for trading CTF assets
abstract contract Trading is IFees, ITrading, IHashing, IRegistry, ISignatures, IUserPausable, IAssetOperations {
    /// @notice Mapping of orders to their current status
    mapping(bytes32 => OrderStatus) public orderStatus;

    /// @notice Gets the status of an order
    /// @param orderHash    - The hash of the order
    function getOrderStatus(bytes32 orderHash) public view returns (OrderStatus memory) {
        return orderStatus[ orderHash];
    }

    /// @notice Validates an order
    /// @notice order - The order to be validated
    function validateOrder(OrderIntent memory orderIntent) public view {
        bytes32 orderHash = hashOrder(orderIntent.order);
        _validateOrder(orderHash, orderIntent);
    }

    function _validateOrder(bytes32 orderHash, OrderIntent memory order) internal view {
        // Validate signature
        validateOrderSignature(orderHash, order.order);

        // Validate the token to be traded
        validateTokenId(order.tokenId);

        // Validate that the order can be filled
        if (orderStatus[orderHash].isFilledOrCancelled) revert OrderFilledOrCancelled();

        // Validate that the user is not paused: the maker (the funds holder) and, for a proxy or Safe order, the EOA
        // that signs for it, so a pause from the signing key also stops its wallet's orders
        address maker = order.order.maker;
        address signer = order.order.signer;
        if (isUserPaused(maker) || (signer != maker && isUserPaused(signer))) revert UserIsPaused();
    }

    /// @notice Matches orders against each other
    /// Matches a taker order against a list of maker orders
    /// @param takerOrder       - The active order to be matched
    /// @param makerOrders      - The array of passive orders to be matched against the active order
    /// @param takerFillAmount  - The amount to fill on the taker order, in terms of the maker amount. For a BUY taker
    /// it is the most it may spend: it is settled and recorded on what the makers consume and the rest is refunded.
    /// A SELL taker's whole amount is recorded.
    /// @param makerFillAmounts - The array of amounts to fill on the maker orders, in terms of the maker amount
    /// @param takerFeeAmount   - The fee charged to the taker order, in collateral
    /// @param makerFeeAmounts  - The fees charged to the maker orders, in collateral
    function _matchOrders(
        OrderIntent memory takerOrder,
        OrderIntent[] memory makerOrders,
        uint256 takerFillAmount,
        uint256[] memory makerFillAmounts,
        uint256 takerFeeAmount,
        uint256[] memory makerFeeAmounts
    ) internal {
        if (makerOrders.length == 0) revert NoMakerOrders();
        if (makerOrders.length != makerFillAmounts.length || makerOrders.length != makerFeeAmounts.length) {
            revert MismatchedArrayLengths();
        }

        // The taker is validated now and recorded after the makers settle, on what executed. Its fee is validated
        // after the makers settle too, on the collateral actually spent or received.
        bytes32 orderHash = _validateOrderAndHash(takerOrder, takerFillAmount);
        (uint256 makerAssetId, uint256 takerAssetId) = _deriveAssetIds(takerOrder);

        // Transfer takerOrder making amount from taker order to the Exchange; a BUY taker also brings its fee
        _transfer(
            takerOrder.order.maker,
            address(this),
            makerAssetId,
            takerOrder.side == Side.BUY ? takerFillAmount + takerFeeAmount : takerFillAmount
        );

        uint256 executed;
        uint256 taking;
        {
            // Fill the maker orders; each maker fee is charged as that maker settles
            (uint256 takerUsed, uint256 cashValue) =
                _fillMakerOrders(takerOrder, makerOrders, makerFillAmounts, makerFeeAmounts, takerFillAmount);

            // A BUY taker is settled and recorded on the collateral the makers consumed: its minimum shares come from
            // that, and the rest of what was sent is refunded below. A SELL taker is recorded on its whole amount.
            executed = takerOrder.side == Side.BUY ? takerUsed : takerFillAmount;
            if (executed == 0) revert ZeroMakerAmount();
            taking = _recordFill(orderHash, takerOrder, executed, 0);

            // Charge the taker fee and transfer the order proceeds to the taker order maker.
            // The fee is capped on min(cash, shares - cash): the cash actually spent (BUY) or received (SELL) and the
            // shares traded, so a fill and its complement are capped the same.
            // takerFillAmount is the taker's shares for a SELL; a BUY's shares are the taking computed inside
            taking = _settleTakerOrder(takerOrder, taking, takerFeeAmount, cashValue, takerFillAmount);
        }

        {
            // Refund any leftover tokens pulled from the taker to the taker order
            uint256 refund = _getBalance(makerAssetId);
            if (refund > 0) _transfer(address(this), takerOrder.order.maker, makerAssetId, refund);
        }

        emit OrderFilled(
            orderHash,
            takerOrder.order.maker,
            address(this),
            makerAssetId,
            takerAssetId,
            executed,
            taking,
            takerFeeAmount
        );

        emit OrdersMatched(orderHash, takerOrder.order.maker, makerAssetId, takerAssetId, executed, taking);
    }

    /// @notice Charges the taker fee and transfers the order proceeds to the taker order maker
    /// @param takerOrder       - The taker order
    /// @param minTaking        - The minimum taking amount implied by the taker order's price
    /// @param fee              - The taker fee, in collateral
    /// @param cashValue        - Collateral actually spent (BUY) or actually received (SELL) by the taker
    /// @param takerShares      - The taker's shares, used as the fee-cap share leg for a SELL (a BUY uses its taking)
    /// @return taking          - The taker's taking amount, including any surplus
    function _settleTakerOrder(
        OrderIntent memory takerOrder,
        uint256 minTaking,
        uint256 fee,
        uint256 cashValue,
        uint256 takerShares
    ) internal returns (uint256 taking) {
        (, uint256 takerAssetId) = _deriveAssetIds(takerOrder);
        taking = _updateTakingWithSurplus(minTaking, takerAssetId);

        if (takerOrder.side == Side.BUY) {
            // BUY: the fee was pulled with the fill; it is paid out before the refund. The cap is on the cash spent
            // and the shares received (min of the two legs), so a BUY and its complementary SELL are capped the same.
            validateFee(fee, _feeBasis(cashValue, taking));
            _chargeFee(address(this), fee);

            // Every share bought goes to the taker
            _transfer(address(this), takerOrder.order.maker, takerAssetId, taking);
        } else {
            // SELL: fee deducted from the collateral actually received
            if (fee > cashValue) revert FeeExceedsProceeds();
            // Cap on the cash received and the shares sold (min of the two legs)
            validateFee(fee, _feeBasis(cashValue, takerShares));

            _transfer(address(this), takerOrder.order.maker, takerAssetId, taking - fee);
            _chargeFee(address(this), fee);
        }
    }

    /// @notice Fills the maker orders and measures the taker's side of them
    /// @param takerFillAmount  - The taker's making amount; the makers can never consume more
    /// @return takerUsed       - The taker's making asset the makers consumed
    /// @return cashValue       - Collateral the taker actually spends (BUY) or actually receives (SELL)
    function _fillMakerOrders(
        OrderIntent memory takerOrder,
        OrderIntent[] memory makerOrders,
        uint256[] memory makerFillAmounts,
        uint256[] memory makerFeeAmounts,
        uint256 takerFillAmount
    ) internal returns (uint256 takerUsed, uint256 cashValue) {
        uint256 takerReceived;
        uint256 length = makerOrders.length;
        uint256 i = 0;
        for (; i < length;) {
            (uint256 used, uint256 received) =
                _fillMakerOrder(takerOrder, makerOrders[i], makerFillAmounts[i], makerFeeAmounts[i]);
            takerUsed += used;
            takerReceived += received;
            unchecked {
                ++i;
            }
        }

        // The makers can only consume what the taker brought, never a balance already held by the Exchange
        if (takerUsed > takerFillAmount) revert AssetAccountingMismatch();

        // BUY: collateral spent = making minus the calculated refund. SELL: collateral actually received.
        cashValue = takerOrder.side == Side.BUY ? takerUsed : takerReceived;
    }

    /// @notice Fills a Maker order
    /// @param takerOrder   - The taker order
    /// @param makerOrder   - The maker order
    /// @param fillAmount   - The fill amount
    /// @param fee          - The maker fee, in collateral
    /// @return takerUsed       - Amount of the taker's making asset this fill consumes
    /// @return takerReceived   - Amount of the taker's taking asset this fill produces
    function _fillMakerOrder(
        OrderIntent memory takerOrder,
        OrderIntent memory makerOrder,
        uint256 fillAmount,
        uint256 fee
    ) internal returns (uint256, uint256) {
        MatchType matchType = _deriveMatchType(takerOrder, makerOrder);

        // Ensure taker order and maker order match
        _validateTakerAndMaker(takerOrder, makerOrder, matchType);

        (uint256 taking, bytes32 orderHash) = _performOrderChecks(makerOrder, fillAmount, fee);

        (uint256 makerAssetId, uint256 takerAssetId) = _deriveAssetIds(makerOrder);

        _fillFacingExchange(fillAmount, taking, makerOrder.order.maker, makerAssetId, takerAssetId, matchType, fee);

        emit OrderFilled(
            orderHash,
            makerOrder.order.maker,
            takerOrder.order.maker,
            makerAssetId,
            takerAssetId,
            fillAmount,
            taking,
            fee
        );

        return _takerLeg(matchType, fillAmount, taking);
    }

    /// @notice What one maker fill consumes from, and produces for, the taker
    /// COMPLEMENTARY: the maker's taking comes from the taker, the maker's making goes to the taker
    /// MINT (both BUY): the taker funds taking - making collateral and receives taking shares
    /// MERGE (both SELL): the taker supplies making shares and receives making - taking collateral
    function _takerLeg(MatchType matchType, uint256 making, uint256 taking)
        internal
        pure
        returns (uint256 takerUsed, uint256 takerReceived)
    {
        if (matchType == MatchType.COMPLEMENTARY) return (taking, making);
        if (matchType == MatchType.MINT) return (taking - making, taking);
        return (making, making - taking);
    }

    /// @notice Performs common order computations and validation, then records the fill
    /// (`_validateOrderAndHash`, then `_recordFill`)
    /// @param orderIntent    - The order intent being prepared
    /// @param making   - The amount of the order being filled, in terms of maker amount
    /// @param fee      - The fee charged to the order by the operator, in collateral
    function _performOrderChecks(OrderIntent memory orderIntent, uint256 making, uint256 fee)
        internal
        returns (uint256 takingAmount, bytes32 orderHash)
    {
        orderHash = _validateOrderAndHash(orderIntent, making);
        takingAmount = _recordFill(orderHash, orderIntent, making, fee);
    }

    /// @notice Validates an order before it is filled
    /// 1) Validates the order taker
    /// 2) Rejects zero fills and zero order amounts
    /// 3) Computes the order hash
    /// 4) Validates the order and its price
    /// @param orderIntent  - The order intent being prepared
    /// @param making       - The amount of the order being filled, in terms of maker amount
    function _validateOrderAndHash(OrderIntent memory orderIntent, uint256 making)
        internal
        view
        returns (bytes32 orderHash)
    {
        _validateTaker(orderIntent.order.taker);

        // A zero fill consumes nothing, so it must never be settled or carry a fee
        if (orderIntent.makerAmount == 0 || making == 0) revert ZeroMakerAmount();
        if (orderIntent.takerAmount == 0) revert ZeroTakerAmount();

        orderHash = hashOrder(orderIntent.order);

        // Validate order
        _validateOrder(orderHash, orderIntent);

        // Validate the price against the order's amounts
        _validatePrice(orderIntent);
    }

    /// @notice Records a fill of a validated order
    /// 1) Computes taking amount and validates the fee against the max fee rate
    /// 2) Updates the order status in storage
    /// @param orderHash    - The order hash, from `_validateOrderAndHash`
    /// @param orderIntent  - The order intent being filled
    /// @param making       - The amount filled, in terms of maker amount
    /// @param fee          - The fee charged to the order by the operator, in collateral
    function _recordFill(bytes32 orderHash, OrderIntent memory orderIntent, uint256 making, uint256 fee)
        internal
        returns (uint256 takingAmount)
    {
        takingAmount = _calculateTakingAndValidateFee(orderIntent, making, fee);

        // A BUY fill uses its cash at the order's price rounded up, so many small fills can never add up to more than the
        // order signed. The shares it delivers (takingAmount) stay rounded down.
        uint256 remainingAmount = making;
        if (orderIntent.side == Side.BUY) {
            remainingAmount = (making * orderIntent.takerAmount + orderIntent.makerAmount - 1) / orderIntent.makerAmount;
        }

        // Update the order status in storage
        _updateOrderStatus(orderHash, orderIntent, remainingAmount);
    }

    /// @notice The fee cap basis for a trade: min(cash, shares - cash). A trade and its economic complement (a BUY of
    /// one outcome at price p, or a SELL of the other at 1 - p) have the same basis, so they are capped identically.
    /// @param cash   - The collateral leg of the trade (paid for a BUY, received for a SELL)
    /// @param shares - The outcome-token leg of the trade
    function _feeBasis(uint256 cash, uint256 shares) internal pure returns (uint256) {
        uint256 complement = shares > cash ? shares - cash : 0;
        return complement < cash ? complement : cash;
    }

    function _calculateTakingAndValidateFee(OrderIntent memory orderIntent, uint256 making, uint256 fee)
        internal
        view
        returns (uint256 takingAmount)
    {
        takingAmount = CalculatorHelper.calculateTakingAmount(making, orderIntent.makerAmount, orderIntent.takerAmount);

        // Validate fee against max fee rate (reads storage only when fee is non-zero)
        if (fee != 0) {
            // Cap on min(cash, shares - cash). For a BUY, making is the cash and takingAmount the shares; for a SELL
            // they are reversed. This caps a fill and its complement the same, instead of on the side's raw cash.
            uint256 cash = orderIntent.side == Side.BUY ? making : takingAmount;
            uint256 shares = orderIntent.side == Side.BUY ? takingAmount : making;
            _validateFeeWithMaxFeeRate(fee, _feeBasis(cash, shares), getMaxFeeRate());
        }
    }

    function _validatePrice(OrderIntent memory orderIntent) internal view {
        bool isYes = true;
        if (orderIntent.order.intent == Intent.LONG) {
            if (orderIntent.side == Side.BUY) {
                isYes = true;
            } else {
                isYes = false;
            }
        } else {
            if (orderIntent.side == Side.SELL) {
                isYes = true;
            } else {
                isYes = false;
            }
        }

        // Get expected tokenId from registry using questionId and isYes
        uint256 expectedTokenId = getTokenIdByQuestion(orderIntent.order.questionId, isYes);
        if (expectedTokenId != orderIntent.tokenId) revert InvalidIntent();

        uint256 price = orderIntent.order.price;
        if (!isYes) {
            price = CalculatorHelper.ONE_SIX - price;
        }
        uint256 amount = price * orderIntent.order.quantity / CalculatorHelper.ONE_SIX;
        if (orderIntent.side == Side.BUY) {
            require(orderIntent.makerAmount == amount, "Invalid maker amount in buy order");
            require(orderIntent.takerAmount == orderIntent.order.quantity, "Invalid taker amount in buy order");
        } else {
            require(orderIntent.takerAmount == amount, "Invalid taker amount in sell order");
            require(orderIntent.makerAmount == orderIntent.order.quantity, "Invalid maker amount in sell order");
        }
    }

    /// @notice Gets the opposite token ID for a given token ID
    /// @param tokenId The token ID to get the opposite for
    /// @return The opposite token ID, or 0 if not found
    function _getOppositeTokenId(uint256 tokenId) internal view returns (uint256) {
        // Use the registry to get the complement (opposite) token
        return getComplement(tokenId);
    }

    /// @notice Fills a maker order using the Exchange as the counterparty
    /// @param makingAmount - Amount to be filled in terms of maker amount
    /// @param takingAmount - Amount to be filled in terms of taker amount
    /// @param maker        - The order maker
    /// @param makerAssetId - The Token Id of the Asset to be sold
    /// @param takerAssetId - The Token Id of the Asset to be received
    /// @param matchType    - The match type
    /// @param fee          - The fee charged to the Order maker, in collateral
    function _fillFacingExchange(
        uint256 makingAmount,
        uint256 takingAmount,
        address maker,
        uint256 makerAssetId,
        uint256 takerAssetId,
        MatchType matchType,
        uint256 fee
    ) internal {
        if (makerAssetId == 0) {
            // BUY: the maker pays its fee on top of the collateral it spends.
            // The fee is paid out before the match call, so it never funds a mint or a refund.
            _transfer(maker, address(this), makerAssetId, makingAmount + fee);
            _chargeFee(address(this), fee);
        } else {
            // Transfer makingAmount tokens from order maker to Exchange
            _transfer(maker, address(this), makerAssetId, makingAmount);
        }

        // Executes a match call based on match type
        _executeMatchCall(makingAmount, takingAmount, makerAssetId, takerAssetId, matchType);

        // Ensure match action generated enough tokens to fill the order
        if (_getBalance(takerAssetId) < takingAmount) revert TooLittleTokensReceived();

        if (takerAssetId == 0) {
            // SELL: fee deducted from the collateral proceeds
            if (fee > takingAmount) revert FeeExceedsProceeds();
            _transfer(address(this), maker, takerAssetId, takingAmount - fee);
            _chargeFee(address(this), fee);
        } else {
            // BUY: the maker receives every share it bought
            _transfer(address(this), maker, takerAssetId, takingAmount);
        }
    }

    function _deriveMatchType(OrderIntent memory takerOrder, OrderIntent memory makerOrder) internal pure returns (MatchType) {
        if (takerOrder.side == Side.BUY && makerOrder.side == Side.BUY) return MatchType.MINT;
        if (takerOrder.side == Side.SELL && makerOrder.side == Side.SELL) return MatchType.MERGE;
        return MatchType.COMPLEMENTARY;
    }

    function _deriveAssetIds(OrderIntent memory orderIntent) internal pure returns (uint256 makerAssetId, uint256 takerAssetId) {
        if (orderIntent.side == Side.BUY) return (0, orderIntent.tokenId);
        return (orderIntent.tokenId, 0);
    }

    /// @notice Executes a CTF call to match orders by minting new Outcome tokens
    /// or merging Outcome tokens into collateral.
    /// @param makingAmount - Amount to be filled in terms of maker amount
    /// @param takingAmount - Amount to be filled in terms of taker amount
    /// @param makerAssetId - The Token Id of the Asset to be sold
    /// @param takerAssetId - The Token Id of the Asset to be received
    /// @param matchType    - The match type
    function _executeMatchCall(
        uint256 makingAmount,
        uint256 takingAmount,
        uint256 makerAssetId,
        uint256 takerAssetId,
        MatchType matchType
    ) internal {
        if (matchType == MatchType.COMPLEMENTARY) {
            // Indicates a buy vs sell order
            // no match action needed
            return;
        }
        if (matchType == MatchType.MINT) {
            // Indicates matching 2 buy orders
            // Mint new Outcome tokens using Exchange collateral balance and fill buys
            return _mint(getConditionId(takerAssetId), takingAmount);
        }
        if (matchType == MatchType.MERGE) {
            // Indicates matching 2 sell orders
            // Merge the Exchange Outcome token balance into collateral and fill sells
            return _merge(getConditionId(makerAssetId), makingAmount);
        }
    }

    /// @notice Ensures the taker and maker orders can be matched against each other
    /// @param takerOrder   - The taker order
    /// @param makerOrder   - The maker order
    function _validateTakerAndMaker(OrderIntent memory takerOrder, OrderIntent memory makerOrder, MatchType matchType)
        internal
        view
    {
        if (!CalculatorHelper.isCrossing(takerOrder, makerOrder)) revert NotCrossing();

        // Ensure orders match
        if (matchType == MatchType.COMPLEMENTARY) {
            if (takerOrder.tokenId != makerOrder.tokenId) revert MismatchedTokenIds();
        } else {
            // both bids or both asks
            validateComplement(takerOrder.tokenId, makerOrder.tokenId);
        }
    }

    function _validateTaker(address taker) internal view {
        if (taker != address(0) && taker != msg.sender) revert NotTaker();
    }

    function _chargeFee(address payer, uint256 fee) internal {
        if (fee > 0) {
            address receiver = getFeeReceiver();
            _transfer(payer, receiver, 0, fee);
            _emitFeeCharged(receiver, fee);
        }
    }

    function _emitFeeCharged(address receiver, uint256 amount) internal {
        emit FeeCharged(receiver, amount);
    }

    function _updateOrderStatus(bytes32 orderHash, OrderIntent memory order, uint256 remainingAmount)
        internal
        returns (uint256 remaining)
    {
        OrderStatus storage status = orderStatus[orderHash];
        // Fetch remaining amount from storage
        remaining = status.remaining;

        // Update remaining if the order is new/has not been filled
        remaining = remaining == 0 ? order.order.quantity : remaining;

        // Throw if the remainingAmount(amount to be filled) is greater than the amount available
        if (remainingAmount > remaining) revert MakingGtRemaining();

        // Update remaining using the remainingAmount
        remaining = remaining - remainingAmount;

        // If order is completely filled, update isFilledOrCancelled in storage
        if (remaining == 0) status.isFilledOrCancelled = true;

        // Update remaining in storage
        status.remaining = remaining;
    }

    function _updateTakingWithSurplus(uint256 minimumAmount, uint256 tokenId) internal returns (uint256) {
        uint256 actualAmount = _getBalance(tokenId);
        if (actualAmount < minimumAmount) revert TooLittleTokensReceived();
        return actualAmount;
    }
}

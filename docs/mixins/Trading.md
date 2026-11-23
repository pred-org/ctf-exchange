# Trading

Trading implements the core exchange logic for trading CTF assets. 

*Note a core assumption that is made is that the collateral and conditional tokens have the same number of decimals. This is true for any CTF token.*

## `getOrderStatus`

Get the status of an order. An order can either be not-filled, partially filled or fully filled. If an order has not been filled, its hash will not exist in the `orderStatus` mapping. If it has been partially filled its hash will exist in this mapping and the maker amount `remaining` will be defined. If the order has been fully filled the hash will exist and the `isCompleted` bool in the `OrderStatus` object will be `true`

Parameters:

```java
bytes32 orderHash // hash of the order
```

Returns:

```java
OrderStatus // status object for the order hash
```

## `validateOrder`

Validates an order. Hashes an order and calls `_validateOrder` with the order hash and order object.

Parameters:

```java
Order order // order to be validated
```

## `cancelOrder`

Cancels an order. Calls `_cancelOrder` with the order. An order can only be cancelled by its maker, the address which holds funds for the order.

Parameters:

```java
Order order // order to be cancelled
```

## `cancelOrders`

Cancels a set of orders by calling `_cancelOrder` on each order is provided order array. 

Parameters:

```java
Order[] orders // orders to be cancelled
```

## `_cancelOrder`

Cancels an order by setting its status to completed.

Requirements:

- order's `maker` must be `msg.sender`
- order cannot have already been filled

Parameters:

```java
Order order // order  to cancel
```

Emits:

- `OrderCancelled(orderHash)`

## `_validateOrder`

Validates an order alongside its hash. Reverts if order is not valid.

Requirements:

- order is not expired
- order signature is valid for order
- order is not already filled
- order has valid nonce

Parameters:

```java
bytes32 orderHash // hash of order to validate
Order order // order object corresponding to orderHash
```

## `_matchOrders`

Matches a taker order against an array of maker orders up to the amounts specified. Validation is performed to make sure each maker order is able to be filled with the taker order up to the amount specified. Every fee is paid in collateral to `feeReceiver`, each as its own transfer. The order of operations is:

1. Validate the taker order (`_performOrderChecks` with fee 0; the taker fee is validated after settlement)
2. Transfer making amount from taker order to exchange; a BUY taker also transfers its fee
3. Fill each maker order (`_fillMakerOrder`), each one charging its own fee
4. Revert with `AssetAccountingMismatch` if the makers consumed more of the taker's asset than the taker transferred
5. Settle the taker (`_settleTakerOrder`):
   1. BUY: validate the fee on the collateral actually spent, pay it out, then transfer every share bought (including any price improvement) to the taker order maker
   2. SELL: validate the fee on the collateral actually received, transfer the proceeds minus the fee to the taker order maker, pay the fee out
6. Transfer any excess making amount left in the exchange to the taker order maker

Requirements:

- at least one maker order, and the fill and fee arrays match the maker orders in length
- all orders valid
- making amounts are valid for each order
- taker order provides enough assets for the filling of all maker orders to the amounts specified
- each maker order is marketable against taker order
- taker gets at least as much proceeds as they expect
- every fee is within the max fee rate, and a SELL fee is not larger than its proceeds

Parameters:

```java
OrderIntent takerOrder // taker order to be matched
OrderIntent[] makerOrders // array of maker orders to be matched against the taker order
uint256 takerFillAmount // amount to fill on the taker order, in terms of the maker amount
uint256[] makerFillAmounts // array of amounts to fill on the maker orders, in terms of the maker amount
uint256 takerFeeAmount // fee charged to the taker order, in collateral
uint256[] makerFeeAmounts // fees charged to the maker orders, in collateral
```

Emits:

- `OrderFilled(orderHash, takerOrder.maker, address(this), makerAssetId, takerAssetId, takerFillAmount, taking, takerFeeAmount)`
- `OrdersMatched(orderHash, takerOrder.maker, makerAssetId, takerAssetId, takerFillAmount, taking)`
- `FeeCharged(feeReceiver, amount)` for each non-zero fee

## `_settleTakerOrder`

Charges the taker fee and transfers the order proceeds to the taker order maker. The fee is validated on the collateral actually spent (BUY: the fill minus the refund from price improvement) or actually received (SELL).

Parameters:

```java
OrderIntent takerOrder // taker order
uint256 minTaking // minimum taking amount implied by the taker order's price
uint256 fee // taker fee, in collateral
uint256 cashValue // collateral actually spent (BUY) or received (SELL) by the taker
```

Returns:

```java
uint256 taking // the taker's taking amount, including any surplus
```

## `_fillMakerOrders`

Fills an array of maker orders for the specified amounts and measures the taker's side of them.

Requirements:

- the makers do not consume more of the taker's asset than `takerFillAmount` (`AssetAccountingMismatch`)

Parameters:

```java
OrderIntent takerOrder // taker order
OrderIntent[] makerOrders // maker orders
uint256[] makerFillAmounts // maker amounts to fill on each maker order
uint256[] makerFeeAmounts // fee charged to each maker order, in collateral
uint256 takerFillAmount // the taker's making amount
```

Returns:

```java
uint256 cashValue // collateral the taker actually spends (BUY) or actually receives (SELL)
```

## `_fillMakerOrder`

Fills a maker order. In doing so, validates it is marketable with a supplied taker order, derives the pre/post matching operation and charges its fee.

Requirements:

- valid taker and maker order
- maker and taker order can be crossed
- amount provided is fillable for maker order
- fee is within the max fee rate

Parameters:

```java
OrderIntent takerOrder // taker order object
OrderIntent makerOrder // maker order object
uint256 fillAmount // maker amount to be filled on makerOrder
uint256 fee // fee charged to the maker order, in collateral
```

Returns:

```java
uint256 takerUsed // amount of the taker's making asset this fill consumes
uint256 takerReceived // amount of the taker's taking asset this fill produces
```

Emits:

- `OrderFilled(orderHash, makerOrder.maker, takerOrder.maker, makerAssetId, takerAssetId, making, taking, fee)`

## `_takerLeg`

Converts one maker fill (`making`, `taking` are the maker's amounts) into the taker's side of it:

- COMPLEMENTARY: the taker supplies `taking` and receives `making`
- MINT (both BUY): the taker supplies `taking - making` collateral and receives `taking` shares
- MERGE (both SELL): the taker supplies `making` shares and receives `making - taking` collateral

## `_performOrderChecks`

Performs common order validation and calculates the taking amount for a matched order. The taking amount is proportional to the making amount that is being filled. Additionally the order status is updated to reflect the amount that is being filled.

Requirements:

- the order's maker and taker amounts and the fill are not zero (`ZeroMakerAmount`, `ZeroTakerAmount`)
- Order is valid
- Making amount can be filled on order
- fee is within the max fee rate (BUY: on the collateral paid; SELL: on the proceeds)

Parameters:

```java
OrderIntent orderIntent // order being validated
uint256 making // maker amount to be filled of order
uint256 fee // fee charged to the order, in collateral (0 for a taker, validated after settlement)
```

Returns:

```java
uint256 takingAmount // taking amount corresponding to the making amount
bytes32 orderHash // hash of the order
```

## `_calculateTakingAndValidateFee`

Calculates the taking amount and, when the fee is not zero, validates it against the max fee rate on the order's cash value: the making amount for a BUY, the taking amount for a SELL.

## `_fillFacingExchange`

Fills a maker order using the Exchange as the counterparty. Follows the following steps:

1. Transfers makingAmount of maker asset from the order maker to the exchange; a BUY maker also transfers its fee, which is paid out to the fee receiver right away
2. Executes the match call
   1. In the case a buy + sell is being matching nothing happens
   2. In the case a buy + buy is being matched, a mint (split) happens, since the taker order's collateral is already available and the maker order's collateral was just transferred there should be enough to mint takingAmount.
   3. In the case a sell + sell is being matched a merge happens, since the taker order's conditional tokens will have already been transferred to the exchange and the taker order's conditional tokens were just transferred, there should be enough conditional tokens to merge makingAmount.
3. Transfer taking amount of taker asset to the order maker: every share bought for a BUY; for a SELL, the proceeds minus the fee, and the fee is paid out (`FeeExceedsProceeds` if the fee is larger than the proceeds)

Parameters:

```java
uint256 makingAmount // Amount to be filled in terms of maker amount
uint256 takingAmount // Amount to be filled in terms of taker amount
address maker // the order maker
uint256 makerAssetId // the asset the maker gives
uint256 takerAssetId // the asset the maker receives
MatchType matchType // the match type
uint256 fee // the fee charged to the order maker, in collateral
```

## `_deriveMatchType`

Provided a taker and maker order determines the matching operation that is needed. 

Parameters:

```java
Order takerOrder // the taker order
Order makerOrder // the maker order
```

Returns:

```java
MatchType // type of match NORMAL, MINT or MERGE
```

## `_executeMatchCall`

Executes a CTF call to match orders by minting new Outcome tokens or merging Outcome tokens into collateral.

Parameters:

```java
uint256 makingAmount // Amount to be filled in terms of maker amount, used as amount in merge case
uint256 takingAmount // Amount to be filled in terms of taker amount, used as amount in mint case
Order order // order to be filled
MatchType matchType // the match type
```

## `_validateTakerAndMaker`

Ensures the taker and maker orders can be matched against each other.

Requirements:

- orders are crossing
- in case of NORMAL, conditional tokenIds match across maker and taker order
- in case of MINT, conditional tokenIds should be complementary
- in case of MERGE, conditional tokenIds should be complementary

Parameters:

```java
Order takerOrder // the taker order
Order makerOrder // the maker order
MatchType matchType // the match type
```

## `_chargeFee`

Charges a fee in collateral from a payer to the fee receiver.

Parameters:

```java
address payer // fee payer
uint256 fee // fee amount, in collateral
```

Emits:

- `FeeCharged(feeReceiver, fee)`

## `_updateOrderStatus`

Updates the order status. Will mark as completed if the making amount plus any already filled amount of order is equal to total order size, otherwise will calculate and store the remaining amount. 

Parameters:

```java
bytes32 orderHash // order hash
Order order // order object
uint256 makingAmount // making amount
```

Returns:

```java
uint256 // remaining maker amount for order
```

## `_updateTakingWithSurplus`

Checks to see how much of the tokenId the exchange contract has received and verifies it is greater than the min amount and returns the max(actualAmount, minimumAmount).

Parameters:

```java
uint256 minimumAmount // minimum amount exchange should have of tokenId
uint256 tokenId // tokenId to get balance of
```

Returns:

```java
uint256 // amount of tokenId in contract
```
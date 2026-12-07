# Trading

Trading implements the core exchange logic for trading CTF assets. 

*Note a core assumption that is made is that the collateral and conditional tokens have the same number of decimals. This is true for any CTF token.*

## `getOrderStatus`

Returns the stored fill status for an order hash. An unfilled order has the default status (`remaining = 0`, `isFilledOrCancelled = false`); its first fill starts from the signed `quantity`. A completed order has `isFilledOrCancelled = true`.

`remaining` is shared capacity in signed-quantity units, not necessarily the actual shares still to be delivered. SELL fills consume the shares sold. BUY fills consume cash converted to quantity units at the signed amount ratio, rounded up (see `_recordFill`).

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

## `_validateOrder`

Validates an order alongside its hash. Reverts if order is not valid.

Requirements:

- order signature is valid for order
- order is not already filled
- neither the order's `maker` nor its `signer` has paused its account (`UserIsPaused`, see `UserPausable`)

There is no on-chain cancel, nonce or expiry: a matched order can't be made to revert by cancelling or expiring it on-chain. Cancellation and expiry are handled off-chain.

Parameters:

```java
bytes32 orderHash // hash of order to validate
Order order // order object corresponding to orderHash
```

## `_matchOrders`

Matches a taker order against an array of maker orders up to the amounts specified. Validation is performed to make sure each maker order is able to be filled with the taker order up to the amount specified. Every fee is paid in collateral to `feeReceiver`, each as its own transfer. The order of operations is:

1. Validate the taker with `_validateOrderAndHash`, without recording its fill yet.
2. Transfer `takerFillAmount` from the taker to the exchange; a BUY taker also transfers its fee. For a BUY, this is the maximum trade cash supplied for this call.
3. Fill each maker order (`_fillMakerOrder`), recording each maker fill and charging its fee. Measure the assets the makers consume from and produce for the taker.
4. Revert with `AssetAccountingMismatch` if the makers consume more of the taker's asset than `takerFillAmount`.
5. Set `executed` to the actual collateral consumed for a BUY, or the full `takerFillAmount` for a SELL. Reject zero execution, then call `_recordFill` with `executed` and fee 0. This records capacity and calculates the taker's minimum proceeds from the executed amount.
6. Settle the taker (`_settleTakerOrder`):
   1. BUY: validate the fee on actual trade cash spent, pay the fee, and transfer every share bought, including price improvement.
   2. SELL: validate the fee on actual trade proceeds, transfer proceeds minus the fee, and pay the fee.
7. Refund the remaining input-asset balance to the taker. Emit taker events using `executed`, not the amount initially supplied.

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
uint256 takerFillAmount // BUY: maximum trade cash supplied, excluding fee; SELL: shares to record
uint256[] makerFillAmounts // array of amounts to fill on the maker orders, in terms of the maker amount
uint256 takerFeeAmount // fee charged to the taker order, in collateral
uint256[] makerFeeAmounts // fees charged to the maker orders, in collateral
```

Emits:

- `OrderFilled(orderHash, takerOrder.maker, address(this), makerAssetId, takerAssetId, executed, taking, takerFeeAmount)`
- `OrdersMatched(orderHash, takerOrder.maker, makerAssetId, takerAssetId, executed, taking)`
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
uint256 takerUsed // taker input asset consumed by the makers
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

Calls `_validateOrderAndHash`, then `_recordFill`. It validates and records maker fills and fills submitted through the operator-only external hook. In `_matchOrders`, the taker uses these two helpers separately so its fill is recorded only after the makers settle.

Requirements:

- the order's maker and taker amounts and the fill are not zero (`ZeroMakerAmount`, `ZeroTakerAmount`)
- Order is valid
- Making amount can be filled on order
- fee is within the max fee rate (BUY: on the collateral paid; SELL: on the proceeds)

Parameters:

```java
OrderIntent orderIntent // order being validated
uint256 making // maker amount to be filled of order
uint256 fee // fee charged to the order, in collateral; externally settled takers may pass 0 and validate their fee separately
```

Returns:

```java
uint256 takingAmount // taking amount corresponding to the making amount
bytes32 orderHash // hash of the order
```

## `_validateOrderAndHash`

Checks the allowed taker, non-zero order and fill amounts, signature, token registration, fill status, user pause and signed price/amount consistency. Returns the order hash without changing fill status. A BUY's supplied maximum is not consumed here; `_matchOrders` records the cash actually executed later.

## `_recordFill`

For an already validated order, calculates `takingAmount` and checks any supplied fee through `_calculateTakingAndValidateFee`, then consumes capacity through `_updateOrderStatus`.

```java
bytes32 orderHash // hash returned by _validateOrderAndHash
OrderIntent orderIntent // validated order
uint256 making // executed maker-asset amount
uint256 fee // fee to validate; 0 for a taker whose fee is checked after settlement
```

BUY accounting uses the signed amount ratio:

- Minimum shares (`takingAmount`) = `floor(making * takerAmount / makerAmount)`.
- Capacity consumed = `ceil(making * takerAmount / makerAmount)`.
- SELL capacity consumed = `making` shares.

Rounding BUY capacity up prevents repeated small fills from spending more than the signed cash budget. It does not round down the actual shares delivered: a BUY taker receives all shares produced by the match. Small residual capacity can represent less than one collateral base unit and be unspendable.

For example, a BUY signed for $100 at a worst price of $0.50 has 200 signed-quantity units. If the makers take $60 at $0.40, it receives 150 shares but consumes 120 capacity units. The other $40 is refunded if it was supplied, and 80 capacity units remain, representing $40 at the signed price.

Two consequences of a BUY being a cash budget rather than a share cap:

- A BUY can receive **more shares than its signed `quantity`** when it fills at a better price than its signed price.
- A BUY **stays open until its cash budget is spent**, even after it has received `quantity` shares. There is no on-chain cancel or expiry, so its remaining budget stays fillable on-chain; ending a BUY once the user has the shares it wanted is the order service's job.

Returns `takingAmount`, the minimum taking amount corresponding to the executed `making` amount.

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

Consumes the capacity supplied by `_recordFill` from the order's shared `remaining` quantity. On the first fill, capacity starts at the signed `quantity`. Reverts with `MakingGtRemaining` if the fill exceeds it, and sets `isFilledOrCancelled` when the remaining capacity reaches zero.

Parameters:

```java
bytes32 orderHash // order hash
OrderIntent order // order being filled
uint256 remainingAmount // capacity consumed: rounded-up signed-price quantity for BUY, shares for SELL
```

Returns:

```java
uint256 // remaining shared capacity in signed-quantity units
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
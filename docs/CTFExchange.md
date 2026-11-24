# CTFExchange

`CTFExchange` is the core binary limit order exchange contract. It inherits from various library and mixin functions and provides a concise definition of entry points. 
___


## `constructor`

Initializes the abstract contracts it inherits from including `Asset` `Signatures` and `Fees`.

Parameters:

```java
address _collateral // ERC20 collateral asset (USDC)
address _ctf //  ERC1155 outcome tokens contract (gnosis conditional tokens framework)
address _proxyFactory // PRED proxy factory
address _safeFactory // Gnosis safe factory contract 
address _feeReceiver // address that receives every fee (collateral); cannot be the zero address
```

## `pauseTrading`

Allows admin to pause trading. 

Requirements:

- caller is `admin` (`onlyAdmin`)

## `unpauseTrading`

Allows admin to unpause trading. 

Requirements:

caller is `admin` (`onlyAdmin`)

## `matchOrders`

Matches a taker order against an array of maker orders for the specified amounts. This is the only entry point that settles orders. Every fee is paid in collateral to `feeReceiver`.

Parameters:

```java
OrderIntent takerOrder // The active order to be matched
OrderIntent[] makerOrders // The array of maker orders to be matched against the active order
uint256 takerFillAmount // The amount to fill on the taker order, always in terms of the maker amount
uint256[] makerFillAmounts // The array of amounts to fill on the maker orders, always in terms of the maker amount
uint256 takerFeeAmount // The fee charged to the taker order, in collateral
uint256[] makerFeeAmounts // The fees charged to the maker orders, in collateral
```

Requirements:

- caller is `operator` (`onlyOperator`)
- trading is not `paused` (`notPaused`)
- function is being called for first time in control flow or the previous function call has resolved (`nonReentrant`)
- at least one maker order (`NoMakerOrders`), and `makerFillAmounts` / `makerFeeAmounts` have the same length as `makerOrders` (`MismatchedArrayLengths`)
- no order has a zero maker or taker amount and no fill is zero (`ZeroMakerAmount`, `ZeroTakerAmount`)
- the makers do not consume more of the taker's asset than the taker transferred (`AssetAccountingMismatch`)
- every fee is within the max fee rate unless the cap is 0 (`FeeExceedsMaxRate`), and a SELL fee is not larger than its proceeds (`FeeExceedsProceeds`); see `Fees`

## `performOrderChecks`

Validates an order and records its fill, for operators that settle orders themselves (the cross-matcher). The fee is validated against the max fee rate exactly as for a maker in `matchOrders`: on the collateral paid (BUY) or the proceeds (SELL). Pass `0` for a taker whose fee is validated after settlement. It does not check `FeeExceedsProceeds`: a caller that pays a SELL its proceeds must check that the fee is not larger than them.

Parameters:

```java
OrderIntent orderIntent // The order being filled
uint256 makingAmount // The amount to fill, always in terms of the maker amount
uint256 fee // The fee charged to the order, in collateral
```

Returns:

```java
uint256 takingAmount // The taking amount for makingAmount
bytes32 orderHash // The order hash
```

Requirements:

- caller is `operator` (`onlyOperator`)
- trading is not `paused` (`notPaused`)

## `setFeeReceiver`

Sets `feeReceiver` to new address. 

Parameters:

```java
address receiver // The new fee receiver address
```

Requirements:

- caller is `admin` (`onlyAdmin`)
- `receiver` is not the zero address (`InvalidFeeReceiver`)

Emits:

- `FeeReceiverUpdated(receiver)`

## `setMaxFeeRate`

Sets the maximum fee rate, in basis points. Every fee is validated against it.

Parameters:

```java
uint256 rate // The new max fee rate in basis points; must be below 10,000. 0 disables the cap
```

Requirements:

- caller is `admin` (`onlyAdmin`)
- `rate` is below 10,000 (`MaxFeeRateExceedsCeiling`)

Emits:

- `MaxFeeRateUpdated(rate)`


## `setUserPauseBlockInterval`

Sets the number of blocks between a user's `pauseUser` call and the pause taking effect (see `UserPausable`).

Parameters:

```java
uint256 _interval // the new interval in blocks; at most 302,400
```

Requirements:

- caller is `admin` (`onlyAdmin`)
- `_interval` is at most 302,400 (`ExceedsMaxPauseInterval`)

Emits:

- `UserPauseBlockIntervalUpdated(oldInterval, _interval)`

## `setProxyFactory`

Sets `proxyFactory` to new PRED proxy wallet factory address. 

Parameters:

```java
address _newProxyFactory // The new Proxy Wallet factory
```

Requirements:

- caller is `admin` (`onlyAdmin`)

## `setSafeFactory`

Sets `safeFactory` to new gnosis safe factory address.

Parameters:

```java
address _newSafeFactory // The new Safe wallet factory
```
Requirements:

- caller is `admin` (`onlyAdmin`)


## `registerToken`

Registers a tokenId, its complement and its conditionId for trading.

Parameters:

```java
uint256 token // The ERC1155 (ctf) tokenId being registered
uint256 complement // The ERC1155 (ctf) token ID of the complement of token
bytes32 // The corresponding CTF conditionId
```
Requirements:

- caller is `admin` (`onlyAdmin`)
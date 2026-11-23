# Fees

Holds the fee receiver and the admin-settable max fee rate, and validates fees against it. Every fee is paid in collateral; the operator supplies the amount, the contract only checks it.

## `getMaxFeeRate`

Gets the current max fee rate in basis points. Defaults to 500 (5%). 0 means no limit.

Returns:

```java
uint256 // max fee rate in basis points
```

## `getFeeReceiver`

Gets the fee receiver.

Returns:

```java
address feeReceiver // address to which fees are sent
```

## `validateFee`

Validates a fee against the max fee rate. A fee of 0 always passes; a max fee rate of 0 disables the check. Otherwise the fee must be at most `cashValue * maxFeeRate / 10,000`, rounded down.

Parameters:

```java
uint256 fee // fee amount, in collateral
uint256 cashValue // value of the trade, in collateral
```

Requirements:

- fee is within the max fee rate (`FeeExceedsMaxRate`)

## `_setFeeReceiver`

Sets a new fee receiver. Also used by the constructor.

Parameters:

```java
address _feeReceiver // address to which fees are sent
```

Requirements:

- `_feeReceiver` is not the zero address (`InvalidFeeReceiver`)

Emits:

- `FeeReceiverUpdated(_feeReceiver)`

## `_setMaxFeeRate`

Sets a new max fee rate.

Parameters:

```java
uint256 _maxFeeRateBps // new max fee rate in basis points (e.g. 500 = 5%)
```

Requirements:

- `_maxFeeRateBps` is below 10,000 (`MaxFeeRateExceedsCeiling`)

Emits:

- `MaxFeeRateUpdated(_maxFeeRateBps)`

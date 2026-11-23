# Exchange 

## Overview

The `CTFExchange` contract facilitates atomic swaps between binary outcome tokens (ERC1155) and the collateral asset (ERC20). It is intended to be used in a hybrid-decentralized exchange model wherein there is an operator that provides matching/ordering/execution services while settlement happens on-chain,non-custodially according to instructions in the form of signed order messages. The CTF exchange allows for matching operations that include a mint/merge operation which allows orders for complementary outcome tokens to be crossed. Orders are represented as signed typed structured data (EIP712). Additionally, the CTFExchange charges operator-supplied fees in collateral (see [Fees](#fees)). When orders are matched, one side is considered the maker and the other side is considered the taker. The relationship is always either one to one or many to one (maker to taker) and any price improvement is captured by the taking agent. 

## Matching Scenarios 

### Assets

* **`A`** - ERC1155 outcome token
* **`A'`** - ERC1155 outcome token, complement of **`A`**.*
* **`C`** - ERC20 collateral token. 


*\* Complements assumes 1 outcome token and 1 of its complement can always be merged into 1 unit of collateral and 1 unit of collateral can always be split into 1 outcome token and 1 of its complement (ie **`A`** + **`A'`** = **`C`**). Also assume that outcome tokens and collateral have the same decimals/base unit. Finally, the following examples assume **`C`** is USDC for pricing.*

### Scenario 1 - `NORMAL`

#### Maker Order

- **UserA** BUY **100** token **`A`** @ **$0.50**

*(pseudo variables)*
```json
{
  "maker": "userA",
  "makerAsset": "C",
  "takerAsset": "A",
  "makerAmount": 50,
  "takerAmount": 100
}
```

#### Taker Order

- **UserB** SELL **50** token **`A`** @ **$0.50**

*(pseudo variables)*
```json
{
  "maker": "userB",
  "makerAsset": "A",
  "takerAsset": "C",
  "makerAmount": 50,
  "takerAmount": 25
}
```

#### Match Operation Overview

`matchOrders(makerOrder, [takerOrder], 50, [25], 0, [0])` (fees left at 0 here; see [Fees](#fees))

1. Transfer **50** token **`A`** from **userB** into `CTFExchange`
2. Transfer **25** **`C`** from **userA** into `CTFExchange`
3. Transfer **50** token **`A`** from `CTFExchange` to **userA**
4. Transfer **25** **`C`** from `CTFExchange` to **userB**

### Scenario 2 - `MINT`

#### Maker Order

- **UserA** BUY **100** token **`A`** @ **$0.50**

*(pseudo variables)*
```json
{
  "maker": "userA",
  "makerAsset": "C",
  "takerAsset": "A",
  "makerAmount": 50,
  "takerAmount": 100
}
```

#### Taker Order

- **UserB** BUY **50** token **`A'`** @ **$0.50**

*(pseudo variables)*
```json
{
  "maker": "userB",
  "makerAsset": "C",
  "takerAsset": "A''",
  "makerAmount": 25,
  "takerAmount": 50
}
```

#### Match Operation Overview

`matchOrders(makerOrder, [takerOrder], 25, [25], 0, [0])`

1. Transfer **25** **`C`** from **userB** into `CTFExchange`
2. Transfer **25** **`C`** from **userA** into `CTFExchange`
3. Mint **50** token sets (= **50** token **`A`** + **50** token **`A'`**)
4. Transfer **50** token **`A`** from `CTFExchange` to **userA**
5. Transfer **50** token **`A'`** from `CTFExchange` to **userB**


### Scenario 3 - `MERGE`

#### Maker Order

- **UserA** SELL **50** token **`A`** @ **$0.50**

*(pseudo variables)*
```json
{
  "maker": "userA",
  "makerAsset": "A",
  "takerAsset": "C",
  "makerAmount": 50,
  "takerAmount": 25
}
```

#### Taker Order

- **UserB** SELL **100** token **`A'`** @ **$0.50**

*(pseudo variables)*
```json
{
  "maker": "userB",
  "makerAsset": "A'",
  "takerAsset": "C'",
  "makerAmount": 100,
  "takerAmount": 50
}
```

#### Match Operation Overview

`matchOrders(makerOrder, [takerOrder], 50, [50], 0, [0])`

1. Transfer **50** **`A'`** from **userB** into `CTFExchange`
2. Transfer **50** **`A`** from **userA** into `CTFExchange`
3. Merge **50** token sets into **50** **`C`**(**50** token **`A`** + **50** token **`A'`** = **50** **`C`**)
4. Transfer **25** **`C`** from `CTFExchange` to **userA**
5. Transfer **25** **`C`** from `CTFExchange` to **userB**

## Fees

Every fee is paid in collateral (**`C`**), never in outcome tokens. The operator supplies the fee for each order in each match (`takerFeeAmount`, `makerFeeAmounts`), so fee policy lives off chain; a fee curve such as `baseRate * min(price, 1-price) * shares`, which keeps fees symmetric between complementary tokens, is applied by the operator. The contract only checks each fee against an admin-set cap and pays it to `feeReceiver`.

**Cap.** `maxFeeRateBps` defaults to 500 (5%) and is set by the admin (`setMaxFeeRate`, below 10,000; 0 disables the cap). A fee passes if it is 0 or at most `cashValue * maxFeeRateBps / 10,000`, rounded down.

**Cash value each fee is checked against:**

| Order | Cash value |
|---|---|
| Maker BUY | collateral it pays for the fill (fee excluded) |
| Maker SELL | its proceeds |
| Taker BUY | collateral actually spent (the fill minus the refund from price improvement) |
| Taker SELL | collateral actually received |

**Who pays, and how.** A BUY pays its fee on top of the trade cash and receives every share bought. A maker BUY's fee is transferred in with its fill and paid out to the fee receiver right away, before its mint. A taker BUY's fee is transferred in with its fill and stays in the exchange while the makers settle, because its cap needs the net spend; the overfill check (`AssetAccountingMismatch`) guarantees no maker payout or mint can use it, and it is paid out before the refund. A SELL pays its fee out of its proceeds (`FeeExceedsProceeds` if the fee is larger). No fee is ever refunded, swept to a taker or left in the exchange. Each fee is its own transfer and emits `FeeCharged(feeReceiver, amount)`; `OrderFilled.fee` is the fee in collateral.

### Fee Examples:

*(max fee rate 5%)*

____

BUY **100** **`A`** @ **$0.50** against a SELL @ **$0.50**

The taker pays 50 **`C`** + fee and receives 100 **`A`**. Max fee: 2.5 **`C`**.
___

BUY **100** **`A`** @ **$0.55** filled against a SELL @ **$0.50**

The taker transfers 55 **`C`** + fee, the maker is paid 50 **`C`**, and 5 **`C`** is refunded. The fee is checked on the 50 **`C`** actually spent. Max fee: 2.5 **`C`**.
___

SELL **100** **`A`** @ **$0.45** filled against a BUY @ **$0.50**

The taker receives 50 **`C`** − fee. The fee is checked on the 50 **`C`** actually received. Max fee: 2.5 **`C`**.

## Package Layout

The [`exchange/`]() package includes libraries, mixins, interface definitions and tests supporting the primary contract `CTFExchange`. Mixins are primarily full implementations of related interfaces that are then inherited by the `CTFExchange`. These contracts define the core logic and are supported by library contracts. Mixins are designated as abstract functions because they are intended to always be inherited from. Interfaces are generally separated into those that define function signatures and those that define events and errors (EE).


  


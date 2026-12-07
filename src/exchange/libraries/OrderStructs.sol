// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

bytes32 constant ORDER_TYPEHASH = keccak256(
    "Order(uint256 salt,address maker,address signer,address taker,uint256 price,uint256 quantity,bytes32 questionId,uint8 intent,uint8 signatureType)"
);

struct OrderIntent {
    /// @notice Token Id of the CTF ERC1155 asset to be bought or sold
    /// If BUY, this is the tokenId of the asset to be bought, i.e the makerAssetId
    /// If SELL, this is the tokenId of the asset to be sold, i.e the takerAssetId
    uint256 tokenId;
    /// @notice The side of the order: BUY or SELL
    Side side;
    Order order;
    uint256 makerAmount;
    uint256 takerAmount;
}

struct Order {
    /// @notice Unique salt to ensure entropy
    uint256 salt;
    /// @notice Maker of the order, i.e the source of funds for the order
    address maker;
    /// @notice Signer of the order
    address signer;
    /// @notice Address of the order taker. The zero address is used to indicate a public order
    address taker;
    /// @notice Price at which the order is executed
    uint256 price;
    /// @notice Quantity of the order, in shares. For a SELL it is the number of shares to sell. For a BUY,
    /// quantity x price (of the token bought) is the cash budget: fills are limited by the cash spent at the signed
    /// price, so a better price can deliver more shares than quantity, and the order stays open until its budget
    /// is spent
    uint256 quantity;
    /// @notice Question Id of the order
    bytes32 questionId;
    /// @notice The intent of the order: LONG or SHORT
    Intent intent;
    /// @notice Signature type used by the Order: EOA, POLY_PROXY or POLY_GNOSIS_SAFE
    SignatureType signatureType;
    /// @notice The order signature
    bytes signature;
}

enum SignatureType
// 0: ECDSA EIP712 signatures signed by EOAs
{
    EOA,
    // 1: EIP712 signatures signed by EOAs that own Polymarket Proxy wallets
    POLY_PROXY,
    // 2: EIP712 signatures signed by EOAs that own Polymarket Gnosis safes
    POLY_GNOSIS_SAFE
}

enum Intent {
    // 0: long
    LONG,
    // 1: short
    SHORT
}

enum Side
// 0: buy
{
    BUY,
    // 1: sell
    SELL
}

enum MatchType
// 0: buy vs sell
{
    COMPLEMENTARY,
    // 1: both buys
    MINT,
    // 2: both sells
    MERGE
}

struct OrderStatus {
    bool isFilledOrCancelled;
    uint256 remaining;
}

// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

interface IFeesEE {
    /// @notice Thrown when a fee exceeds the maximum allowed rate
    error FeeExceedsMaxRate();

    /// @notice Thrown when setting a max fee rate at or above 100%
    error MaxFeeRateExceedsCeiling();

    /// @notice Thrown when the fee receiver is the zero address
    error InvalidFeeReceiver();

    /// @notice Emitted when a fee is charged, always in collateral
    event FeeCharged(address indexed receiver, uint256 amount);

    /// @notice Emitted when the fee receiver is updated
    event FeeReceiverUpdated(address indexed feeReceiver);

    /// @notice Emitted when the max fee rate is updated
    event MaxFeeRateUpdated(uint256 maxFeeRate);
}

abstract contract IFees is IFeesEE {
    function getFeeReceiver() public view virtual returns (address);

    function getMaxFeeRate() public view virtual returns (uint256);

    /// @param cashValue - The collateral basis the cap is applied to; callers pass min(cash, shares - cash)
    function validateFee(uint256 fee, uint256 cashValue) public view virtual;

    function _validateFeeWithMaxFeeRate(uint256 fee, uint256 cashValue, uint256 maxFeeRate) internal pure virtual;

    function _setFeeReceiver(address receiver) internal virtual;

    function _setMaxFeeRate(uint256 rate) internal virtual;
}

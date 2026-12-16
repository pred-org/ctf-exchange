// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { IFees } from "../interfaces/IFees.sol";

abstract contract Fees is IFees {
    /// @notice Denominator for basis points calculations
    uint256 internal constant BPS_DENOMINATOR = 10_000;

    /// @notice Maximum allowed fee rate in basis points
    uint256 internal constant MAX_FEE_RATE_BPS_CAP = 10_000; // 100%

    /// @notice The address that receives fees
    address internal feeReceiver;

    /// @notice The maximum fee rate allowed in basis points; 0 disables the check
    uint256 internal maxFeeRateBps = 500; // Default to 5%

    constructor(address _feeReceiver) {
        _setFeeReceiver(_feeReceiver);
    }

    /// @notice Returns the current fee receiver address
    function getFeeReceiver() public view override returns (address) {
        return feeReceiver;
    }

    /// @notice Returns the current max fee rate in basis points
    function getMaxFeeRate() public view override returns (uint256) {
        return maxFeeRateBps;
    }

    /// @notice Validates that the fee does not exceed the maximum allowed rate
    /// @param fee       - The fee amount being charged, denominated in collateral
    /// @param cashValue - The collateral basis the cap is applied to; callers pass min(cash, shares - cash)
    function validateFee(uint256 fee, uint256 cashValue) public view override {
        _validateFeeWithMaxFeeRate(fee, cashValue, maxFeeRateBps);
    }

    /// @notice Validates that the fee does not exceed the specified maximum fee rate
    /// @param fee           - The fee amount being charged, denominated in collateral
    /// @param cashValue     - The collateral basis the cap is applied to; callers pass min(cash, shares - cash)
    /// @param maxFeeRate    - The maximum fee rate allowed in basis points
    function _validateFeeWithMaxFeeRate(uint256 fee, uint256 cashValue, uint256 maxFeeRate) internal pure override {
        if (fee == 0) return;

        // No limit enforced if rate is 0
        if (maxFeeRate == 0) return;
        uint256 maxAllowedFee = (cashValue * maxFeeRate) / BPS_DENOMINATOR;
        if (fee > maxAllowedFee) revert FeeExceedsMaxRate();
    }

    /// @notice Sets the fee receiver address
    /// @param _feeReceiver - The new fee receiver address, never the zero address
    function _setFeeReceiver(address _feeReceiver) internal override {
        if (_feeReceiver == address(0)) revert InvalidFeeReceiver();
        feeReceiver = _feeReceiver;
        emit FeeReceiverUpdated(_feeReceiver);
    }

    /// @notice Sets the maximum fee rate in basis points
    /// @param _maxFeeRateBps - The new max fee rate in bps (e.g., 500 = 5%), at most 9_999
    function _setMaxFeeRate(uint256 _maxFeeRateBps) internal override {
        if (_maxFeeRateBps >= MAX_FEE_RATE_BPS_CAP) revert MaxFeeRateExceedsCeiling();

        maxFeeRateBps = _maxFeeRateBps;
        emit MaxFeeRateUpdated(_maxFeeRateBps);
    }
}

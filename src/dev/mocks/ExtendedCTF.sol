// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { IERC20 } from "openzeppelin-contracts/token/ERC20/IERC20.sol";
import { IERC1155 } from "openzeppelin-contracts/token/ERC1155/IERC1155.sol";
import { IERC1155Receiver } from "openzeppelin-contracts/token/ERC1155/IERC1155Receiver.sol";
import { IConditionalTokens } from "exchange/interfaces/IConditionalTokens.sol";

/// @title ExtendedCTF
/// @notice Wraps ConditionalTokens to add getPositionId function that takes questionId and outcome
/// @notice This contract implements IConditionalTokens and IERC1155 and delegates most calls to the underlying ConditionalTokens
contract ExtendedCTF is IConditionalTokens, IERC1155Receiver {
    IConditionalTokens public immutable baseCTF;
    IERC20 public wcol; // Collateral token
    address public oracle; // Default oracle address

    constructor(address _baseCTF) {
        baseCTF = IConditionalTokens(_baseCTF);
    }

    /// @dev Sets the collateral token address.
    /// @param _wcol The collateral token address.
    function setWcol(IERC20 _wcol) external {
        wcol = _wcol;
    }

    /// @dev Sets the oracle address.
    /// @param _oracle The oracle address.
    function setOracle(address _oracle) external {
        oracle = _oracle;
    }

    /// @dev Helper function to get condition ID from question ID using the stored oracle.
    /// @param _questionId The ID of the question.
    /// @return The condition ID.
    function _getConditionIdFromQuestion(bytes32 _questionId) internal view returns (bytes32) {
        return baseCTF.getConditionId(oracle, _questionId, 2);
    }

    /// @dev Constructs a position ID from a question ID and an outcome.
    /// @param _questionId The ID of the question.
    /// @param _outcome The outcome (true for yes, false for no).
    /// @return The position ID.
    function getPositionId(bytes32 _questionId, bool _outcome) external view returns (uint256) {
        bytes32 collectionId = baseCTF.getCollectionId(
            bytes32(0),
            _getConditionIdFromQuestion(_questionId),
            _outcome ? 2 : 1 // 2 (0b10) is yes, 1 (0b01) is no - matching BaseExchangeTest convention
        );

        uint256 positionId = baseCTF.getPositionId(wcol, collectionId);
        return positionId;
    }

    // Delegate all other IConditionalTokens functions to baseCTF
    function payoutNumerators(bytes32 conditionId, uint256 index) external view returns (uint256) {
        return baseCTF.payoutNumerators(conditionId, index);
    }

    function payoutDenominator(bytes32 conditionId) external view returns (uint256) {
        return baseCTF.payoutDenominator(conditionId);
    }

    function prepareCondition(address _oracle, bytes32 questionId, uint256 outcomeSlotCount) external {
        baseCTF.prepareCondition(_oracle, questionId, outcomeSlotCount);
    }

    function reportPayouts(bytes32 questionId, uint256[] calldata payouts) external {
        baseCTF.reportPayouts(questionId, payouts);
    }

    function splitPosition(
        IERC20 collateralToken,
        bytes32 parentCollectionId,
        bytes32 conditionId,
        uint256[] calldata partition,
        uint256 amount
    ) external {
        // ExtendedCTF needs to pull tokens from msg.sender first, then baseCTF will pull from ExtendedCTF
        // Check if we need to transfer collateral (when parentCollectionId is 0)
        if (parentCollectionId == bytes32(0)) {
            // Pull tokens from the original caller to ExtendedCTF
            require(collateralToken.transferFrom(msg.sender, address(this), amount), "could not receive collateral tokens");
            // Approve baseCTF to spend the tokens
            require(collateralToken.approve(address(baseCTF), amount), "could not approve baseCTF");
        }
        // Delegate to baseCTF - it will pull from ExtendedCTF (msg.sender from baseCTF's perspective)
        // and mint tokens to ExtendedCTF
        baseCTF.splitPosition(collateralToken, parentCollectionId, conditionId, partition, amount);
        // Transfer minted tokens from ExtendedCTF to the original caller
        // Calculate position IDs that were minted
        uint256[] memory positionIds = new uint256[](partition.length);
        for (uint256 i = 0; i < partition.length; i++) {
            bytes32 collectionId = baseCTF.getCollectionId(parentCollectionId, conditionId, partition[i]);
            positionIds[i] = baseCTF.getPositionId(collateralToken, collectionId);
        }
        // Transfer all minted tokens to the original caller
        uint256[] memory amounts = new uint256[](partition.length);
        for (uint256 i = 0; i < partition.length; i++) {
            amounts[i] = amount;
        }
        IERC1155(address(baseCTF)).safeBatchTransferFrom(address(this), msg.sender, positionIds, amounts, "");
        // Clean up approval if we set one
        if (parentCollectionId == bytes32(0)) {
            collateralToken.approve(address(baseCTF), 0);
        }
    }

    function mergePositions(
        IERC20 collateralToken,
        bytes32 parentCollectionId,
        bytes32 conditionId,
        uint256[] calldata partition,
        uint256 amount
    ) external {
        // ExtendedCTF needs to pull tokens from msg.sender first, then baseCTF will burn from ExtendedCTF
        // Calculate position IDs that need to be transferred
        uint256[] memory positionIds = new uint256[](partition.length);
        for (uint256 i = 0; i < partition.length; i++) {
            bytes32 collectionId = baseCTF.getCollectionId(parentCollectionId, conditionId, partition[i]);
            positionIds[i] = baseCTF.getPositionId(collateralToken, collectionId);
        }
        // Transfer tokens from the caller to ExtendedCTF
        uint256[] memory amounts = new uint256[](partition.length);
        for (uint256 i = 0; i < partition.length; i++) {
            amounts[i] = amount;
        }
        IERC1155(address(baseCTF)).safeBatchTransferFrom(msg.sender, address(this), positionIds, amounts, "");
        
        // Delegate to baseCTF - it will burn tokens from ExtendedCTF and mint/transfer to ExtendedCTF
        baseCTF.mergePositions(collateralToken, parentCollectionId, conditionId, partition, amount);
        // If merging to collateral (parentCollectionId is 0), transfer the collateral back to the original caller
        if (parentCollectionId == bytes32(0)) {
            uint256 balance = collateralToken.balanceOf(address(this));
            if (balance > 0) {
                require(collateralToken.transfer(msg.sender, balance), "could not send collateral tokens");
            }
        }
    }

    function redeemPositions(
        IERC20 collateralToken,
        bytes32 parentCollectionId,
        bytes32 conditionId,
        uint256[] calldata indexSets
    ) external {
        // Delegate to baseCTF first - it will burn tokens from ExtendedCTF and mint/transfer to ExtendedCTF
        baseCTF.redeemPositions(collateralToken, parentCollectionId, conditionId, indexSets);
        // If redeeming to collateral (parentCollectionId is 0), transfer the collateral back to the original caller
        if (parentCollectionId == bytes32(0)) {
            uint256 balance = collateralToken.balanceOf(address(this));
            if (balance > 0) {
                require(collateralToken.transfer(msg.sender, balance), "could not transfer payout to message sender");
            }
        }
    }

    function getOutcomeSlotCount(bytes32 conditionId) external view returns (uint256) {
        return baseCTF.getOutcomeSlotCount(conditionId);
    }

    function getConditionId(address _oracle, bytes32 questionId, uint256 outcomeSlotCount)
        external
        view
        returns (bytes32)
    {
        // Note: Changed to view because calling external contract functions requires view
        // even though the underlying function is pure
        return baseCTF.getConditionId(_oracle, questionId, outcomeSlotCount);
    }

    function getCollectionId(bytes32 parentCollectionId, bytes32 conditionId, uint256 indexSet)
        external
        view
        returns (bytes32)
    {
        return baseCTF.getCollectionId(parentCollectionId, conditionId, indexSet);
    }

    function getPositionId(IERC20 collateralToken, bytes32 collectionId) external view returns (uint256) {
        // Note: Changed to view because calling external contract functions requires view
        // even though the underlying function is pure
        return baseCTF.getPositionId(collateralToken, collectionId);
    }

    // ERC1155 functions - delegate to baseCTF
    function balanceOf(address account, uint256 id) external view returns (uint256) {
        return IERC1155(address(baseCTF)).balanceOf(account, id);
    }

    function balanceOfBatch(address[] calldata accounts, uint256[] calldata ids)
        external
        view
        returns (uint256[] memory)
    {
        return IERC1155(address(baseCTF)).balanceOfBatch(accounts, ids);
    }

    function setApprovalForAll(address operator, bool approved) external {
        IERC1155(address(baseCTF)).setApprovalForAll(operator, approved);
    }

    function isApprovedForAll(address account, address operator) external view returns (bool) {
        return IERC1155(address(baseCTF)).isApprovedForAll(account, operator);
    }

    function safeTransferFrom(
        address from,
        address to,
        uint256 id,
        uint256 amount,
        bytes calldata data
    ) external {
        IERC1155(address(baseCTF)).safeTransferFrom(from, to, id, amount, data);
    }

    function safeBatchTransferFrom(
        address from,
        address to,
        uint256[] calldata ids,
        uint256[] calldata amounts,
        bytes calldata data
    ) external {
        IERC1155(address(baseCTF)).safeBatchTransferFrom(from, to, ids, amounts, data);
    }

    // ERC1155Receiver implementation
    function onERC1155Received(
        address,
        address,
        uint256,
        uint256,
        bytes calldata
    ) external pure returns (bytes4) {
        return IERC1155Receiver.onERC1155Received.selector;
    }

    function onERC1155BatchReceived(
        address,
        address,
        uint256[] calldata,
        uint256[] calldata,
        bytes calldata
    ) external pure returns (bytes4) {
        return IERC1155Receiver.onERC1155BatchReceived.selector;
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC1155Receiver).interfaceId;
    }
}


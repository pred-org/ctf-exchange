// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

import { IRegistry } from "../interfaces/IRegistry.sol";

struct OutcomeToken {
    uint256 complement;
    bytes32 conditionId;
}

struct QuestionTokenPair {
    uint256 yesTokenId;
    uint256 noTokenId;
}

/// @title Registry
abstract contract Registry is IRegistry {
    mapping(uint256 => OutcomeToken) public registry;
    mapping(bytes32 => QuestionTokenPair) public questionIdToTokens;

    /// @notice Gets the conditionId from a tokenId
    /// @param token    - The token
    function getConditionId(uint256 token) public view override returns (bytes32) {
        return registry[ token].conditionId;
    }

    /// @notice Gets the complement of a tokenId
    /// @param token    - The token
    function getComplement(uint256 token) public view override returns (uint256) {
        validateTokenId(token);
        return registry[ token].complement;
    }

    /// @notice Gets the tokenId for a given questionId and outcome
    /// @param questionId - The question ID
    /// @param isYes      - Whether this is a Yes outcome
    /// @return tokenId   - The tokenId (yesTokenId if isYes is true, noTokenId otherwise)
    function getTokenIdByQuestion(bytes32 questionId, bool isYes) public view override returns (uint256) {
        QuestionTokenPair memory pair = questionIdToTokens[questionId];
        if (pair.yesTokenId == 0 && pair.noTokenId == 0) revert InvalidTokenId();
        return isYes ? pair.yesTokenId : pair.noTokenId;
    }

    /// @notice Validates the complement of a tokenId
    /// @param token        - The tokenId
    /// @param complement   - The complement to be validated
    function validateComplement(uint256 token, uint256 complement) public view override {
        if (getComplement(token) != complement) revert InvalidComplement();
    }
    /// @notice Validates that a tokenId is registered
    /// @param tokenId - The tokenId

    function validateTokenId(uint256 tokenId) public view override {
        if (registry[ tokenId].complement == 0) revert InvalidTokenId();
    }

    function _registerToken(uint256 token0, uint256 token1, bytes32 conditionId, bytes32 questionId) internal {
        if (token0 == token1 || (token0 == 0 || token1 == 0)) revert InvalidTokenId();
        if (registry[ token0].complement != 0 || registry[ token1].complement != 0) revert AlreadyRegistered();
        if (questionIdToTokens[questionId].yesTokenId != 0) revert AlreadyRegistered();

        registry[ token0] = OutcomeToken({complement: token1, conditionId: conditionId});
        registry[ token1] = OutcomeToken({complement: token0, conditionId: conditionId});

        questionIdToTokens[questionId] = QuestionTokenPair({yesTokenId: token0, noTokenId: token1});

        emit TokenRegistered(token0, token1, conditionId);
        emit TokenRegistered(token1, token0, conditionId);
    }
}

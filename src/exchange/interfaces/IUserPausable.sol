// SPDX-License-Identifier: MIT
pragma solidity <0.9.0;

interface IUserPausableEE {
    /// @notice Thrown when an order's maker or signer has paused its account
    error UserIsPaused();

    /// @notice Thrown when a user that is already paused, or has a pause scheduled, pauses again
    error UserAlreadyPaused();

    /// @notice Thrown when the user pause block interval would exceed the maximum
    error ExceedsMaxPauseInterval();

    /// @notice Emitted when the user pause block interval is updated
    event UserPauseBlockIntervalUpdated(uint256 oldInterval, uint256 newInterval);

    /// @notice Emitted when a user pauses their account
    event UserPaused(address indexed user, uint256 effectivePauseBlock);

    /// @notice Emitted when a user unpauses their account
    event UserUnpaused(address indexed user);
}

abstract contract IUserPausable is IUserPausableEE {
    function isUserPaused(address usr) public view virtual returns (bool);

    function pauseUser() external virtual;

    function unpauseUser() external virtual;
}

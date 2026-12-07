# UserPausable

Lets a user pause its own account on-chain. There is no on-chain cancel, so this is a user's escape hatch if it no longer wants any of its signed orders filled (for example if the operator is unavailable). A pause only takes effect `userPauseBlockInterval` blocks after the user asks for it, so it can't be used to make a match that is already in flight revert. Once effective, every order whose `maker` or `signer` is paused fails validation (`UserIsPaused`) on every path, including the cross-matching adapter's `performOrderChecks`. For a proxy or Safe order the maker is the wallet and the signer is the EOA that signs for it, so a pause from either one stops the wallet's orders. Each exchange keeps its own pause, so a user who trades on both the binary and the neg-risk exchange pauses on each.

## `userPauseBlockInterval`

Number of blocks between a `pauseUser` call and the pause taking effect. Defaults to `100`; the admin can change it up to `302_400` (`setUserPauseBlockInterval` on `CTFExchange`). Changing it does not move pauses already scheduled.

## `userPausedBlockAt`

Mapping from a user to the block at which its pause takes effect, or `0` if it has none.

## `isUserPaused`

Returns `true` if the user has a pause scheduled and the current block is at or after it.

Parameters:

```java
address user // the user to check
```

## `pauseUser`

Schedules a pause of `msg.sender` at `block.number + userPauseBlockInterval`.

Requirements:

- `msg.sender` has no pause, scheduled or effective (`UserAlreadyPaused`)

Emits:

- `UserPaused(msg.sender, effectivePauseBlock)`

## `unpauseUser`

Clears `msg.sender`'s pause, whether it has taken effect yet or not.

Emits:

- `UserUnpaused(msg.sender)`

## `_setUserPauseBlockInterval`

Sets `userPauseBlockInterval`.

Requirements:

- `blockInterval` is at most `302_400` (`ExceedsMaxPauseInterval`)

Emits:

- `UserPauseBlockIntervalUpdated(oldInterval, blockInterval)`

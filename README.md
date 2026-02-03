# Token Time Lock

Lock any ERC20 token until a specified timestamp. Supports multiple concurrent locks per user.

## Features

- Lock any ERC20 token with a custom unlock time
- Multiple locks per user (each gets a unique ID)
- Extend lock duration (can only extend, never shorten)
- Rescue accidentally sent tokens
- SafeERC20 for non-standard tokens

## Safety Limits

| Limit | Value |
|-------|-------|
| Min lock duration | 1 hour |
| Max lock duration | 365 days |
| Min amount | > 0 |

## Usage

```solidity
// 1. Approve the contract
token.approve(timeLockAddress, amount);

// 2. Lock tokens (returns lockId)
uint256 lockId = timeLock.deposit(tokenAddress, amount, unlockTimestamp);

// 3. After unlock time, withdraw
timeLock.withdraw(lockId);
```

## Build & Test

```bash
forge build
forge test
```

## Deploy

```bash
forge create src/TokenTimeLock.sol:TokenTimeLock --rpc-url <RPC_URL> --private-key <PRIVATE_KEY>
```

## License

MIT

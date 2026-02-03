// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @dev Interface of the ERC-20 standard as defined in the ERC.
 * OpenZeppelin Contracts v5.4.0
 */
interface IERC20 {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
}

/**
 * @title SafeERC20
 * @dev Wrappers around ERC-20 operations that throw on failure.
 * OpenZeppelin Contracts v5.5.0 (simplified - only safeTransfer/safeTransferFrom)
 */
library SafeERC20 {
    error SafeERC20FailedOperation(address token);

    function safeTransfer(IERC20 token, address to, uint256 value) internal {
        bytes4 selector = IERC20.transfer.selector;
        bool success;

        assembly ("memory-safe") {
            let fmp := mload(0x40)
            mstore(0x00, selector)
            mstore(0x04, and(to, shr(96, not(0))))
            mstore(0x24, value)
            success := call(gas(), token, 0, 0x00, 0x44, 0x00, 0x20)
            if iszero(and(success, eq(mload(0x00), 1))) {
                if iszero(success) {
                    returndatacopy(fmp, 0x00, returndatasize())
                    revert(fmp, returndatasize())
                }
                success := and(success, and(iszero(returndatasize()), gt(extcodesize(token), 0)))
            }
            mstore(0x40, fmp)
        }

        if (!success) revert SafeERC20FailedOperation(address(token));
    }

    function safeTransferFrom(IERC20 token, address from, address to, uint256 value) internal {
        bytes4 selector = IERC20.transferFrom.selector;
        bool success;

        assembly ("memory-safe") {
            let fmp := mload(0x40)
            mstore(0x00, selector)
            mstore(0x04, and(from, shr(96, not(0))))
            mstore(0x24, and(to, shr(96, not(0))))
            mstore(0x44, value)
            success := call(gas(), token, 0, 0x00, 0x64, 0x00, 0x20)
            if iszero(and(success, eq(mload(0x00), 1))) {
                if iszero(success) {
                    returndatacopy(fmp, 0x00, returndatasize())
                    revert(fmp, returndatasize())
                }
                success := and(success, and(iszero(returndatasize()), gt(extcodesize(token), 0)))
            }
            mstore(0x40, fmp)
            mstore(0x60, 0)
        }

        if (!success) revert SafeERC20FailedOperation(address(token));
    }
}

/**
 * @title TokenTimeLock
 * @notice Allows users to lock any ERC20 token until a specified timestamp
 * @dev Supports multiple concurrent locks per user via lock IDs
 *
 * Safety features:
 * - Max lock duration: 365 days (can extend later if needed)
 * - Min lock duration: 1 hour (prevents accidental instant locks)
 * - Zero address check for tokens
 * - Rescue function for accidentally sent tokens
 */
contract TokenTimeLock {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_LOCK_DURATION = 365 days;
    uint256 public constant MIN_LOCK_DURATION = 1 hours;

    struct Lock {
        address token;
        uint256 amount;
        uint256 unlockTime;
    }

    /// @notice Tracks locked tokens: user => lockId => Lock
    mapping(address => mapping(uint256 => Lock)) public locks;

    /// @notice Tracks the next lock ID for each user
    mapping(address => uint256) public userLockCount;

    /// @notice Tracks total locked amount per token (for rescue accounting)
    mapping(address => uint256) public totalLocked;

    event Deposited(
        address indexed user,
        address indexed token,
        uint256 indexed lockId,
        uint256 amount,
        uint256 unlockTime
    );

    event Withdrawn(
        address indexed user,
        address indexed token,
        uint256 indexed lockId,
        uint256 amount
    );

    event Extended(
        address indexed user,
        uint256 indexed lockId,
        uint256 oldUnlockTime,
        uint256 newUnlockTime
    );

    event Rescued(
        address indexed token,
        address indexed to,
        uint256 amount
    );

    /**
     * @notice Lock tokens until a specified timestamp
     * @param token The ERC20 token address to lock
     * @param amount The amount of tokens to lock
     * @param unlockTime Unix timestamp when tokens can be withdrawn
     * @return lockId The ID of the created lock
     */
    function deposit(address token, uint256 amount, uint256 unlockTime)
        external
        returns (uint256 lockId)
    {
        require(token != address(0), "Invalid token address");
        require(amount > 0, "Amount must be > 0");
        require(unlockTime > block.timestamp, "Unlock time must be in future");
        require(
            unlockTime >= block.timestamp + MIN_LOCK_DURATION,
            "Lock duration too short (min 1 hour)"
        );
        require(
            unlockTime <= block.timestamp + MAX_LOCK_DURATION,
            "Lock duration too long (max 365 days)"
        );

        // Assign lock ID and increment counter
        lockId = userLockCount[msg.sender]++;

        // Store the lock
        locks[msg.sender][lockId] = Lock({
            token: token,
            amount: amount,
            unlockTime: unlockTime
        });

        // Track total locked for rescue accounting
        totalLocked[token] += amount;

        // Transfer tokens from user to this contract
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        emit Deposited(msg.sender, token, lockId, amount, unlockTime);
    }

    /**
     * @notice Withdraw locked tokens after unlock time has passed
     * @param lockId The ID of the lock to withdraw
     */
    function withdraw(uint256 lockId) external {
        Lock memory lock = locks[msg.sender][lockId];

        require(lock.amount > 0, "No lock found");
        require(block.timestamp >= lock.unlockTime, "Still locked");

        // Update total locked
        totalLocked[lock.token] -= lock.amount;

        // Clear state before external call (CEI pattern)
        delete locks[msg.sender][lockId];

        // Transfer tokens back to user
        IERC20(lock.token).safeTransfer(msg.sender, lock.amount);

        emit Withdrawn(msg.sender, lock.token, lockId, lock.amount);
    }

    /**
     * @notice Extend the unlock time of an existing lock
     * @dev Can only extend, not shorten. New time must still respect max duration from NOW
     * @param lockId The ID of the lock to extend
     * @param newUnlockTime The new unlock timestamp (must be later than current)
     */
    function extendLock(uint256 lockId, uint256 newUnlockTime) external {
        Lock storage lock = locks[msg.sender][lockId];

        require(lock.amount > 0, "No lock found");
        require(newUnlockTime > lock.unlockTime, "Can only extend, not shorten");
        require(
            newUnlockTime <= block.timestamp + MAX_LOCK_DURATION,
            "Extension too long (max 365 days from now)"
        );

        uint256 oldUnlockTime = lock.unlockTime;
        lock.unlockTime = newUnlockTime;

        emit Extended(msg.sender, lockId, oldUnlockTime, newUnlockTime);
    }

    /**
     * @notice Rescue tokens accidentally sent directly to this contract
     * @dev Only rescues excess tokens not accounted for in locks
     * @param token The token to rescue
     * @param to The address to send rescued tokens to
     */
    function rescue(address token, address to) external {
        require(to != address(0), "Invalid recipient");

        uint256 balance = IERC20(token).balanceOf(address(this));
        uint256 locked = totalLocked[token];

        require(balance > locked, "No excess tokens to rescue");

        uint256 excess = balance - locked;

        IERC20(token).safeTransfer(to, excess);

        emit Rescued(token, to, excess);
    }

    /**
     * @notice View function to check lock details
     * @param user The address to check
     * @param lockId The lock ID to check
     * @return token The locked token address
     * @return amount The locked amount
     * @return unlockTime The unlock timestamp
     * @return isUnlocked Whether the lock period has passed
     */
    function getLock(address user, uint256 lockId) external view returns (
        address token,
        uint256 amount,
        uint256 unlockTime,
        bool isUnlocked
    ) {
        Lock memory lock = locks[user][lockId];
        return (
            lock.token,
            lock.amount,
            lock.unlockTime,
            lock.amount > 0 && block.timestamp >= lock.unlockTime
        );
    }

    /**
     * @notice Get the number of locks created by a user
     * @param user The address to check
     * @return count The total number of locks created (includes withdrawn)
     */
    function getLockCount(address user) external view returns (uint256 count) {
        return userLockCount[user];
    }

    /**
     * @notice Get all active locks for a user
     * @param user The address to check
     * @return lockIds Array of lock IDs with non-zero amounts
     * @return lockData Array of corresponding Lock structs
     */
    function getActiveLocks(address user) external view returns (
        uint256[] memory lockIds,
        Lock[] memory lockData
    ) {
        uint256 total = userLockCount[user];

        // First pass: count active locks
        uint256 activeCount = 0;
        for (uint256 i = 0; i < total; i++) {
            if (locks[user][i].amount > 0) {
                activeCount++;
            }
        }

        // Second pass: populate arrays
        lockIds = new uint256[](activeCount);
        lockData = new Lock[](activeCount);
        uint256 index = 0;
        for (uint256 i = 0; i < total; i++) {
            if (locks[user][i].amount > 0) {
                lockIds[index] = i;
                lockData[index] = locks[user][i];
                index++;
            }
        }
    }

    /**
     * @notice Check how much of a token can be rescued
     * @param token The token to check
     * @return excess Amount that can be rescued (sent directly, not via deposit)
     */
    function rescuable(address token) external view returns (uint256 excess) {
        uint256 balance = IERC20(token).balanceOf(address(this));
        uint256 locked = totalLocked[token];
        return balance > locked ? balance - locked : 0;
    }
}

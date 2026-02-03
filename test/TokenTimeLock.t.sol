// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/TokenTimeLock.sol";
import "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Simple mock ERC20 for testing
contract MockERC20 is ERC20 {
    constructor(string memory name, string memory symbol) ERC20(name, symbol) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @notice Mock token that returns false on transfer (non-standard)
contract MockBadToken is ERC20 {
    constructor() ERC20("Bad", "BAD") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function transfer(address, uint256) public pure override returns (bool) {
        return false;
    }

    function transferFrom(address, address, uint256) public pure override returns (bool) {
        return false;
    }
}

contract TokenTimeLockTest is Test {
    TokenTimeLock public timeLock;
    MockERC20 public tokenA;
    MockERC20 public tokenB;

    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");

    uint256 public constant AMOUNT = 1000e18;
    uint256 public constant LOCK_DURATION = 30 days;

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

    function setUp() public {
        timeLock = new TokenTimeLock();
        tokenA = new MockERC20("Token A", "TKNA");
        tokenB = new MockERC20("Token B", "TKNB");

        // Mint tokens to users
        tokenA.mint(alice, AMOUNT * 10);
        tokenA.mint(bob, AMOUNT * 10);
        tokenB.mint(alice, AMOUNT * 10);
        tokenB.mint(bob, AMOUNT * 10);

        // Approve timeLock contract
        vm.prank(alice);
        tokenA.approve(address(timeLock), type(uint256).max);
        vm.prank(alice);
        tokenB.approve(address(timeLock), type(uint256).max);
        vm.prank(bob);
        tokenA.approve(address(timeLock), type(uint256).max);
        vm.prank(bob);
        tokenB.approve(address(timeLock), type(uint256).max);
    }

    // ============ Deposit Tests ============

    function test_Deposit_Success() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        assertEq(lockId, 0);
        assertEq(tokenA.balanceOf(address(timeLock)), AMOUNT);
        assertEq(tokenA.balanceOf(alice), AMOUNT * 10 - AMOUNT);

        (address token, uint256 amount, uint256 storedUnlockTime, bool isUnlocked) =
            timeLock.getLock(alice, lockId);

        assertEq(token, address(tokenA));
        assertEq(amount, AMOUNT);
        assertEq(storedUnlockTime, unlockTime);
        assertFalse(isUnlocked);
    }

    function test_Deposit_EmitsEvent() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.expectEmit(true, true, true, true);
        emit Deposited(alice, address(tokenA), 0, AMOUNT, unlockTime);

        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, unlockTime);
    }

    function test_Deposit_MultipleLocksSameToken() public {
        uint256 unlockTime1 = block.timestamp + LOCK_DURATION;
        uint256 unlockTime2 = block.timestamp + LOCK_DURATION + 30 days;

        vm.startPrank(alice);
        uint256 lockId1 = timeLock.deposit(address(tokenA), AMOUNT, unlockTime1);
        uint256 lockId2 = timeLock.deposit(address(tokenA), AMOUNT * 2, unlockTime2);
        vm.stopPrank();

        assertEq(lockId1, 0);
        assertEq(lockId2, 1);

        (address token1, uint256 amount1, uint256 time1,) = timeLock.getLock(alice, lockId1);
        (address token2, uint256 amount2, uint256 time2,) = timeLock.getLock(alice, lockId2);

        assertEq(token1, address(tokenA));
        assertEq(amount1, AMOUNT);
        assertEq(time1, unlockTime1);

        assertEq(token2, address(tokenA));
        assertEq(amount2, AMOUNT * 2);
        assertEq(time2, unlockTime2);

        assertEq(tokenA.balanceOf(address(timeLock)), AMOUNT * 3);
    }

    function test_Deposit_MultipleLocksDifferentTokens() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.startPrank(alice);
        uint256 lockId1 = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);
        uint256 lockId2 = timeLock.deposit(address(tokenB), AMOUNT * 2, unlockTime);
        vm.stopPrank();

        assertEq(lockId1, 0);
        assertEq(lockId2, 1);

        (address token1,,,) = timeLock.getLock(alice, lockId1);
        (address token2,,,) = timeLock.getLock(alice, lockId2);

        assertEq(token1, address(tokenA));
        assertEq(token2, address(tokenB));
    }

    function test_Deposit_RevertZeroAmount() public {
        vm.prank(alice);
        vm.expectRevert("Amount must be > 0");
        timeLock.deposit(address(tokenA), 0, block.timestamp + LOCK_DURATION);
    }

    function test_Deposit_RevertZeroAddress() public {
        vm.prank(alice);
        vm.expectRevert("Invalid token address");
        timeLock.deposit(address(0), AMOUNT, block.timestamp + LOCK_DURATION);
    }

    function test_Deposit_RevertPastUnlockTime() public {
        vm.prank(alice);
        vm.expectRevert("Unlock time must be in future");
        timeLock.deposit(address(tokenA), AMOUNT, block.timestamp);
    }

    function test_Deposit_RevertPastUnlockTimeInPast() public {
        vm.warp(1000);
        vm.prank(alice);
        vm.expectRevert("Unlock time must be in future");
        timeLock.deposit(address(tokenA), AMOUNT, 999);
    }

    function test_Deposit_RevertTooShort() public {
        vm.prank(alice);
        vm.expectRevert("Lock duration too short (min 1 hour)");
        timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + 30 minutes);
    }

    function test_Deposit_RevertTooLong() public {
        vm.prank(alice);
        vm.expectRevert("Lock duration too long (max 365 days)");
        timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + 366 days);
    }

    function test_Deposit_ExactlyMinDuration() public {
        uint256 unlockTime = block.timestamp + 1 hours;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        (, uint256 amount,,) = timeLock.getLock(alice, lockId);
        assertEq(amount, AMOUNT);
    }

    function test_Deposit_ExactlyMaxDuration() public {
        uint256 unlockTime = block.timestamp + 365 days;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        (, uint256 amount,,) = timeLock.getLock(alice, lockId);
        assertEq(amount, AMOUNT);
    }

    function test_Deposit_IncreasesLockCount() public {
        assertEq(timeLock.getLockCount(alice), 0);

        vm.startPrank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + LOCK_DURATION);
        assertEq(timeLock.getLockCount(alice), 1);

        timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + LOCK_DURATION);
        assertEq(timeLock.getLockCount(alice), 2);

        timeLock.deposit(address(tokenB), AMOUNT, block.timestamp + LOCK_DURATION);
        assertEq(timeLock.getLockCount(alice), 3);
        vm.stopPrank();
    }

    function test_Deposit_UpdatesTotalLocked() public {
        assertEq(timeLock.totalLocked(address(tokenA)), 0);

        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + LOCK_DURATION);
        assertEq(timeLock.totalLocked(address(tokenA)), AMOUNT);

        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT * 2, block.timestamp + LOCK_DURATION);
        assertEq(timeLock.totalLocked(address(tokenA)), AMOUNT * 3);
    }

    // ============ Withdraw Tests ============

    function test_Withdraw_Success() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        // Warp past unlock time
        vm.warp(unlockTime);

        uint256 balanceBefore = tokenA.balanceOf(alice);

        vm.prank(alice);
        timeLock.withdraw(lockId);

        assertEq(tokenA.balanceOf(alice), balanceBefore + AMOUNT);
        assertEq(tokenA.balanceOf(address(timeLock)), 0);

        // Lock should be cleared
        (, uint256 amount,,) = timeLock.getLock(alice, lockId);
        assertEq(amount, 0);
    }

    function test_Withdraw_EmitsEvent() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.warp(unlockTime);

        vm.expectEmit(true, true, true, true);
        emit Withdrawn(alice, address(tokenA), lockId, AMOUNT);

        vm.prank(alice);
        timeLock.withdraw(lockId);
    }

    function test_Withdraw_RevertBeforeUnlock() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        // Try to withdraw before unlock time
        vm.prank(alice);
        vm.expectRevert("Still locked");
        timeLock.withdraw(lockId);

        // Warp to 1 second before unlock
        vm.warp(unlockTime - 1);
        vm.prank(alice);
        vm.expectRevert("Still locked");
        timeLock.withdraw(lockId);
    }

    function test_Withdraw_RevertNoLock() public {
        vm.prank(alice);
        vm.expectRevert("No lock found");
        timeLock.withdraw(999);
    }

    function test_Withdraw_RevertDoubleWithdraw() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.warp(unlockTime);

        vm.prank(alice);
        timeLock.withdraw(lockId);

        // Second withdraw should fail
        vm.prank(alice);
        vm.expectRevert("No lock found");
        timeLock.withdraw(lockId);
    }

    function test_Withdraw_CannotWithdrawOtherUsersLock() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.warp(unlockTime);

        // Bob tries to withdraw Alice's lock
        vm.prank(bob);
        vm.expectRevert("No lock found");
        timeLock.withdraw(lockId);
    }

    function test_Withdraw_MultipleLocksIndependent() public {
        uint256 unlockTime1 = block.timestamp + LOCK_DURATION;
        uint256 unlockTime2 = block.timestamp + LOCK_DURATION + 30 days;

        vm.startPrank(alice);
        uint256 lockId1 = timeLock.deposit(address(tokenA), AMOUNT, unlockTime1);
        uint256 lockId2 = timeLock.deposit(address(tokenA), AMOUNT * 2, unlockTime2);
        vm.stopPrank();

        // Warp to first unlock time
        vm.warp(unlockTime1);

        // Can withdraw first lock
        vm.prank(alice);
        timeLock.withdraw(lockId1);

        // Second lock still locked
        vm.prank(alice);
        vm.expectRevert("Still locked");
        timeLock.withdraw(lockId2);

        // Warp to second unlock time
        vm.warp(unlockTime2);

        // Now can withdraw second lock
        vm.prank(alice);
        timeLock.withdraw(lockId2);
    }

    function test_Withdraw_UpdatesTotalLocked() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);
        assertEq(timeLock.totalLocked(address(tokenA)), AMOUNT);

        vm.warp(unlockTime);

        vm.prank(alice);
        timeLock.withdraw(lockId);
        assertEq(timeLock.totalLocked(address(tokenA)), 0);
    }

    // ============ ExtendLock Tests ============

    function test_ExtendLock_Success() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;
        uint256 newUnlockTime = block.timestamp + LOCK_DURATION + 30 days;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.prank(alice);
        timeLock.extendLock(lockId, newUnlockTime);

        (, , uint256 storedUnlockTime,) = timeLock.getLock(alice, lockId);
        assertEq(storedUnlockTime, newUnlockTime);
    }

    function test_ExtendLock_EmitsEvent() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;
        uint256 newUnlockTime = block.timestamp + LOCK_DURATION + 30 days;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.expectEmit(true, true, true, true);
        emit Extended(alice, lockId, unlockTime, newUnlockTime);

        vm.prank(alice);
        timeLock.extendLock(lockId, newUnlockTime);
    }

    function test_ExtendLock_RevertNoLock() public {
        vm.prank(alice);
        vm.expectRevert("No lock found");
        timeLock.extendLock(999, block.timestamp + LOCK_DURATION);
    }

    function test_ExtendLock_RevertCannotShorten() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.prank(alice);
        vm.expectRevert("Can only extend, not shorten");
        timeLock.extendLock(lockId, unlockTime - 1 days);
    }

    function test_ExtendLock_RevertSameTime() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.prank(alice);
        vm.expectRevert("Can only extend, not shorten");
        timeLock.extendLock(lockId, unlockTime);
    }

    function test_ExtendLock_RevertTooLong() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.prank(alice);
        vm.expectRevert("Extension too long (max 365 days from now)");
        timeLock.extendLock(lockId, block.timestamp + 366 days);
    }

    function test_ExtendLock_CanExtendMultipleTimes() public {
        uint256 unlockTime = block.timestamp + 30 days;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        // First extension
        vm.prank(alice);
        timeLock.extendLock(lockId, block.timestamp + 60 days);

        // Warp forward
        vm.warp(block.timestamp + 30 days);

        // Second extension (from new time)
        vm.prank(alice);
        timeLock.extendLock(lockId, block.timestamp + 90 days);

        (, , uint256 storedUnlockTime,) = timeLock.getLock(alice, lockId);
        assertEq(storedUnlockTime, block.timestamp + 90 days);
    }

    function test_ExtendLock_OtherUserCannotExtend() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.prank(bob);
        vm.expectRevert("No lock found");
        timeLock.extendLock(lockId, unlockTime + 30 days);
    }

    // ============ Rescue Tests ============

    function test_Rescue_Success() public {
        // Send tokens directly to contract (not via deposit)
        tokenA.mint(address(timeLock), AMOUNT);

        assertEq(timeLock.rescuable(address(tokenA)), AMOUNT);

        vm.expectEmit(true, true, true, true);
        emit Rescued(address(tokenA), alice, AMOUNT);

        timeLock.rescue(address(tokenA), alice);

        assertEq(tokenA.balanceOf(alice), AMOUNT * 10 + AMOUNT);
        assertEq(timeLock.rescuable(address(tokenA)), 0);
    }

    function test_Rescue_OnlyExcess() public {
        // Lock some tokens normally
        uint256 unlockTime = block.timestamp + LOCK_DURATION;
        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        // Send extra tokens directly
        tokenA.mint(address(timeLock), AMOUNT / 2);

        assertEq(timeLock.rescuable(address(tokenA)), AMOUNT / 2);

        timeLock.rescue(address(tokenA), bob);

        // Bob gets excess
        assertEq(tokenA.balanceOf(bob), AMOUNT * 10 + AMOUNT / 2);

        // Locked tokens still there
        assertEq(tokenA.balanceOf(address(timeLock)), AMOUNT);
    }

    function test_Rescue_RevertNoExcess() public {
        vm.expectRevert("No excess tokens to rescue");
        timeLock.rescue(address(tokenA), alice);
    }

    function test_Rescue_RevertNoExcessAfterDeposit() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;
        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.expectRevert("No excess tokens to rescue");
        timeLock.rescue(address(tokenA), alice);
    }

    function test_Rescue_RevertZeroAddress() public {
        tokenA.mint(address(timeLock), AMOUNT);

        vm.expectRevert("Invalid recipient");
        timeLock.rescue(address(tokenA), address(0));
    }

    function test_Rescue_AnyoneCanCall() public {
        tokenA.mint(address(timeLock), AMOUNT);

        // Random user can rescue to themselves
        address randomUser = makeAddr("random");

        vm.prank(randomUser);
        timeLock.rescue(address(tokenA), randomUser);

        assertEq(tokenA.balanceOf(randomUser), AMOUNT);
    }

    function test_Rescuable_ReturnsZeroWhenNoExcess() public view {
        assertEq(timeLock.rescuable(address(tokenA)), 0);
    }

    function test_Rescuable_ReturnsExcessAmount() public {
        tokenA.mint(address(timeLock), AMOUNT);
        assertEq(timeLock.rescuable(address(tokenA)), AMOUNT);

        // After lock, excess decreases if we had pre-existing balance
        // But since we're minting directly, totalLocked doesn't change
        uint256 unlockTime = block.timestamp + LOCK_DURATION;
        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT / 2, unlockTime);

        // Now have AMOUNT + AMOUNT/2 balance, but only AMOUNT/2 locked
        assertEq(timeLock.rescuable(address(tokenA)), AMOUNT);
    }

    // ============ getLock Tests ============

    function test_GetLock_ReturnsCorrectData() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        (address token, uint256 amount, uint256 storedUnlockTime, bool isUnlocked) =
            timeLock.getLock(alice, lockId);

        assertEq(token, address(tokenA));
        assertEq(amount, AMOUNT);
        assertEq(storedUnlockTime, unlockTime);
        assertFalse(isUnlocked);
    }

    function test_GetLock_IsUnlockedAfterTime() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        (, , , bool isUnlockedBefore) = timeLock.getLock(alice, lockId);
        assertFalse(isUnlockedBefore);

        vm.warp(unlockTime);

        (, , , bool isUnlockedAfter) = timeLock.getLock(alice, lockId);
        assertTrue(isUnlockedAfter);
    }

    function test_GetLock_NonExistentLock() public view {
        (address token, uint256 amount, uint256 unlockTime, bool isUnlocked) =
            timeLock.getLock(alice, 999);

        assertEq(token, address(0));
        assertEq(amount, 0);
        assertEq(unlockTime, 0);
        assertFalse(isUnlocked);
    }

    // ============ getActiveLocks Tests ============

    function test_GetActiveLocks_NoLocks() public view {
        (uint256[] memory lockIds, TokenTimeLock.Lock[] memory lockData) =
            timeLock.getActiveLocks(alice);

        assertEq(lockIds.length, 0);
        assertEq(lockData.length, 0);
    }

    function test_GetActiveLocks_MultipleLocks() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.startPrank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, unlockTime);
        timeLock.deposit(address(tokenB), AMOUNT * 2, unlockTime);
        timeLock.deposit(address(tokenA), AMOUNT * 3, unlockTime);
        vm.stopPrank();

        (uint256[] memory lockIds, TokenTimeLock.Lock[] memory lockData) =
            timeLock.getActiveLocks(alice);

        assertEq(lockIds.length, 3);
        assertEq(lockData.length, 3);

        assertEq(lockIds[0], 0);
        assertEq(lockIds[1], 1);
        assertEq(lockIds[2], 2);

        assertEq(lockData[0].token, address(tokenA));
        assertEq(lockData[0].amount, AMOUNT);

        assertEq(lockData[1].token, address(tokenB));
        assertEq(lockData[1].amount, AMOUNT * 2);

        assertEq(lockData[2].token, address(tokenA));
        assertEq(lockData[2].amount, AMOUNT * 3);
    }

    function test_GetActiveLocks_ExcludesWithdrawn() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.startPrank(alice);
        uint256 lockId0 = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);
        timeLock.deposit(address(tokenB), AMOUNT * 2, unlockTime);
        timeLock.deposit(address(tokenA), AMOUNT * 3, unlockTime);
        vm.stopPrank();

        // Withdraw first lock
        vm.warp(unlockTime);
        vm.prank(alice);
        timeLock.withdraw(lockId0);

        (uint256[] memory lockIds, TokenTimeLock.Lock[] memory lockData) =
            timeLock.getActiveLocks(alice);

        assertEq(lockIds.length, 2);
        assertEq(lockIds[0], 1);
        assertEq(lockIds[1], 2);

        assertEq(lockData[0].token, address(tokenB));
        assertEq(lockData[1].token, address(tokenA));
    }

    // ============ Constants Tests ============

    function test_Constants() public view {
        assertEq(timeLock.MAX_LOCK_DURATION(), 365 days);
        assertEq(timeLock.MIN_LOCK_DURATION(), 1 hours);
    }

    // ============ Edge Cases ============

    function test_WithdrawExactlyAtUnlockTime() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.warp(unlockTime); // Exactly at unlock time

        vm.prank(alice);
        timeLock.withdraw(lockId);

        assertEq(tokenA.balanceOf(alice), AMOUNT * 10);
    }

    // ============ Fuzz Tests ============

    function testFuzz_Deposit(uint256 amount, uint256 duration) public {
        amount = bound(amount, 1, AMOUNT * 10);
        duration = bound(duration, 1 hours, 365 days);

        uint256 unlockTime = block.timestamp + duration;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), amount, unlockTime);

        (address token, uint256 storedAmount, uint256 storedUnlockTime,) =
            timeLock.getLock(alice, lockId);

        assertEq(token, address(tokenA));
        assertEq(storedAmount, amount);
        assertEq(storedUnlockTime, unlockTime);
    }

    function testFuzz_DepositAndWithdraw(uint256 amount, uint256 duration) public {
        amount = bound(amount, 1, AMOUNT * 10);
        duration = bound(duration, 1 hours, 365 days);

        uint256 unlockTime = block.timestamp + duration;
        uint256 balanceBefore = tokenA.balanceOf(alice);

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), amount, unlockTime);

        vm.warp(unlockTime);

        vm.prank(alice);
        timeLock.withdraw(lockId);

        assertEq(tokenA.balanceOf(alice), balanceBefore);
    }

    function testFuzz_MultipleLocks(uint8 numLocks) public {
        numLocks = uint8(bound(numLocks, 1, 50));
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.startPrank(alice);
        for (uint256 i = 0; i < numLocks; i++) {
            uint256 lockId = timeLock.deposit(address(tokenA), 1e18, unlockTime);
            assertEq(lockId, i);
        }
        vm.stopPrank();

        assertEq(timeLock.getLockCount(alice), numLocks);

        (uint256[] memory lockIds,) = timeLock.getActiveLocks(alice);
        assertEq(lockIds.length, numLocks);
    }

    function testFuzz_ExtendLock(uint256 initialDuration, uint256 extension) public {
        initialDuration = bound(initialDuration, 1 hours, 180 days);
        extension = bound(extension, 1, 180 days);

        uint256 unlockTime = block.timestamp + initialDuration;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        uint256 newUnlockTime = unlockTime + extension;
        // Must respect max duration from current time
        if (newUnlockTime <= block.timestamp + 365 days) {
            vm.prank(alice);
            timeLock.extendLock(lockId, newUnlockTime);

            (, , uint256 storedUnlockTime,) = timeLock.getLock(alice, lockId);
            assertEq(storedUnlockTime, newUnlockTime);
        }
    }

    // ============ SafeERC20 Tests ============

    function test_FailsOnBadToken() public {
        MockBadToken badToken = new MockBadToken();
        badToken.mint(alice, AMOUNT);

        vm.prank(alice);
        badToken.approve(address(timeLock), AMOUNT);

        vm.prank(alice);
        vm.expectRevert();
        timeLock.deposit(address(badToken), AMOUNT, block.timestamp + LOCK_DURATION);
    }

    // ============ Storage Mapping Tests ============

    function test_DirectMappingAccess() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        // Access via public mapping
        (address token, uint256 amount, uint256 time) = timeLock.locks(alice, lockId);

        assertEq(token, address(tokenA));
        assertEq(amount, AMOUNT);
        assertEq(time, unlockTime);
    }

    function test_UserLockCountMapping() public {
        assertEq(timeLock.userLockCount(alice), 0);

        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + LOCK_DURATION);

        assertEq(timeLock.userLockCount(alice), 1);
    }
}

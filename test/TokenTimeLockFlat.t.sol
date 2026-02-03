// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/TokenTimeLockFlat.sol";

/// @notice Simple mock ERC20 for testing (standalone, no OZ import)
contract MockERC20 is IERC20 {
    string public name;
    string public symbol;
    uint8 public decimals = 18;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory _name, string memory _symbol) {
        name = _name;
        symbol = _symbol;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
        emit Transfer(address(0), to, amount);
    }

    function transfer(address to, uint256 value) external returns (bool) {
        balanceOf[msg.sender] -= value;
        balanceOf[to] += value;
        emit Transfer(msg.sender, to, value);
        return true;
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        allowance[from][msg.sender] -= value;
        balanceOf[from] -= value;
        balanceOf[to] += value;
        emit Transfer(from, to, value);
        return true;
    }
}

/// @notice Mock token that returns false on transfer
contract MockBadToken is IERC20 {
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        return true;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }
}

contract TokenTimeLockFlatTest is Test {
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

        tokenA.mint(alice, AMOUNT * 10);
        tokenA.mint(bob, AMOUNT * 10);
        tokenB.mint(alice, AMOUNT * 10);
        tokenB.mint(bob, AMOUNT * 10);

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

        (address token, uint256 amount, uint256 storedUnlockTime, bool isUnlocked) =
            timeLock.getLock(alice, lockId);

        assertEq(token, address(tokenA));
        assertEq(amount, AMOUNT);
        assertEq(storedUnlockTime, unlockTime);
        assertFalse(isUnlocked);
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
        assertEq(tokenA.balanceOf(address(timeLock)), AMOUNT * 3);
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
        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + 1 hours);
        (, uint256 amount,,) = timeLock.getLock(alice, lockId);
        assertEq(amount, AMOUNT);
    }

    function test_Deposit_ExactlyMaxDuration() public {
        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, block.timestamp + 365 days);
        (, uint256 amount,,) = timeLock.getLock(alice, lockId);
        assertEq(amount, AMOUNT);
    }

    // ============ Withdraw Tests ============

    function test_Withdraw_Success() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.warp(unlockTime);

        uint256 balanceBefore = tokenA.balanceOf(alice);

        vm.prank(alice);
        timeLock.withdraw(lockId);

        assertEq(tokenA.balanceOf(alice), balanceBefore + AMOUNT);
        assertEq(tokenA.balanceOf(address(timeLock)), 0);
    }

    function test_Withdraw_RevertBeforeUnlock() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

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

        vm.prank(alice);
        vm.expectRevert("No lock found");
        timeLock.withdraw(lockId);
    }

    function test_Withdraw_CannotWithdrawOtherUsersLock() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.warp(unlockTime);

        vm.prank(bob);
        vm.expectRevert("No lock found");
        timeLock.withdraw(lockId);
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

    function test_ExtendLock_RevertCannotShorten() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.prank(alice);
        vm.expectRevert("Can only extend, not shorten");
        timeLock.extendLock(lockId, unlockTime - 1 days);
    }

    function test_ExtendLock_RevertTooLong() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.prank(alice);
        uint256 lockId = timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        vm.prank(alice);
        vm.expectRevert("Extension too long (max 365 days from now)");
        timeLock.extendLock(lockId, block.timestamp + 366 days);
    }

    // ============ Rescue Tests ============

    function test_Rescue_Success() public {
        tokenA.mint(address(timeLock), AMOUNT);

        assertEq(timeLock.rescuable(address(tokenA)), AMOUNT);

        timeLock.rescue(address(tokenA), alice);

        assertEq(tokenA.balanceOf(alice), AMOUNT * 10 + AMOUNT);
        assertEq(timeLock.rescuable(address(tokenA)), 0);
    }

    function test_Rescue_OnlyExcess() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;
        vm.prank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, unlockTime);

        tokenA.mint(address(timeLock), AMOUNT / 2);

        assertEq(timeLock.rescuable(address(tokenA)), AMOUNT / 2);

        timeLock.rescue(address(tokenA), bob);

        assertEq(tokenA.balanceOf(bob), AMOUNT * 10 + AMOUNT / 2);
        assertEq(tokenA.balanceOf(address(timeLock)), AMOUNT);
    }

    function test_Rescue_RevertNoExcess() public {
        vm.expectRevert("No excess tokens to rescue");
        timeLock.rescue(address(tokenA), alice);
    }

    // ============ View Functions ============

    function test_GetActiveLocks() public {
        uint256 unlockTime = block.timestamp + LOCK_DURATION;

        vm.startPrank(alice);
        timeLock.deposit(address(tokenA), AMOUNT, unlockTime);
        timeLock.deposit(address(tokenB), AMOUNT * 2, unlockTime);
        vm.stopPrank();

        (uint256[] memory lockIds, TokenTimeLock.Lock[] memory lockData) =
            timeLock.getActiveLocks(alice);

        assertEq(lockIds.length, 2);
        assertEq(lockData[0].amount, AMOUNT);
        assertEq(lockData[1].amount, AMOUNT * 2);
    }

    function test_Constants() public view {
        assertEq(timeLock.MAX_LOCK_DURATION(), 365 days);
        assertEq(timeLock.MIN_LOCK_DURATION(), 1 hours);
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

    // ============ Fuzz Tests ============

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
}

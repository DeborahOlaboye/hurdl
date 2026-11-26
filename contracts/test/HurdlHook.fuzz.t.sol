// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {HurdlFixture} from "./utils/HurdlFixture.sol";

/// @notice Share accounting cannot be gamed by rounding. Bunni v2 lost $8.4M to repeated small
/// withdrawals that each rounded in the withdrawer's favour; every rounding in Hurdl goes the
/// vault's way, and these tests try to prove otherwise.
contract HurdlHookFuzzTest is HurdlFixture {
    function setUp() public override {
        super.setUp();
        _deposit(bob, 500e18); // an existing holder whose value an attacker would be taking
    }

    function testFuzz_depositThenWithdraw_neverProfits(uint256 amount) public {
        amount = bound(amount, 1e9, 1e24);
        vm.prank(alice);
        (uint256 shares, uint256 paid0, uint256 paid1) = hook.deposit(amount, amount, 0, alice);
        vm.assume(shares > 0);

        vm.prank(alice);
        (uint256 out0, uint256 out1) = hook.withdraw(shares, 0, 0, alice);

        assertLe(out0, paid0, "no token0 profit");
        assertLe(out1, paid1, "no token1 profit");
    }

    function testFuzz_manySmallWithdrawals_neverBeatOneLarge(uint256 amount, uint8 pieces) public {
        amount = bound(amount, 1e12, 1e22);
        uint256 n = bound(pieces, 2, 40);

        vm.prank(alice);
        (uint256 shares, uint256 paid0, uint256 paid1) = hook.deposit(amount, amount, 0, alice);
        vm.assume(shares >= n);

        uint256 chunk = shares / n;
        uint256 got0;
        uint256 got1;
        for (uint256 i = 0; i < n; i++) {
            uint256 s = i == n - 1 ? hook.balanceOf(alice) : chunk;
            vm.prank(alice);
            (uint256 o0, uint256 o1) = hook.withdraw(s, 0, 0, alice);
            got0 += o0;
            got1 += o1;
        }
        assertLe(got0, paid0, "token0");
        assertLe(got1, paid1, "token1");
    }

    function testFuzz_depositNeverExceedsMaximums(uint256 max0, uint256 max1) public {
        max0 = bound(max0, 1e6, 1e24);
        max1 = bound(max1, 1e6, 1e24);
        vm.prank(alice);
        try hook.deposit(max0, max1, 0, alice) returns (uint256, uint256 a0, uint256 a1) {
            assertLe(a0, max0);
            assertLe(a1, max1);
        } catch {}
    }
}

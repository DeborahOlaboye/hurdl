// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

import {AllowlistGate} from "../../src/gates/AllowlistGate.sol";
import {TokenHolderGate} from "../../src/gates/TokenHolderGate.sol";

/// A membership pass: only balanceOf matters to the gate, as with any ERC-721.
contract MockPass {
    mapping(address => uint256) public balanceOf;

    function mint(address to) external {
        balanceOf[to]++;
    }
}

contract AllowlistGateTest is Test {
    event AllowlistUpdated(address indexed account, bool allowed);

    AllowlistGate gate;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        gate = new AllowlistGate(address(this));
    }

    function _list(address a, address b) internal pure returns (address[] memory accounts) {
        accounts = new address[](2);
        accounts[0] = a;
        accounts[1] = b;
    }

    function test_nobodyIsAllowedByDefault() public view {
        assertFalse(gate.isAllowed(alice));
    }

    function test_ownerAddsAndRemovesInBatches() public {
        vm.expectEmit(true, false, false, true);
        emit AllowlistUpdated(alice, true);
        vm.expectEmit(true, false, false, true);
        emit AllowlistUpdated(bob, true);
        gate.setAllowed(_list(alice, bob), true);
        assertTrue(gate.isAllowed(alice));
        assertTrue(gate.isAllowed(bob));

        address[] memory one = new address[](1);
        one[0] = bob;
        gate.setAllowed(one, false);
        assertTrue(gate.isAllowed(alice));
        assertFalse(gate.isAllowed(bob));
    }

    function test_onlyOwnerCanEditTheList() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        gate.setAllowed(_list(alice, bob), true);
    }

    function test_ownershipMovesOnlyWhenAccepted() public {
        gate.transferOwnership(alice);
        assertEq(gate.owner(), address(this), "pending until accepted");
        vm.prank(alice);
        gate.acceptOwnership();
        assertEq(gate.owner(), alice);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        gate.setAllowed(_list(alice, bob), true);
    }
}

contract TokenHolderGateTest is Test {
    MockERC20 token;
    address alice = address(0xA11CE);

    function setUp() public {
        token = new MockERC20("Gate Token", "GATE", 18);
    }

    function test_erc20HolderNeedsTheMinimumBalance() public {
        TokenHolderGate gate = new TokenHolderGate(address(token), 100e18);
        assertEq(gate.minBalance(), 100e18);
        assertEq(address(gate.token()), address(token));

        token.mint(alice, 100e18 - 1);
        assertFalse(gate.isAllowed(alice), "one wei short");
        token.mint(alice, 1);
        assertTrue(gate.isAllowed(alice), "exactly the minimum");
    }

    function test_zeroMinimumMeansHoldingAnyAmount() public {
        TokenHolderGate gate = new TokenHolderGate(address(token), 0);
        assertEq(gate.minBalance(), 1, "a zero minimum would admit everyone");
        assertFalse(gate.isAllowed(alice));
        token.mint(alice, 1);
        assertTrue(gate.isAllowed(alice));
    }

    function test_nftPassHolderIsAdmitted() public {
        MockPass pass = new MockPass();
        TokenHolderGate gate = new TokenHolderGate(address(pass), 1);
        assertFalse(gate.isAllowed(alice));
        pass.mint(alice);
        assertTrue(gate.isAllowed(alice));
    }

    function test_sellingTheTokenRemovesAccess() public {
        TokenHolderGate gate = new TokenHolderGate(address(token), 10e18);
        token.mint(alice, 10e18);
        assertTrue(gate.isAllowed(alice));
        vm.prank(alice);
        token.transfer(address(0xBEEF), 1);
        assertFalse(gate.isAllowed(alice));
    }
}

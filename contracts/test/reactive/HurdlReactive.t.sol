// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, Vm} from "forge-std/Test.sol";
import {IReactive} from "@reactive/src/interfaces/IReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";

import {HurdlReactive} from "../../src/reactive/HurdlReactive.sol";
import {HurdlCallback} from "../../src/reactive/HurdlCallback.sol";
import {IHurdlHook} from "../../src/interfaces/IHurdlHook.sol";

/// @dev Stands in for Reactive Network's system contract at 0x8888…8888.
contract MockSystem {
    struct Sub {
        uint256 chainId;
        address target;
        uint256 topic0;
        uint256 topic1;
    }

    Sub[] public subs;
    Sub[] public unsubs;
    ISystemContract.CallbackConfiguration_V_1_0[] internal _callbacks;

    receive() external payable {}

    function debt(address) external pure returns (uint256) {
        return 0;
    }

    function subscribe(uint256 chainId, address target, uint256 topic0, uint256 topic1, uint256, uint256) external {
        subs.push(Sub(chainId, target, topic0, topic1));
    }

    function unsubscribe(uint256 chainId, address target, uint256 topic0, uint256 topic1, uint256, uint256) external {
        unsubs.push(Sub(chainId, target, topic0, topic1));
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory config) external {
        _callbacks.push(config);
    }

    function subCount() external view returns (uint256) {
        return subs.length;
    }

    function callbackCount() external view returns (uint256) {
        return _callbacks.length;
    }

    function callbackAt(uint256 i) external view returns (ISystemContract.CallbackConfiguration_V_1_0 memory) {
        return _callbacks[i];
    }
}

contract MockHook is IHurdlHook {
    uint256 public checkpoints;
    uint256 public deRisks;
    uint256 public deviation;
    bool public refOk = true;
    bool public fail;

    function setDeviation(uint256 d) external {
        deviation = d;
    }

    function setRefOk(bool ok) external {
        refOk = ok;
    }

    function setFail(bool f) external {
        fail = f;
    }

    function checkpoint() external returns (bool) {
        require(!fail, "hook rejects");
        checkpoints++;
        return refOk;
    }

    function deRisk() external {
        require(!fail, "hook rejects");
        deRisks++;
    }

    function spotTwapDeviation() external view returns (bool, uint256) {
        return (refOk, deviation);
    }
}

contract HurdlReactiveTest is Test {
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address constant CRON_SOURCE = 0x0000000000000000000000000000000000fffFfF;
    uint256 constant CRON1000 = 0xe20b31294d84c3661ddc8f423abb9c70310d0cf172aa2714ead78029b325e3f4;
    uint256 constant ORIGIN = 1301;
    address constant POOL_MANAGER = 0x00B036B58a818B1BC34d502D3fE730Db729e62AC;
    bytes32 constant POOL_ID = keccak256("pool");
    address constant CALLBACK = address(0xCA11);

    MockSystem system;
    HurdlReactive rc;

    function setUp() public {
        vm.etch(SYSTEM, address(new MockSystem()).code);
        system = MockSystem(payable(SYSTEM));
        rc = new HurdlReactive(ORIGIN, POOL_MANAGER, CRON1000, 300, 100, 50);
    }

    function test_swapTopicMatchesPoolManagerEvent() public view {
        assertEq(bytes32(rc.SWAP_TOPIC()), IPoolManager.Swap.selector);
    }

    function test_subscribesToCronOnDeploy_andSwapsOnConfigure() public {
        assertEq(system.subCount(), 1);
        (uint256 chainId, address target, uint256 topic0,) = system.subs(0);
        assertEq(chainId, block.chainid);
        assertEq(target, CRON_SOURCE);
        assertEq(topic0, CRON1000);

        rc.configure(CALLBACK, POOL_ID, 0);
        assertEq(system.subCount(), 2);
        uint256 topic1;
        (chainId, target, topic0, topic1) = system.subs(1);
        assertEq(chainId, ORIGIN);
        assertEq(target, POOL_MANAGER);
        assertEq(topic0, rc.SWAP_TOPIC());
        assertEq(bytes32(topic1), POOL_ID);
    }

    function test_configure_onlyOwnerAndOnce() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(HurdlReactive.OnlyOwner.selector);
        rc.configure(CALLBACK, POOL_ID, 0);

        rc.configure(CALLBACK, POOL_ID, 0);
        vm.expectRevert(HurdlReactive.AlreadyConfigured.selector);
        rc.configure(CALLBACK, POOL_ID, 0);
    }

    function test_react_onlySystem() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        vm.expectRevert();
        rc.react(_cron(1));
    }

    function test_cronRequestsCheckpointCallback() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        vm.prank(SYSTEM);
        rc.react(_cron(42));

        assertEq(system.callbackCount(), 1);
        ISystemContract.CallbackConfiguration_V_1_0 memory c = system.callbackAt(0);
        assertEq(c.chainId, ORIGIN);
        assertEq(c.recipient, CALLBACK);
        assertEq(c.payload, abi.encodeWithSignature("checkpoint(address)", address(0)));
    }

    function test_smallMovesDoNotTrigger() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        _swapAt(0, 1000);
        _swapAt(150, 1010);
        _swapAt(-120, 1020);
        assertEq(system.callbackCount(), 0);
    }

    function test_sharpMoveRequestsDeRisk_thenCoolsDown() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        _swapAt(0, 1000);
        _swapAt(-350, 1030); // 350 ticks in 30 blocks
        assertEq(system.callbackCount(), 1);
        assertEq(
            system.callbackAt(0).payload,
            abi.encodeWithSignature("deRisk(address,int24,int24,uint256)", address(0), int24(0), int24(-350), uint256(350))
        );

        _swapAt(100, 1040); // another big move, inside the cooldown
        assertEq(system.callbackCount(), 1);

        _swapAt(500, 1090); // past the cooldown
        assertEq(system.callbackCount(), 2);
    }

    /// Seen on testnet with the first version: after a quiet spell, the crash itself became the
    /// baseline and nothing fired.
    function test_singleSwapCrashAfterQuietSpellTriggers() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        _swapAt(10, 1000);
        _swapAt(-400, 50_000);
        assertEq(system.callbackCount(), 1);
    }

    function test_veryFirstSwapIsMeasuredAgainstTheStartTick() public {
        rc.configure(CALLBACK, POOL_ID, 80_040);
        _swapAt(79_640, 5);
        assertEq(system.callbackCount(), 1);
    }

    function test_moveSplitAcrossAWindowBoundaryTriggers() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        _swapAt(-160, 1095);
        assertEq(system.callbackCount(), 0);
        _swapAt(-320, 1105);
        assertEq(system.callbackCount(), 1);
    }

    function test_slowDriftDoesNotTrigger() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        int24 tick = 0;
        for (uint256 b = 1000; b < 3000; b += 50) {
            tick -= 40; // 80 ticks per window, far past the threshold in total
            _swapAt(tick, b);
        }
        assertEq(system.callbackCount(), 0);
    }

    /// Dust swaps cannot push the earlier price out of memory.
    function test_spamCannotHideAMove() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        for (uint256 i = 0; i < 200; i++) {
            _swapAt(int24(int256(i % 2)), 1000 + i / 4);
        }
        _swapAt(-350, 1060);
        assertEq(system.callbackCount(), 1);
    }

    /// However swaps are spaced, a one-swap move of at least the threshold always fires.
    function testFuzz_oneSwapMoveAlwaysTriggers(uint32 gap, int24 start, uint16 size, bool up) public {
        start = int24(bound(int256(start), -500_000, 500_000));
        int24 d = int24(int256(bound(uint256(size), 300, 20_000)));
        rc.configure(CALLBACK, POOL_ID, start);
        _swapAt(start, 1000);
        _swapAt(up ? start + d : start - d, 1000 + uint256(gap));
        assertEq(system.callbackCount(), 1);
    }

    function test_setCron_swapsSubscription() public {
        uint256 cron10000 = 0xd214e1d84db704ed42d37f538ea9bf71e44ba28bc1cc088b2f5deca654677a56;
        vm.prank(address(0xBAD));
        vm.expectRevert(HurdlReactive.OnlyOwner.selector);
        rc.setCron(cron10000);

        rc.configure(CALLBACK, POOL_ID, 0);
        rc.setCron(cron10000);
        (,, uint256 dropped,) = system.unsubs(0);
        assertEq(dropped, CRON1000);
        vm.prank(SYSTEM);
        rc.react(_cron(1)); // the old cadence is ignored now
        assertEq(system.callbackCount(), 0);
        assertEq(rc.cronTopic(), cron10000);
    }

    function test_withdraw_onlyOwner() public {
        address owner = makeAddr("owner");
        vm.prank(owner);
        HurdlReactive r = new HurdlReactive(ORIGIN, POOL_MANAGER, CRON1000, 300, 100, 50);
        vm.deal(address(r), 2 ether);
        vm.prank(address(0xBAD));
        vm.expectRevert(HurdlReactive.OnlyOwner.selector);
        r.withdraw(1 ether);
        vm.prank(owner);
        r.withdraw(1.5 ether);
        assertEq(owner.balance, 1.5 ether);
    }

    function test_ignoresOtherPools() public {
        rc.configure(CALLBACK, POOL_ID, 0);
        _swapAtPool(keccak256("other"), 0, 1000);
        _swapAtPool(keccak256("other"), 5000, 1001);
        assertEq(system.callbackCount(), 0);
    }

    // -------------------------------------------------------------- helpers

    function _cron(uint256 n) internal pure returns (IReactive.LogRecord memory r) {
        r.chainId = 5318007;
        r.contractAddress = CRON_SOURCE;
        r.topic0 = CRON1000;
        r.data = abi.encode(n);
        r.opCode = 1;
    }

    function _swapAt(int24 tick, uint256 blockNumber) internal {
        _swapAtPool(POOL_ID, tick, blockNumber);
    }

    function _swapAtPool(bytes32 id, int24 tick, uint256 blockNumber) internal {
        IReactive.LogRecord memory r;
        r.chainId = ORIGIN;
        r.contractAddress = POOL_MANAGER;
        r.topic0 = rc.SWAP_TOPIC();
        r.topic1 = uint256(id);
        r.topic2 = uint256(uint160(address(0x5)));
        r.data = abi.encode(int128(-1e18), int128(1e18), uint160(1 << 96), uint128(1e21), tick, uint24(3000));
        r.blockNumber = blockNumber;
        r.opCode = 3;
        vm.prank(SYSTEM);
        rc.react(r);
    }
}

contract HurdlCallbackTest is Test {
    address constant PROXY = address(0x775c9B990ADe401060B78D0e98684eEf8d2466C1);
    address constant REACTIVE = address(0xEAC7);

    MockHook hook;
    HurdlCallback cb;

    function setUp() public {
        hook = new MockHook();
        cb = new HurdlCallback(IPayable(payable(PROXY)), REACTIVE, hook, 100);
    }

    function test_checkpoint_relaysFromProxyAndReactiveOnly() public {
        vm.prank(PROXY);
        cb.checkpoint(REACTIVE);
        assertEq(hook.checkpoints(), 1);

        vm.prank(address(0xBAD));
        vm.expectRevert();
        cb.checkpoint(REACTIVE);

        vm.prank(PROXY);
        vm.expectRevert();
        cb.checkpoint(address(0xBAD));
    }

    function test_deRisk_skippedWhenOnchainDeviationIsSmall() public {
        hook.setDeviation(40);
        vm.prank(PROXY);
        cb.deRisk(REACTIVE, 0, -350, 350);
        assertEq(hook.deRisks(), 0, "signal stale by the time it landed");
    }

    function test_deRisk_relayedWhenMoveIsConfirmed() public {
        hook.setDeviation(250);
        vm.prank(PROXY);
        cb.deRisk(REACTIVE, 0, -350, 350);
        assertEq(hook.deRisks(), 1);
    }

    function test_relayRevertsInsteadOfSilentlyFailingWhenStarvedOfGas() public {
        hook.setDeviation(250);
        vm.prank(PROXY);
        (bool ok,) = address(cb).call{gas: 200_000}(
            abi.encodeCall(HurdlCallback.deRisk, (REACTIVE, int24(0), int24(-350), uint256(350)))
        );
        assertFalse(ok, "a starved relay must revert, not report success");
        assertEq(hook.deRisks(), 0);
    }

    function test_ownerFallback() public {
        cb.ownerDeRisk();
        assertEq(hook.deRisks(), 1);
        vm.prank(address(0xBAD));
        vm.expectRevert(HurdlCallback.OnlyOwner.selector);
        cb.ownerDeRisk();
    }

    function test_checkpoint_reportsWhetherTheReferenceWasReady() public {
        hook.setRefOk(false);
        vm.expectEmit(false, false, false, true);
        emit HurdlCallback.CheckpointRelayed(false);
        vm.prank(PROXY);
        cb.checkpoint(REACTIVE);
        assertEq(hook.checkpoints(), 1);
    }

    function test_checkpoint_hookRejectionIsCaughtSoItCostsGasOnce() public {
        hook.setFail(true);
        vm.expectEmit(false, false, false, false);
        emit HurdlCallback.CheckpointFailed();
        vm.prank(PROXY);
        cb.checkpoint(REACTIVE);
        assertEq(hook.checkpoints(), 0);
    }

    function test_checkpoint_revertsWhenStarvedOfGas() public {
        vm.prank(PROXY);
        (bool ok,) = address(cb).call{gas: 150_000}(abi.encodeCall(HurdlCallback.checkpoint, (REACTIVE)));
        assertFalse(ok, "a starved checkpoint must revert, not report success");
        assertEq(hook.checkpoints(), 0);
    }

    function test_deRisk_skippedWhenReferenceIsNotReady() public {
        hook.setDeviation(250);
        hook.setRefOk(false);
        vm.expectEmit(false, false, false, true);
        emit HurdlCallback.DeRiskSkipped(0, -350, 350, 250);
        vm.prank(PROXY);
        cb.deRisk(REACTIVE, 0, -350, 350);
        assertEq(hook.deRisks(), 0);
    }

    function test_deRisk_hookRejectionIsCaught() public {
        hook.setDeviation(250);
        hook.setFail(true);
        vm.expectEmit(false, false, false, false);
        emit HurdlCallback.DeRiskFailed();
        vm.prank(PROXY);
        cb.deRisk(REACTIVE, 0, -350, 350);
        assertEq(hook.deRisks(), 0);
    }

    function test_deRisk_onlyFromProxyAndReactive() public {
        hook.setDeviation(250);
        vm.prank(address(0xBAD));
        vm.expectRevert();
        cb.deRisk(REACTIVE, 0, -350, 350);
        vm.prank(PROXY);
        vm.expectRevert();
        cb.deRisk(address(0xBAD), 0, -350, 350);
        assertEq(hook.deRisks(), 0);
    }

    function test_setMinDeviation_ownerOnlyAndApplied() public {
        hook.setDeviation(150);
        vm.prank(address(0xBAD));
        vm.expectRevert(HurdlCallback.OnlyOwner.selector);
        cb.setMinDeviation(200);

        vm.expectEmit(false, false, false, true);
        emit HurdlCallback.MinDeviationUpdated(200);
        cb.setMinDeviation(200);
        assertEq(cb.minDeviationTicks(), 200);

        vm.prank(PROXY);
        cb.deRisk(REACTIVE, 0, -350, 350);
        assertEq(hook.deRisks(), 0, "150 ticks is now below the bar");
    }
}

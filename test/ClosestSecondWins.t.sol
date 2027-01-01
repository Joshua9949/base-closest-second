// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ClosestSecondWins} from "../src/ClosestSecondWins.sol";

interface Vm {
    function prank(address) external;
    function deal(address, uint256) external;
    function warp(uint256) external;
    function expectRevert(bytes4) external;
}

contract MockBaseTime {
    uint256 public ms;
    function setMs(uint256 v) external { ms = v; }
    function timestampMs() external view returns (uint256) { return ms == 0 ? block.timestamp * 1000 : ms; }
    function timestampMillisPart() external view returns (uint16) { return uint16((ms == 0 ? 0 : ms) % 1000); }
}

contract Rejecter {
    ClosestSecondWins game;
    constructor(address g) { game = ClosestSecondWins(g); }
    function join(uint256 id, bytes32 c) external payable { game.join{value: msg.value}(id, c); }
    receive() external payable { revert("no eth"); }
}

contract ClosestSecondWinsTest {
    MockBaseTime mock;
    Vm constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    ClosestSecondWins game;
    address creator = address(0xC0FFEE);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address carol = address(0xCA401);

    bytes32 secretSalt = bytes32(uint256(111));
    bytes32 saltA = bytes32(uint256(222));
    bytes32 saltB = bytes32(uint256(333));
    bytes32 saltC = bytes32(uint256(444));

    function setUp() public {
        mock = new MockBaseTime();
        game = new ClosestSecondWins(address(mock));
        vm.deal(creator, 10 ether);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(carol, 10 ether);
    }

    function assertEq(uint256 a, uint256 b, string memory m) internal pure {
        require(a == b, m);
    }

    function assertTrue(bool c, string memory m) internal pure {
        require(c, m);
    }

    function _create(uint32 target, uint256 maxPlayers) internal returns (uint256 id) {
        bytes32 sc = game.computeSecretCommitment(game.nextRoundId(), 0, target, secretSalt);
        vm.prank(creator);
        id = game.createRound(sc, maxPlayers, 1 hours, 1 hours);
    }

    function _join(uint256 id, address who, uint256 idx, uint32 guess, uint256 bid, bytes32 salt) internal {
        bytes32 c = game.computeCommitment(id, 0, idx, guess, bid, salt);
        vm.prank(who);
        game.join{value: bid}(id, c);
    }

    function testDuelWin() public {
        uint256 id = _create(43_200_000, 2); // target 12:00:00
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA); // 10s off
        _join(id, bob, 1, 43_260_000, 0.02 ether, saltB); // 60s off; auto-closes at 2
        vm.prank(creator);
        game.revealSecret(id, 43_200_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 43_190_000, saltA);
        vm.prank(bob);
        game.revealGuess(id, 43_260_000, saltB);
        uint256 before = alice.balance;
        game.settle(id);
        assertEq(alice.balance - before, 0.03 ether, "winner takes pot");
        (,,,,,,,, address winner) = game.getRound(id);
        assertTrue(winner == alice, "alice wins duel");
    }

    function testOpenWin() public {
        uint256 id = _create(10_000_000, 5);
        _join(id, alice, 0, 9_000_000, 0.01 ether, saltA);
        _join(id, bob, 1, 10_005_000, 0.05 ether, saltB); // closest
        _join(id, carol, 2, 11_000_000, 0.01 ether, saltC);
        vm.prank(creator);
        game.closeJoin(id);
        vm.prank(creator);
        game.revealSecret(id, 10_000_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 9_000_000, saltA);
        vm.prank(bob);
        game.revealGuess(id, 10_005_000, saltB);
        vm.prank(carol);
        game.revealGuess(id, 11_000_000, saltC);
        uint256 before = bob.balance;
        game.settle(id);
        assertEq(bob.balance - before, 0.07 ether, "open pot to bob");
    }

    function testTieThenTieBreaker() public {
        uint256 id = _create(43_200_000, 3);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA); // 10 off
        _join(id, bob, 1, 43_210_000, 0.01 ether, saltB); // 10 off -> tie
        _join(id, carol, 2, 40_000_000, 0.01 ether, saltC); // fills round, auto-closes
        vm.prank(creator);
        game.revealSecret(id, 43_200_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 43_190_000, saltA);
        vm.prank(bob);
        game.revealGuess(id, 43_210_000, saltB);
        vm.prank(carol);
        game.revealGuess(id, 40_000_000, saltC);
        game.settle(id);
        (, ClosestSecondWins.Phase phase, uint256 leg, uint256 pot,,,,,) = game.getRound(id);
        assertTrue(phase == ClosestSecondWins.Phase.TiePending, "tie pending");
        assertEq(pot, 0.03 ether, "pot locked for tie-breaker");

        // Tie-breaker leg: new secret, tied players only, no new bid.
        bytes32 sc2 = game.computeSecretCommitment(id, leg + 1, 50_000_000, secretSalt);
        vm.prank(creator);
        game.startTieBreaker(id, sc2, 1 hours, 1 hours);
        bytes32 cA = game.computeCommitment(id, 1, 0, 49_999_000, 0.01 ether, saltA);
        vm.prank(alice);
        game.joinTieBreaker(id, cA);
        bytes32 cB = game.computeCommitment(id, 1, 1, 50_100_000, 0.01 ether, saltB);
        vm.prank(bob);
        game.joinTieBreaker(id, cB);
        // Carol is out; she cannot join the tie-breaker.
        vm.prank(carol);
        vm.expectRevert(ClosestSecondWins.NotAPlayer.selector);
        game.joinTieBreaker(id, cA);

        vm.prank(creator);
        game.closeJoin(id);
        vm.prank(creator);
        game.revealSecret(id, 50_000_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 49_999_000, saltA);
        vm.prank(bob);
        game.revealGuess(id, 50_100_000, saltB);
        uint256 before = alice.balance;
        game.settle(id);
        assertEq(alice.balance - before, 0.03 ether, "tie-breaker winner takes same pot");
    }

    function testLowBidReverts() public {
        uint256 id = _create(43_200_000, 2);
        bytes32 c = game.computeCommitment(id, 0, 0, 43_200_000, 0.001 ether, saltA);
        vm.prank(alice);
        vm.expectRevert(ClosestSecondWins.BidTooSmall.selector);
        game.join{value: 0.001 ether}(id, c);
    }

    function testBadRevealReverts() public {
        uint256 id = _create(43_200_000, 2);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA);
        _join(id, bob, 1, 43_260_000, 0.01 ether, saltB);
        // Wrong secret
        vm.prank(creator);
        vm.expectRevert(ClosestSecondWins.BadReveal.selector);
        game.revealSecret(id, 43_201_000, secretSalt);
        // Wrong guess opening
        vm.prank(alice);
        vm.expectRevert(ClosestSecondWins.BadReveal.selector);
        game.revealGuess(id, 43_200_000, saltA);
    }

    function testTimeoutRefundSecretHidden() public {
        uint256 id = _create(43_200_000, 2);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA);
        _join(id, bob, 1, 43_260_000, 0.02 ether, saltB);
        vm.prank(alice);
        game.revealGuess(id, 43_190_000, saltA);
        // Creator never reveals the secret; after deadline anyone settles -> refund.
        vm.warp(block.timestamp + 2 hours);
        uint256 aBefore = alice.balance;
        uint256 bBefore = bob.balance;
        game.settle(id);
        assertEq(alice.balance - aBefore, 0.01 ether, "alice refunded");
        assertEq(bob.balance - bBefore, 0.02 ether, "bob refunded");
    }

    function testNonRevealerForfeits() public {
        uint256 id = _create(43_200_000, 2);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA);
        _join(id, bob, 1, 43_200_000, 0.01 ether, saltB); // exact, but never reveals
        vm.prank(creator);
        game.revealSecret(id, 43_200_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 43_190_000, saltA);
        vm.warp(block.timestamp + 2 hours);
        uint256 before = alice.balance;
        game.settle(id);
        assertEq(alice.balance - before, 0.02 ether, "sole revealer wins incl forfeit");
    }

    function testStalledTieRefunds() public {
        uint256 id = _create(43_200_000, 2);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA);
        _join(id, bob, 1, 43_210_000, 0.01 ether, saltB);
        vm.prank(creator);
        game.revealSecret(id, 43_200_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 43_190_000, saltA);
        vm.prank(bob);
        game.revealGuess(id, 43_210_000, saltB);
        game.settle(id); // tie
        vm.warp(block.timestamp + 2 days);
        uint256 aBefore = alice.balance;
        game.refundStalledTie(id);
        assertEq(alice.balance - aBefore, 0.01 ether, "stalled tie refunds");
    }

    function testNetworkInfoDenimClock() public {
        mock.setMs(1_700_000_000_600);
        (uint256 chainId,, uint256 timestamp, uint256 timestampMs, uint16 part) = game.networkInfo();
        assertEq(chainId, block.chainid, "chain id");
        assertEq(timestamp, block.timestamp, "seconds timestamp");
        assertEq(timestampMs, 1_700_000_000_600, "BaseTime ms");
        assertEq(part, 600, "millis part 600");
        assertEq(game.nowMs(), 1_700_000_000_600, "nowMs from predeploy mock");
    }

    function testMillisecondPrecisionWins() public {
        // Target 12:00:00.400. Alice 12:00:00.200 (200ms off),
        // Bob 12:00:01.000 (600ms off). Same second-ish, ms decides.
        uint256 id = _create(43_200_400, 2);
        _join(id, alice, 0, 43_200_200, 0.01 ether, saltA);
        _join(id, bob, 1, 43_201_000, 0.01 ether, saltB);
        vm.prank(creator);
        game.revealSecret(id, 43_200_400, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 43_200_200, saltA);
        vm.prank(bob);
        game.revealGuess(id, 43_201_000, saltB);
        game.settle(id);
        (,,,,,,,, address winner) = game.getRound(id);
        assertTrue(winner == alice, "200ms beats 600ms");
    }

    function testMsDeadlineEnforced() public {
        mock.setMs(1_700_000_000_000);
        bytes32 sc = game.computeSecretCommitment(game.nextRoundId(), 0, 43_200_000, secretSalt);
        vm.prank(creator);
        uint256 id = game.createRound(sc, 2, 60, 60); // 60s join window
        // 59.8s later (one Denim block before deadline): join still open.
        mock.setMs(1_700_000_059_800);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA);
        // 200ms past the deadline: joining is closed, ms-exact.
        mock.setMs(1_700_000_060_200);
        bytes32 c = game.computeCommitment(id, 0, 1, 43_260_000, 0.01 ether, saltB);
        vm.prank(bob);
        vm.expectRevert(ClosestSecondWins.TooLate.selector);
        game.join{value: 0.01 ether}(id, c);
    }

    function testGuessOutOfRangeMs() public {
        uint256 id = _create(43_200_000, 2);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA);
        _join(id, bob, 1, 43_260_000, 0.01 ether, saltB);
        vm.prank(alice);
        vm.expectRevert(ClosestSecondWins.GuessOutOfRange.selector);
        game.revealGuess(id, 86_400_000, saltA); // == MS_PER_DAY, invalid
    }

    function testCreatorCannotJoinOwnRound() public {
        uint256 id = _create(43_200_000, 2);
        bytes32 c = game.computeCommitment(id, 0, 0, 43_200_000, 0.01 ether, saltA);
        vm.prank(creator);
        vm.expectRevert(ClosestSecondWins.CreatorCannotJoin.selector);
        game.join{value: 0.01 ether}(id, c);
    }

    function testRejectingPlayerCannotBlockRefund() public {
        Rejecter rej = new Rejecter(address(game));
        uint256 id = _create(43_200_000, 2);
        bytes32 cR = game.computeCommitment(id, 0, 0, 43_190_000, 0.01 ether, saltA);
        rej.join{value: 0.01 ether}(id, cR);
        _join(id, alice, 1, 43_260_000, 0.01 ether, saltB);
        vm.warp(block.timestamp + 2 hours); // secret never revealed
        uint256 aBefore = alice.balance;
        game.settle(id); // must not revert on the rejecter
        assertEq(alice.balance - aBefore, 0.01 ether, "alice refunded despite rejecter");
        assertEq(game.pendingWithdrawals(address(rej)), 0.01 ether, "rejecter credited, not blocking");
    }

    function testStalledTieSplitsPotAmongTiedOnly() public {
        uint256 id = _create(43_200_000, 3);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA); // tied
        _join(id, bob, 1, 43_210_000, 0.01 ether, saltB); // tied
        _join(id, carol, 2, 40_000_000, 0.01 ether, saltC); // eliminated
        vm.prank(creator);
        game.revealSecret(id, 43_200_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 43_190_000, saltA);
        vm.prank(bob);
        game.revealGuess(id, 43_210_000, saltB);
        vm.prank(carol);
        game.revealGuess(id, 40_000_000, saltC);
        game.settle(id); // tie
        vm.warp(block.timestamp + 2 days);
        uint256 aBefore = alice.balance;
        uint256 bBefore = bob.balance;
        uint256 cBefore = carol.balance;
        game.refundStalledTie(id);
        assertEq(alice.balance - aBefore, 0.015 ether, "tied alice splits pot");
        assertEq(bob.balance - bBefore, 0.015 ether, "tied bob splits pot");
        assertEq(carol.balance - cBefore, 0, "eliminated carol not refunded");
    }

    function testStartTieBreakerAfterDeadlineReverts() public {
        uint256 id = _create(43_200_000, 2);
        _join(id, alice, 0, 43_190_000, 0.01 ether, saltA);
        _join(id, bob, 1, 43_210_000, 0.01 ether, saltB);
        vm.prank(creator);
        game.revealSecret(id, 43_200_000, secretSalt);
        vm.prank(alice);
        game.revealGuess(id, 43_190_000, saltA);
        vm.prank(bob);
        game.revealGuess(id, 43_210_000, saltB);
        game.settle(id); // tie
        vm.warp(block.timestamp + 2 days);
        bytes32 sc2 = game.computeSecretCommitment(id, 1, 50_000_000, secretSalt);
        vm.prank(creator);
        vm.expectRevert(ClosestSecondWins.TooLate.selector);
        game.startTieBreaker(id, sc2, 1 hours, 1 hours);
    }

    function testNowMsFallbackWithoutPredeploy() public {
        ClosestSecondWins bare = new ClosestSecondWins(address(0));
        assertEq(bare.nowMs(), block.timestamp * 1000, "fallback clock, no revert");
    }

    function testCommitmentMatchesGuestVector() public view {
        // Guest encoding: sha256(domain || round u64le || idx u32le ||
        // guess u32le || bid u64le || salt). Recompute manually here with
        // explicit little-endian bytes to pin the format.
        bytes memory pre = abi.encodePacked(
            "closest-second-wins/commitment/v1",
            bytes8(0x0700000000000000), // round 7 LE
            bytes4(0x02000000), // index 2 LE
            bytes4(0x90e10000), // guess 57744 = 0xe190 LE
            bytes8(0x0000c16ff2862300), // bid 0.01 ether = 10^16 wei LE
            saltA
        );
        // Independently computed (Python hashlib) for this exact preimage:
        bytes32 expected = 0x386d003a0528bfd3a41b323eb8ad8e07fe0fde0de2df8384a693981248ea05ac;
        require(sha256(pre) == expected, "manual preimage hash");
        require(game.computeCommitment(7, 0, 2, 57_744, 0.01 ether, saltA) == expected, "guest vector matches");
    }
}

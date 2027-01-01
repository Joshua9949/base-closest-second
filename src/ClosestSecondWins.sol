// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Closest Second Wins — Denim edition for Base
/// @notice Joshua's Closest Second Wins, rebuilt for Base after the Denim
///         upgrade (200ms canonical blocks, live mainnet 2026-11-05).
///         Players commit to a guessed time of day at millisecond
///         precision, the creator commits to the secret target, everyone
///         reveals, and the closest guess wins the whole pot. A tie sends
///         the tied players into a tie-breaker leg for the same pot with
///         no new bid. All phase deadlines run on the BaseTime
///         millisecond clock (predeploy 0x4200...0030), never on
///         block.number — Denim made block counts advance 10x faster in
///         wall-clock time, so block-count durations would be a bug.
///
/// Rules (Joshua's):
/// - Each player chooses their own bid, minimum 0.01 ETH.
/// - Duel = 2 players. Open = up to 20 players (creator sets the cap).
/// - Closest guess to the secret target second wins the whole pot.
/// - Tie = tied players face off again, same pot, new secret, no new bid.
///
/// Commitment encoding mirrors the OpenVM winner-proof guest
/// (github.com/Joshua9949/openvm-closest-second-proof) exactly for leg 0:
///   sha256("closest-second-wins/commitment/v1"
///          || round_id:u64le || player_index:u32le || guess:u32le
///          || bid_wei:u64le || salt:bytes32)
/// Tie-breaker legs use effective_round_id = round_id | (leg << 32) in the
/// same encoding, so a leg-0 commitment can never be replayed in a later leg
/// (the guest takes round_id as an arbitrary u64, so a leg's commitments are
/// still directly provable by the guest with that effective round id).
/// The creator's secret commitment is:
///   sha256("closest-second-wins/secret/v1"
///          || effective_round_id:u64le || target:u32le || salt:bytes32)
///
/// Liveness: if the secret is never revealed, or nobody reveals a guess,
/// anyone can trigger a full refund of every bid after the reveal deadline.
/// A player who does not reveal while others do forfeits their bid to the
/// pot (that is what makes revealing the dominant move). If a tie-breaker
/// leg is never started or fails, the tied players split the pot after
/// its deadline (eliminated players stay eliminated). The creator cannot
/// join their own round: they know the secret target.
interface IBaseTime {
    function timestampMs() external view returns (uint256);
    function timestampMillisPart() external view returns (uint16);
}

contract ClosestSecondWins {
    /// @notice BaseTime predeploy (Denim). Same address Base mainnet + Sepolia.
    address public constant BASE_TIME_PREDEPLOY = 0x4200000000000000000000000000000000000030;
    IBaseTime public immutable baseTime;

    constructor(address baseTime_) {
        baseTime = IBaseTime(baseTime_ == address(0) ? BASE_TIME_PREDEPLOY : baseTime_);
    }

    /// @notice Millisecond wall clock from BaseTime; falls back to
    ///         block.timestamp * 1000 where the predeploy is absent
    ///         (local tests without a mock, non-Base chains).
    function nowMs() public view returns (uint256) {
        // Low-level staticcall, not try/catch: an absent predeploy (no code
        // at the address) returns empty data and the ABI decode failure is
        // NOT caught by try/catch, which would brick every round off-Base.
        if (address(baseTime).code.length > 0) {
            (bool ok, bytes memory data) =
                address(baseTime).staticcall(abi.encodeWithSignature("timestampMs()"));
            if (ok && data.length >= 32) {
                uint256 ms = abi.decode(data, (uint256));
                if (ms != 0) return ms;
            }
        }
        return block.timestamp * 1000;
    }

    uint256 public constant MIN_BID = 0.01 ether;
    uint32 public constant MS_PER_DAY = 86_400_000; // guess/target are ms of day
    uint256 public constant MAX_PLAYERS = 20;

    enum Phase {
        Joining, // accepting bids + commitments (leg 0) or tie-breaker commitments
        Revealing, // join closed; secret + guesses reveal
        TiePending, // tied; waiting for creator to start the tie-breaker leg
        Settled, // winner paid
        Refunded // bids returned
    }

    struct Player {
        address addr;
        uint256 bid;
        bytes32 commitment;
        uint32 guess;
        bool revealed;
        bool active; // still in contention this leg
        bool joinedLeg; // submitted a commitment for the current leg
        uint256 revealedAtMs; // BaseTime ms when the guess was revealed
    }

    struct Round {
        address creator;
        bytes32 secretCommitment;
        uint32 target;
        bool secretRevealed;
        uint256 maxPlayers;
        uint256 pot;
        uint256 joinDeadline;
        uint256 revealDeadline;
        uint256 leg; // 0 = first leg, >0 = tie-breaker legs
        Phase phase;
        address winner;
        Player[] players;
    }

    uint256 public nextRoundId = 1;
    mapping(uint256 => Round) private _rounds;

    /// @notice Payouts that could not be pushed (receiver rejects ETH) are
    ///         credited here for pull-withdrawal, so one rejecting player
    ///         can never lock the whole pot or block everyone else's refund.
    mapping(address => uint256) public pendingWithdrawals;

    event RoundCreated(uint256 indexed roundId, address indexed creator, uint256 maxPlayers, uint256 joinDeadline);
    event PlayerJoined(uint256 indexed roundId, uint256 indexed playerIndex, address player, uint256 bid);
    event JoinClosed(uint256 indexed roundId, uint256 playerCount, uint256 pot, uint256 revealDeadline);
    event SecretRevealed(uint256 indexed roundId, uint256 leg, uint32 target);
    event GuessRevealed(uint256 indexed roundId, uint256 leg, uint256 indexed playerIndex, uint32 guess, uint256 revealedAtMs);
    event TieBreakerNeeded(uint256 indexed roundId, uint256 leg, uint256 tiedMask);
    event TieBreakerStarted(uint256 indexed roundId, uint256 leg, uint256 joinDeadline);
    event WinnerPaid(uint256 indexed roundId, address indexed winner, uint256 pot);
    event Refunded(uint256 indexed roundId, uint256 pot);
    event PayoutCredited(address indexed who, uint256 amount);
    event Withdrawn(address indexed who, uint256 amount);

    error BadPhase();
    error NotCreator();
    error BidTooSmall();
    error BidTooLarge();
    error RoundFull();
    error AlreadyJoined();
    error NotAPlayer();
    error GuessOutOfRange();
    error BadReveal();
    error TooEarly();
    error TooLate();
    error NotEnoughPlayers();
    error TransferFailed();
    error BadParams();
    error CreatorCannotJoin();

    // ------------------------------------------------------------------
    // Commitment helpers (mirror the OpenVM guest encoding)
    // ------------------------------------------------------------------

    function effectiveRoundId(uint256 roundId, uint256 leg) public pure returns (uint64) {
        return uint64(roundId) | (uint64(leg) << 32);
    }

    function computeCommitment(
        uint256 roundId,
        uint256 leg,
        uint256 playerIndex,
        uint32 guess,
        uint256 bid,
        bytes32 salt
    ) public pure returns (bytes32) {
        return sha256(
            abi.encodePacked(
                "closest-second-wins/commitment/v1",
                _le64(effectiveRoundId(roundId, leg)),
                _le32(uint32(playerIndex)),
                _le32(guess),
                _le64(uint64(bid)),
                salt
            )
        );
    }

    function computeSecretCommitment(uint256 roundId, uint256 leg, uint32 target, bytes32 salt)
        public
        pure
        returns (bytes32)
    {
        return sha256(
            abi.encodePacked(
                "closest-second-wins/secret/v1", _le64(effectiveRoundId(roundId, leg)), _le32(target), salt
            )
        );
    }

    function _le32(uint32 x) internal pure returns (bytes4) {
        return bytes4(
            (uint32(uint8(x)) << 24) | (uint32(uint8(x >> 8)) << 16) | (uint32(uint8(x >> 16)) << 8)
                | uint32(uint8(x >> 24))
        );
    }

    function _le64(uint64 x) internal pure returns (bytes8) {
        uint64 r;
        for (uint256 i = 0; i < 8; i++) {
            r = (r << 8) | uint8(x >> (8 * i));
        }
        return bytes8(r);
    }

    // ------------------------------------------------------------------
    // Round flow
    // ------------------------------------------------------------------

    /// @notice Create a round. Creator commits to the secret target second
    ///         before anyone joins, so the target cannot move afterwards.
    /// @param maxPlayers 2 for Duel, up to 20 for Open.
    function createRound(bytes32 secretCommitment, uint256 maxPlayers, uint256 joinDuration, uint256 revealDuration)
        external
        returns (uint256 roundId)
    {
        if (maxPlayers < 2 || maxPlayers > MAX_PLAYERS || joinDuration == 0 || revealDuration == 0) {
            revert BadParams();
        }
        roundId = nextRoundId++;
        Round storage r = _rounds[roundId];
        r.creator = msg.sender;
        r.secretCommitment = secretCommitment;
        r.maxPlayers = maxPlayers;
        r.joinDeadline = nowMs() + joinDuration * 1000;
        // revealDeadline is set when join closes; stash duration in it until then.
        r.revealDeadline = revealDuration; // seconds, converted at close
        r.phase = Phase.Joining;
        emit RoundCreated(roundId, msg.sender, maxPlayers, r.joinDeadline);
    }

    /// @notice Join leg 0 with your bid and guess commitment.
    /// @dev playerIndex is the join order; the commitment must bind that
    ///      index. Use `playerCount(roundId)` before joining and
    ///      `computeCommitment` to build it. If someone joins ahead of you
    ///      in the same block your index shifts and your reveal will fail —
    ///      on Base (200ms blocks) check the index in the
    ///      PlayerJoined event; a production version would bind the player
    ///      address instead. Documented honestly in the README.
    function join(uint256 roundId, bytes32 commitment) external payable {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.Joining || r.leg != 0) revert BadPhase();
        // The creator knows the secret target; letting them join with an
        // exact guess would win the pot by construction.
        if (msg.sender == r.creator) revert CreatorCannotJoin();
        if (nowMs() > r.joinDeadline) revert TooLate();
        if (msg.value < MIN_BID) revert BidTooSmall();
        if (msg.value > type(uint64).max) revert BidTooLarge();
        if (r.players.length >= r.maxPlayers) revert RoundFull();
        for (uint256 i = 0; i < r.players.length; i++) {
            if (r.players[i].addr == msg.sender) revert AlreadyJoined();
        }
        uint256 idx = r.players.length;
        r.players.push(
            Player({
                addr: msg.sender,
                bid: msg.value,
                commitment: commitment,
                guess: 0,
                revealed: false,
                active: true,
                joinedLeg: true,
                revealedAtMs: 0
            })
        );
        r.pot += msg.value;
        emit PlayerJoined(roundId, idx, msg.sender, msg.value);
        if (r.players.length == r.maxPlayers) _closeJoin(roundId, r);
    }

    /// @notice Close joining early (creator) or after the join deadline (anyone).
    function closeJoin(uint256 roundId) external {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.Joining) revert BadPhase();
        if (msg.sender != r.creator && nowMs() <= r.joinDeadline) revert TooEarly();
        _closeJoin(roundId, r);
    }

    function _closeJoin(uint256 roundId, Round storage r) internal {
        if (r.leg == 0 && r.players.length < 2) revert NotEnoughPlayers();
        // Tie-breaker legs may close with fewer joined than tied (a tied
        // player who never re-commits forfeits); settle() then pays the
        // sole revealer or refunds if nobody revealed. Never lock the pot.
        r.phase = Phase.Revealing;
        // Every leg stashes revealDuration (seconds) in revealDeadline
        // until join closes, so a late closeJoin still grants the full
        // reveal window instead of an already-expired deadline.
        r.revealDeadline = nowMs() + r.revealDeadline * 1000;
        emit JoinClosed(roundId, r.players.length, r.pot, r.revealDeadline);
    }

    function revealSecret(uint256 roundId, uint32 target, bytes32 salt) external {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.Revealing) revert BadPhase();
        if (msg.sender != r.creator) revert NotCreator();
        if (nowMs() > r.revealDeadline) revert TooLate();
        if (target >= MS_PER_DAY) revert GuessOutOfRange();
        if (computeSecretCommitment(roundId, r.leg, target, salt) != r.secretCommitment) revert BadReveal();
        r.target = target;
        r.secretRevealed = true;
        emit SecretRevealed(roundId, r.leg, target);
    }

    function revealGuess(uint256 roundId, uint32 guess, bytes32 salt) external {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.Revealing) revert BadPhase();
        if (nowMs() > r.revealDeadline) revert TooLate();
        if (guess >= MS_PER_DAY) revert GuessOutOfRange();
        uint256 idx = _playerIndex(r, msg.sender);
        Player storage p = r.players[idx];
        if (!p.active || !p.joinedLeg) revert NotAPlayer();
        if (computeCommitment(roundId, r.leg, idx, guess, p.bid, salt) != p.commitment) revert BadReveal();
        p.guess = guess;
        p.revealed = true;
        p.revealedAtMs = nowMs();
        emit GuessRevealed(roundId, r.leg, idx, guess, p.revealedAtMs);
    }

    /// @notice Settle after everyone active revealed + secret revealed, or
    ///         after the reveal deadline. Pays the unique closest revealer,
    ///         moves to TiePending on a tie, or refunds if the secret or
    ///         every guess stayed hidden.
    function settle(uint256 roundId) external {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.Revealing) revert BadPhase();
        bool allRevealed = r.secretRevealed;
        uint256 revealedCount = 0;
        for (uint256 i = 0; i < r.players.length; i++) {
            Player storage p = r.players[i];
            if (p.active && p.joinedLeg) {
                if (p.revealed) revealedCount++;
                else allRevealed = false;
            }
        }
        if (!allRevealed && nowMs() <= r.revealDeadline) revert TooEarly();

        if (!r.secretRevealed || revealedCount == 0) {
            _refund(roundId, r);
            return;
        }

        uint32 bestDist = type(uint32).max;
        uint256 bestMask = 0;
        uint256 bestCount = 0;
        for (uint256 i = 0; i < r.players.length; i++) {
            Player storage p = r.players[i];
            if (!p.active || !p.joinedLeg || !p.revealed) continue;
            uint32 dist = p.guess >= r.target ? p.guess - r.target : r.target - p.guess;
            if (dist < bestDist) {
                bestDist = dist;
                bestMask = 1 << i;
                bestCount = 1;
            } else if (dist == bestDist) {
                bestMask |= 1 << i;
                bestCount++;
            }
        }

        if (bestCount > 1) {
            for (uint256 i = 0; i < r.players.length; i++) {
                r.players[i].active = (bestMask >> i) & 1 == 1;
                r.players[i].joinedLeg = false;
                r.players[i].revealed = false;
            }
            r.phase = Phase.TiePending;
            r.secretRevealed = false;
            // Creator has until this deadline to start the tie-breaker,
            // otherwise anyone can refund every original bid.
            r.revealDeadline = nowMs() + 1 days * 1000;
            emit TieBreakerNeeded(roundId, r.leg, bestMask);
            return;
        }

        uint256 winnerIdx = 0;
        while ((bestMask >> winnerIdx) & 1 == 0) winnerIdx++;
        address winner = r.players[winnerIdx].addr;
        uint256 pot = r.pot;
        r.phase = Phase.Settled;
        r.winner = winner;
        r.pot = 0;
        _payOrCredit(winner, pot);
        emit WinnerPaid(roundId, winner, pot);
    }

    /// @notice Creator starts the tie-breaker leg with a fresh secret
    ///         commitment. Same pot, tied players only, no new bid.
    function startTieBreaker(
        uint256 roundId,
        bytes32 secretCommitment,
        uint256 joinDuration,
        uint256 revealDuration
    ) external {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.TiePending) revert BadPhase();
        if (msg.sender != r.creator) revert NotCreator();
        if (nowMs() > r.revealDeadline) revert TooLate();
        if (joinDuration == 0 || revealDuration == 0) revert BadParams();
        r.leg++;
        r.secretCommitment = secretCommitment;
        r.secretRevealed = false;
        r.joinDeadline = nowMs() + joinDuration * 1000;
        r.revealDeadline = revealDuration; // seconds, converted at close
        r.phase = Phase.Joining;
        emit TieBreakerStarted(roundId, r.leg, r.joinDeadline);
    }

    /// @notice Tied player submits a fresh guess commitment for the
    ///         tie-breaker leg. No bid — the pot is already locked.
    function joinTieBreaker(uint256 roundId, bytes32 commitment) external {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.Joining || r.leg == 0) revert BadPhase();
        if (nowMs() > r.joinDeadline) revert TooLate();
        uint256 idx = _playerIndex(r, msg.sender);
        Player storage p = r.players[idx];
        if (!p.active) revert NotAPlayer();
        if (p.joinedLeg) revert AlreadyJoined();
        p.commitment = commitment;
        p.joinedLeg = true;
        p.revealed = false;
        emit PlayerJoined(roundId, idx, msg.sender, 0);
    }

    /// @notice Refund every original bid if a tie-breaker leg was never
    ///         started by its deadline. (Reveal-phase refunds go via settle.)
    function refundStalledTie(uint256 roundId) external {
        Round storage r = _rounds[roundId];
        if (r.phase != Phase.TiePending) revert BadPhase();
        if (nowMs() <= r.revealDeadline) revert TooEarly();
        _refund(roundId, r);
    }

    function _refund(uint256 roundId, Round storage r) internal {
        uint256 pot = r.pot;
        bool tieFailed = r.phase == Phase.TiePending || r.leg > 0;
        r.phase = Phase.Refunded;
        r.pot = 0;
        if (!tieFailed) {
            // Leg 0 never produced a result: every bid back.
            for (uint256 i = 0; i < r.players.length; i++) {
                uint256 bid = r.players[i].bid;
                if (bid > 0) {
                    r.players[i].bid = 0;
                    _payOrCredit(r.players[i].addr, bid);
                }
            }
        } else {
            // A tie already eliminated the non-tied players; refunding
            // their bids would undo the result. The tied (active) players
            // split the whole pot equally instead.
            uint256 tied = 0;
            for (uint256 i = 0; i < r.players.length; i++) {
                if (r.players[i].active) tied++;
                r.players[i].bid = 0;
            }
            if (tied > 0) {
                uint256 share = pot / tied;
                uint256 remainder = pot - share * tied;
                for (uint256 i = 0; i < r.players.length; i++) {
                    if (!r.players[i].active) continue;
                    _payOrCredit(r.players[i].addr, share + remainder);
                    remainder = 0;
                }
            }
        }
        emit Refunded(roundId, pot);
    }

    /// @notice Push a payout; if the receiver rejects ETH, credit it for
    ///         pull-withdrawal instead of reverting (which would lock the
    ///         pot for everyone). Callers set phase/pot/bid to final values
    ///         before calling, so re-entry cannot double-pay.
    function _payOrCredit(address who, uint256 amount) internal {
        if (amount == 0) return;
        (bool ok,) = who.call{value: amount}("");
        if (!ok) {
            pendingWithdrawals[who] += amount;
            emit PayoutCredited(who, amount);
        }
    }

    /// @notice Withdraw a credited payout (see pendingWithdrawals).
    function withdraw() external {
        uint256 amount = pendingWithdrawals[msg.sender];
        if (amount == 0) revert BadParams();
        pendingWithdrawals[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    // ------------------------------------------------------------------
    // Base / Denim network read (read-only)
    // ------------------------------------------------------------------

    /// @notice Chain + Denim clock context. `timestampMs` is the BaseTime
    ///         millisecond clock this game schedules by; `millisPart` is
    ///         0/200/400/600/800 within the current second on a live
    ///         Denim chain. block.number is reported for information
    ///         only — never used as a duration (200ms blocks).
    function networkInfo()
        external
        view
        returns (uint256 chainId, uint256 blockNumber, uint256 timestamp, uint256 timestampMs, uint16 millisPart)
    {
        uint16 part = 0;
        if (address(baseTime).code.length > 0) {
            (bool ok, bytes memory data) =
                address(baseTime).staticcall(abi.encodeWithSignature("timestampMillisPart()"));
            if (ok && data.length >= 32) part = abi.decode(data, (uint16));
        }
        return (block.chainid, block.number, block.timestamp, nowMs(), part);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function playerCount(uint256 roundId) external view returns (uint256) {
        return _rounds[roundId].players.length;
    }

    function getRound(uint256 roundId)
        external
        view
        returns (
            address creator,
            Phase phase,
            uint256 leg,
            uint256 pot,
            uint256 maxPlayers,
            uint256 joinDeadline,
            uint256 revealDeadline,
            bool secretRevealed,
            address winner
        )
    {
        Round storage r = _rounds[roundId];
        return (
            r.creator, r.phase, r.leg, r.pot, r.maxPlayers, r.joinDeadline, r.revealDeadline, r.secretRevealed, r.winner
        );
    }

    function getPlayer(uint256 roundId, uint256 idx)
        external
        view
        returns (address addr, uint256 bid, bytes32 commitment, bool active, bool revealed)
    {
        Player storage p = _rounds[roundId].players[idx];
        return (p.addr, p.bid, p.commitment, p.active, p.revealed);
    }

    function _playerIndex(Round storage r, address who) internal view returns (uint256) {
        for (uint256 i = 0; i < r.players.length; i++) {
            if (r.players[i].addr == who) return i;
        }
        revert NotAPlayer();
    }
}

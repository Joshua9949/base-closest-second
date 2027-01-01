# Closest Second Wins — Denim edition for Base

Built by Joshua.

Guess the secret time of day — to the millisecond. Closest guess takes
the whole pot.

Joshua's rules: each player chooses their own bid (minimum 0.01 ETH),
Duel (2 players) or Open (up to 20), closest guess wins the pot, a tie
goes to a tie-breaker leg for the same pot with no new bid. Commit–reveal
throughout: the creator commits to the secret target before anyone joins,
players commit to hashed guesses, everyone reveals, then settle pays the
unique closest revealer. Non-revealers forfeit; a hidden secret or a
stalled tie-breaker splits the pot among the tied players (eliminated players stay eliminated). The creator cannot join their own round.

## Why this is a Denim-native build

Base's Denim upgrade (mainnet 2026-11-05) cut blocks to 200ms and added
the BaseTime predeploy (`0x4200000000000000000000000000000000000030`,
`timestampMs()` / `timestampMillisPart()`). This contract:

- takes guesses and the secret target at **millisecond precision**
  (ms of day), so 200ms fairness is real, not cosmetic;
- runs every phase deadline on the **BaseTime millisecond clock** —
  never `block.number`, which now advances 10x faster in wall-clock
  time (block-count durations are the classic post-Denim bug);
- records each reveal's BaseTime timestamp onchain.

Commitment encoding matches the OpenVM winner-proof guest
(github.com/Joshua9949/openvm-closest-second-proof), so any leg's result
is independently provable.

## Builder Code

Every transaction the app and scripts send carries Joshua's Builder Code
as an ERC-8021 `dataSuffix` (viem wallet client + `ox/erc8021`
`Attribution.toDataSuffix`), per
docs.base.org/specifications/builder-codes/for-app-developers.
No transaction goes out without it: the deploy script and the web app
refuse to run until the real `bc_...` code is configured.

## Layout

- `src/ClosestSecondWins.sol` — contract (solc 0.8.24, cancun, 8,014 B deployed)
- `test/ClosestSecondWins.t.sol` — forge tests incl. mock BaseTime, ms-precision win, ms-exact deadline, tie-breaker
- `script/deploy-and-play.mjs` — Base Sepolia deploy + full Duel round, suffix verified per tx
- `web/index.html` — static frontend (wallet connect, create/join/reveal/settle, dataSuffix on every write)

Testnet first (Base Sepolia 84532), mainnet (8453) only on Joshua's
explicit exact-amount approval. See STATE.md.

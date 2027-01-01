# Base Closest Second Wins — state

Built by Joshua. FREE LOCAL PHASE ONLY as of 2026-12-22: $0 spent, no
onchain transactions sent, nothing deployed, no public repo/hosting.
Waiting on Joshua's Builder Code before any Sepolia tx (suffix must
carry his real code from day one).

## Built

- `src/ClosestSecondWins.sol` — ported from litvm-closest-second,
  Denim-adapted: guesses/target in ms of day, all deadlines on BaseTime
  predeploy `0x4200000000000000000000000000000000000030` `timestampMs()`
  (interface verified docs.base.org Denim pages 2026-12-22; constructor
  arg 0x0 = predeploy, tests inject a mock; fallback block.timestamp*1000
  where predeploy absent). No block.number-as-duration anywhere.
  Joshua's rules kept: own bids min 0.01 ETH, Duel/Open ≤20,
  tie-breaker same pot no new bid, commit–reveal, guest-compatible
  commitment encoding. solc 0.8.24/cancun, deployed size 8,014 B.
- `test/ClosestSecondWins.t.sol` — **forge 13/13 pass** (duel, open,
  tie→tie-breaker, low bid, bad reveal, secret-hidden refund,
  non-revealer forfeit, stalled-tie refund, guest vector, Denim clock
  read, ms-precision win 200ms vs 600ms, ms-exact join deadline,
  ms out-of-range).
- `script/deploy-and-play.mjs` — Base Sepolia (84532) deploy + full Duel
  round via viem 2.58 wallet clients configured with ERC-8021
  `dataSuffix` (`Attribution.toDataSuffix` from ox/erc8021, API verified
  against docs.base.org builder-codes page + live ox call matching the
  docs' example suffix byte-for-byte). Verifies the 8021 suffix on every
  tx receipt. **Fails loudly and sends nothing if BUILDER_CODE unset**
  (verified by dry run 2026-12-22). NOT run for real.
- `web/index.html` — static frontend, finished-product feel: wallet
  connect, Base Sepolia switch, create/join/reveal/settle/status,
  dataSuffix on every write, live BaseTime clock. CONFIG.contract +
  CONFIG.builderCode empty until deploy; app refuses txs until set.
  Credit: "Built by Joshua." only.

## Throwaway Base Sepolia wallets (keys only in .env chmod 600, never committed)

- Deployer/creator: 0xEDE483461B83da470f4930018DEdCC87aA093c16
- Player A: 0x4576Fb1b0241362c9a42dF9d858bc5E5f40101A9
- Player B: 0xeb64b36E274f1280f529d8Cde61EFb0857FbAcfE

Balances: 0 (no faucet claimed). Faucet route: CDP faucet
(portal.cdp.coinbase.com, up to 0.1 Base Sepolia ETH/24h + test USDC,
free CDP account, no mainnet balance — Joshua's login). Alternatives:
Alchemy (needs ≥0.001 mainnet ETH + activity), QuickNode, Chainlink,
Superchain console. Need ~0.05 test ETH deployer, ~0.02 each player.

## Next steps needing Joshua

1. **Register Builder Code** at https://dashboard.base.org (his login,
   free): create project → Settings → Project Settings → Builder Code →
   share the `bc_...` code (not a secret). One code for game + x402 seller.
2. **CDP faucet login** to fund the 3 wallets above (or pick an alternative).
3. Then Muse: set BUILDER_CODE, run deploy+play on Sepolia, verify
   suffix on sepolia.basescan.org, verify contract source, set web
   CONFIG, public repo + hosting + X proof post (his approval).
4. **Mainnet**: $1–2 ETH, only on his explicit exact-amount approval.
   Dashboard analytics count mainnet only.

## LIVE on Base Sepolia — 2026-12-22 (App 1, Builder Code bc_bjxb2qxl)

Joshua approved bridging 0.03 Sepolia ETH from the EthStorage wallet.
$0 real spent; testnet only.

- Balances verified before: EthStorage wallet
  0xD28FbaCaAe49a4Bf96BaDa1e1AD74c1dc54776Da = 0.049643 Sepolia ETH;
  deployer = 0.005 Base Sepolia ETH (Zalalena faucet tx
  0x15978aba4b7f30b685a3dc7f6c53fa3df9807873360e14725239d1d6685451ef).
- Bridge: exactly 0.03 ETH Ethereum Sepolia -> Base Sepolia to deployer
  via L1StandardBridge 0xfd0Bf71F60660E2f608ed56e1659C450eB113120
  bridgeETHTo(deployer, 200000, 0x), simulated first.
  L1 tx 0xd35e621d66084f49338913da502a97f1fd8f573434e994bfbb31f61a5a65e1ac
  (block 12392260, success). L2 credit landed ~21:55 UTC: deployer
  0.005 -> 0.035 Base Sepolia ETH. EthStorage wallet remaining:
  0.019643 Sepolia ETH. Only tx sent from that wallet.
- Fund players 0.012 each from deployer, both with bc_bjxb2qxl suffix:
  A 0xb37a09c3e3a8dd0bc716c41bdbd27036ebf3c0e17653ca83c8e99af4ec7f611e
  B 0x76c1777c652e4b9343db0023d20781d296976e0a1290da95a031e19d756ea82c
- Contract: 0x155034772197e6af54f823fbc6a4fd7431cd7b30
  https://sepolia.basescan.org/address/0x155034772197e6af54f823fbc6a4fd7431cd7b30
  (8,014 B code on-chain; networkInfo chain 84532, BaseTime read OK)
- Duel round 1 played + settled (target 12:00:00.400; A 12:00:00.200
  beat B 12:00:01.000; bids 0.01 each, pot 0.02):
  deploy      0x650dd561ec5606d2e0356d15da171fd7ab40987c1681fcbe90983a61a660c58a
  createRound 0x3ae2933a4899f184a4d9bf4b565b3e470632120b826005f2a22501f43d724b51
  join A      0x5545eab31e466b45532f4faa07a7f8dc3975b798897c3a68f3af9f70fb5851e6
  join B      0x13f9955945f0cccc4421c6067d6ac3b5cfeabbdd3d890314aad134868a6a13d4
  revealSecret 0xb47efed6ebd62f7109c504be3d4c355ef1fd78310d867ce1804deb9904212dbf
  reveal A    0x308e59995815e112907592d922e88556a1366ddcd85e7c247eafbd2b1870ffff
  reveal B    0x7865acb3612edb4329ee9ddeb660361b6d6aef87a8db3ee41ce81d3b7d25aaad
  settle      0xb57cfbebef469cf27dc547b578eef73808da7d0b82b65ee6658cac2783bb353a
  Winner Player A 0x4576Fb1b0241362c9a42dF9d858bc5E5f40101A9, pot paid,
  contract balance 0, round phase settled, secretRevealed true.
- Builder Code suffix independently verified on ALL 10 txs (2 funding +
  8 game): calldata ends 80218021802180218021802180218021 and contains
  ASCII bc_bjxb2qxl (suffix tail 62635f626a78623271786c0b00 + marker).
- Balances after: deployer 0.010987, Player A 0.021998,
  Player B 0.001998 Base Sepolia ETH; contract 0.
- Source verification: Sourcify exact_match (matchId 63009228,
  verified 2026-12-22T22:04:41Z, chain 84532). Basescan verification
  NOT done — Etherscan API V2 key required (V1 endpoint deprecated,
  forge verify-contract failed without BASESCAN_API_KEY).
- web/index.html CONFIG set: contract above + builderCode bc_bjxb2qxl.
- Not done (needs Joshua): Basescan API key for explorer verification,
  public repo/hosting/X post, App 2 Builder Code, mainnet $1-2 exact-
  amount approval. Dashboard analytics count mainnet only.

## Audit-fixed redeploy — 2027-01-01 (Joshua approved)

Fixes from 2027-01-01 own-contract audit: creator cannot join own round
(CreatorCannotJoin), push-or-credit payouts + withdraw(), stalled/failed
tie splits pot among tied players only (tie-split rule confirmed by
Joshua's redeploy approval), nowMs fallback off-Base, tie timing holes,
web closeJoin/withdraw/creator-guard/parseTime. forge 18/18.

- New contract: 0x7c4fdef2f1e8981acf2cee7a034d8e97e264b347 (9,101 B code)
  https://sepolia.basescan.org/address/0x7c4fdef2f1e8981acf2cee7a034d8e97e264b347
- Deploy tx: 0x6ef7e321d6be1897b26052c8c4a2974af9bf7df0c1c59cfd3be7237478a0271a
- Old contract 0x155034772197e6af54f823fbc6a4fd7431cd7b30 superseded
  (rounds 1-5 history stands there).
- Verification Duel round 3 on new contract: creator exact-guess join
  reverted CreatorCannotJoin (selector 0x24c5925c, eth_call with balance
  override); A 250ms early beat B 1.1s late, A won 0.02 test ETH pot,
  contract balance 0, Builder Code bc_bjxb2qxl suffix+code verified on
  every tx. Settle tx
  0xee150ce4d95b01a89d1e5b26fef50a186877f3a44bc6cd9338550bd6aeb22f48.
  Rounds 1-2 on new contract are empty orphan creates (script error
  handling, no bids, nothing locked).
- Balances after: deployer 0.002745, A 0.026487, B 0.000698 test ETH.
  Rotation: fund B from A before next Duel.
- web/index.html CONFIG + script/play.mjs + play-rotation.mjs updated to
  new address. Scripts: script/redeploy-fixed-2027-01-01.mjs,
  script/finish-redeploy-2027-01-01.mjs.

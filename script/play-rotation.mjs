// Deploy ClosestSecondWins (Denim edition) to Base Sepolia (84532) and play
// one Duel round end to end. NOT run until Joshua provides his real
// Builder Code — every transaction must carry it from day one.
//
// Usage (after Builder Code + faucet):
//   BUILDER_CODE=bc_xxxx node script/deploy-and-play.mjs
// Keys come from ../.env (throwaway testnet wallets, chmod 600).
// Builder Code integration per docs.base.org/specifications/builder-codes/
// for-app-developers (verified 2026-12-22): viem >= 2.45 wallet client
// configured once with dataSuffix = Attribution.toDataSuffix({codes})
// from ox/erc8021; sendTransaction/writeContract/deployContract through
// that client append the ERC-8021 suffix automatically.
import { readFileSync } from "node:fs";
import { createPublicClient, createWalletClient, http, parseEther, keccak256, toHex } from "viem";
import { baseSepolia } from "viem/chains";
import { privateKeyToAccount } from "viem/accounts";
import { Attribution } from "ox/erc8021";

const env = Object.fromEntries(
  readFileSync(new URL("../.env", import.meta.url), "utf8")
    .split("\n").filter((l) => l.includes("=") && !l.startsWith("#"))
    .map((l) => { const i = l.indexOf("="); return [l.slice(0, i).trim(), l.slice(i + 1).trim()]; })
);
const BUILDER_CODE = process.env.BUILDER_CODE || env.BUILDER_CODE;
if (!BUILDER_CODE || !/^bc_[a-z0-9]+$/.test(BUILDER_CODE)) {
  console.error("FATAL: BUILDER_CODE unset or malformed. Register at https://dashboard.base.org first — no tx may go out without Joshua's real code.");
  process.exit(1);
}
const dataSuffix = Attribution.toDataSuffix({ codes: [BUILDER_CODE] });
const rpc = env.BASE_SEPOLIA_RPC || "https://sepolia.base.org";
const pub = createPublicClient({ chain: baseSepolia, transport: http(rpc) });
const wallet = (key) => createWalletClient({
  account: privateKeyToAccount(key), chain: baseSepolia, transport: http(rpc), dataSuffix,
});
const deployer = wallet(env.DEPLOYER_PRIVATE_KEY);
const playerA = wallet(env.PLAYER_A_PRIVATE_KEY);
const playerB = wallet(env.PLAYER_B_PRIVATE_KEY);

const artifact = JSON.parse(readFileSync(new URL("../out/ClosestSecondWins.sol/ClosestSecondWins.json", import.meta.url), "utf8"));
const abi = artifact.abi;

async function send(label, hash) {
  const receipt = await pub.waitForTransactionReceipt({ hash });
  const tx = await pub.getTransaction({ hash });
  const suffixOk = tx.input.toLowerCase().endsWith("80218021802180218021802180218021");
  console.log(`${label}: ${hash} status=${receipt.status} builderSuffix=${suffixOk ? "YES" : "MISSING!"}`);
  console.log(`  https://sepolia.basescan.org/tx/${hash}`);
  if (!suffixOk) throw new Error(`Builder Code suffix missing on ${label} — stop.`);
  return receipt;
}

const chainId = await pub.getChainId();
if (chainId !== 84532) throw new Error(`Wrong chain ${chainId}, expected Base Sepolia 84532`);
for (const [name, w] of [["deployer", deployer], ["playerA", playerA], ["playerB", playerB]]) {
  const bal = await pub.getBalance({ address: w.account.address });
  console.log(name, w.account.address, "balance", bal.toString(), "wei");
  if (bal === 0n) throw new Error(`${name} has 0 Base Sepolia ETH — claim faucet first (see STATE.md).`);
}

const game = "0x7c4fdef2f1e8981acf2cee7a034d8e97e264b347";
console.log("ClosestSecondWins:", game);
// Fund whichever player cannot cover bid+gas from the other.
for (const [from,to,label] of [[playerB,playerA,"fund A from B"],[playerA,playerB,"fund B from A"]]) {
  const balTo = await pub.getBalance({ address: to.account.address });
  const balFrom = await pub.getBalance({ address: from.account.address });
  if (balTo < parseEther("0.0105") && balFrom > parseEther("0.0215")) {
    await send(label, await from.sendTransaction({ to: to.account.address, value: parseEther("0.0105") }));
  }
}
const info = await pub.readContract({ address: game, abi, functionName: "networkInfo" });
console.log("networkInfo chain/block/ts/timestampMs/millisPart:", info.map(String).join(" "));

// Duel round: target 12:00:00.400, A guesses 12:00:00.200, B 12:00:01.000
const salt = (s) => keccak256(toHex(s));
const target = 66_313_700, guessA = 66_312_900, guessB = 66_315_100, bid = parseEther("0.01");
const roundId = await pub.readContract({ address: game, abi, functionName: "nextRoundId" });
const secretCommitment = await pub.readContract({ address: game, abi, functionName: "computeSecretCommitment", args: [roundId, 0n, target, salt("christmas-secret-25dec")] });
await send("createRound", await deployer.writeContract({ address: game, abi, functionName: "createRound", args: [secretCommitment, 2n, 3600n, 3600n] }));
for (const [w, idx, guess, s] of [[playerA, 0n, guessA, "christmas-a-25dec"], [playerB, 1n, guessB, "christmas-b-25dec"]]) {
  const c = await pub.readContract({ address: game, abi, functionName: "computeCommitment", args: [roundId, 0n, idx, guess, bid, salt(s)] });
  await send(`join player${idx}`, await w.writeContract({ address: game, abi, functionName: "join", args: [roundId, c], value: bid }));
}
await send("revealSecret", await deployer.writeContract({ address: game, abi, functionName: "revealSecret", args: [roundId, target, salt("christmas-secret-25dec")] }));
await send("revealGuess A", await playerA.writeContract({ address: game, abi, functionName: "revealGuess", args: [roundId, guessA, salt("christmas-a-25dec")] }));
await send("revealGuess B", await playerB.writeContract({ address: game, abi, functionName: "revealGuess", args: [roundId, guessB, salt("christmas-b-25dec")] }));
await send("settle", await deployer.writeContract({ address: game, abi, functionName: "settle", args: [roundId] }));
const round = await pub.readContract({ address: game, abi, functionName: "getRound", args: [roundId] });
console.log("winner:", round[8], "(expected playerA", playerA.account.address + ")");
console.log("Record contract + tx hashes in STATE.md, verify source on sepolia.basescan.org.");

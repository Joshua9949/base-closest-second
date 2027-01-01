// Finish fixed-contract Duel on 0x7c4f... round 1 (target/salts must match
// redeploy script run — salts were random, so this script is only usable
// if SALTS env supplied; otherwise it plays a fresh round 2).
import { readFileSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { createPublicClient, createWalletClient, http, parseEther, formatEther, keccak256, toHex, encodeFunctionData } from "viem";
import { baseSepolia } from "viem/chains";
import { privateKeyToAccount } from "viem/accounts";
import { Attribution } from "ox/erc8021";
const env = Object.fromEntries(readFileSync(new URL("../.env", import.meta.url), "utf8")
  .split("\n").filter((l) => l.includes("=") && !l.startsWith("#"))
  .map((l) => { const i = l.indexOf("="); return [l.slice(0, i).trim(), l.slice(i + 1).trim()]; }));
const dataSuffix = Attribution.toDataSuffix({ codes: [env.BUILDER_CODE] });
const rpc = env.BASE_SEPOLIA_RPC || "https://sepolia.base.org";
const pub = createPublicClient({ chain: baseSepolia, transport: http(rpc) });
const wallet = (k) => createWalletClient({ account: privateKeyToAccount(k), chain: baseSepolia, transport: http(rpc), dataSuffix });
const deployer = wallet(env.DEPLOYER_PRIVATE_KEY), playerA = wallet(env.PLAYER_A_PRIVATE_KEY), playerB = wallet(env.PLAYER_B_PRIVATE_KEY);
const abi = JSON.parse(readFileSync(new URL("../out/ClosestSecondWins.sol/ClosestSecondWins.json", import.meta.url), "utf8")).abi;
const game = "0x7c4fdef2f1e8981acf2cee7a034d8e97e264b347";
const txs = { deploy: "0x6ef7e321d6be1897b26052c8c4a2974af9bf7df0c1c59cfd3be7237478a0271a", createRound1: "0x7f40a104c01183144c70237358eb2d2a1157c84a8026ae06c1af76e729cd4428", fundB: "0xce06240d1227729b139bdfc548e5bf55972c29fcb0e0bd6bcbe67d1a9cf90d8a" };
async function send(label, hash) {
  const r = await pub.waitForTransactionReceipt({ hash });
  const tx = await pub.getTransaction({ hash });
  const ok = tx.input.toLowerCase().endsWith("80218021802180218021802180218021") && tx.input.toLowerCase().includes(Buffer.from(env.BUILDER_CODE).toString("hex"));
  console.log(`${label}: ${hash} status=${r.status} builderOk=${ok}`);
  if (!ok || r.status !== "success") throw new Error("failed " + label);
  txs[label] = hash; return r;
}
const salt = (s) => keccak256(toHex(s));
const nonce = "20270101-fixed-v3";
const target = 17 * 3600000 + 31 * 60000 + 12345;
const guessA = target - 250, guessB = target + 1100, bid = parseEther("0.01");
const sSecret = `fixed2-secret-${nonce}`, sA = `fixed2-a-${nonce}`, sB = `fixed2-b-${nonce}`;
const roundId = await pub.readContract({ address: game, abi, functionName: "nextRoundId" });
console.log("fresh roundId", roundId.toString(), "target", target);
const sc = await pub.readContract({ address: game, abi, functionName: "computeSecretCommitment", args: [roundId, 0n, target, salt(sSecret)] });
await send("createRound", await deployer.writeContract({ address: game, abi, functionName: "createRound", args: [sc, 2n, 3600n, 3600n] }));

// Guard check via eth_call with balance state override (deployer holds < bid)
const creatorCommit = await pub.readContract({ address: game, abi, functionName: "computeCommitment", args: [roundId, 0n, 0n, target, bid, salt("creator-cheat")] });
try {
  await pub.call({ account: deployer.account.address, to: game, value: bid,
    data: encodeFunctionData({ abi, functionName: "join", args: [roundId, creatorCommit] }),
    stateOverride: [{ address: deployer.account.address, balance: parseEther("1") }] });
  throw new Error("GUARD FAILED");
} catch (e) {
  const s = JSON.stringify(e, (k,v)=>typeof v==="bigint"?v.toString():v) + String(e.cause?.cause?.data||"");
  console.log("creatorJoinGuard:", s.slice(0, 400));
  // CreatorCannotJoin() selector
  const sel = keccak256(toHex("CreatorCannotJoin()")).slice(0, 10);
  console.log("expected selector", sel);
  if (!s.toLowerCase().includes(sel.slice(2).toLowerCase()) && !/CreatorCannotJoin/.test(s)) throw e;
  console.log("GUARD OK");
}
for (const [w, idx, guess, s, label] of [[playerA, 0n, guessA, sA, "joinA"], [playerB, 1n, guessB, sB, "joinB"]]) {
  const c = await pub.readContract({ address: game, abi, functionName: "computeCommitment", args: [roundId, 0n, idx, guess, bid, salt(s)] });
  await send(label, await w.writeContract({ address: game, abi, functionName: "join", args: [roundId, c], value: bid }));
}
await send("revealSecret", await deployer.writeContract({ address: game, abi, functionName: "revealSecret", args: [roundId, target, salt(sSecret)] }));
await send("revealA", await playerA.writeContract({ address: game, abi, functionName: "revealGuess", args: [roundId, guessA, salt(sA)] }));
await send("revealB", await playerB.writeContract({ address: game, abi, functionName: "revealGuess", args: [roundId, guessB, salt(sB)] }));
await send("settle", await deployer.writeContract({ address: game, abi, functionName: "settle", args: [roundId] }));
const round = await pub.readContract({ address: game, abi, functionName: "getRound", args: [roundId] });
console.log("phase/pot/winner:", round[1], round[6].toString(), round[8], "expected A", playerA.account.address);
console.log("contractBalance", (await pub.getBalance({ address: game })).toString());
for (const [n, w] of [["deployer", deployer], ["A", playerA], ["B", playerB]])
  console.log("AFTER", n, formatEther(await pub.getBalance({ address: w.account.address })));
console.log("RESULT_JSON", JSON.stringify({ contract: game, roundId: roundId.toString(), winner: round[8], txs }));

// Redeploy audit-fixed ClosestSecondWins to Base Sepolia (84532), verify
// creator-join guard, play one Duel. Joshua approved 2027-01-01. Testnet $0.
import { readFileSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { createPublicClient, createWalletClient, http, parseEther, formatEther, keccak256, toHex } from "viem";
import { baseSepolia } from "viem/chains";
import { privateKeyToAccount } from "viem/accounts";
import { Attribution } from "ox/erc8021";

const env = Object.fromEntries(readFileSync(new URL("../.env", import.meta.url), "utf8")
  .split("\n").filter((l) => l.includes("=") && !l.startsWith("#"))
  .map((l) => { const i = l.indexOf("="); return [l.slice(0, i).trim(), l.slice(i + 1).trim()]; }));
if (env.BUILDER_CODE !== "bc_bjxb2qxl") throw new Error("builder code mismatch");
const dataSuffix = Attribution.toDataSuffix({ codes: [env.BUILDER_CODE] });
const rpc = env.BASE_SEPOLIA_RPC || "https://sepolia.base.org";
const pub = createPublicClient({ chain: baseSepolia, transport: http(rpc) });
const wallet = (k) => createWalletClient({ account: privateKeyToAccount(k), chain: baseSepolia, transport: http(rpc), dataSuffix });
const deployer = wallet(env.DEPLOYER_PRIVATE_KEY), playerA = wallet(env.PLAYER_A_PRIVATE_KEY), playerB = wallet(env.PLAYER_B_PRIVATE_KEY);
const artifact = JSON.parse(readFileSync(new URL("../out/ClosestSecondWins.sol/ClosestSecondWins.json", import.meta.url), "utf8"));
const abi = artifact.abi;
const txs = {};
async function send(label, hash) {
  const r = await pub.waitForTransactionReceipt({ hash });
  const tx = await pub.getTransaction({ hash });
  const suffixOk = tx.input.toLowerCase().endsWith("80218021802180218021802180218021");
  const codeOk = tx.input.toLowerCase().includes(Buffer.from(env.BUILDER_CODE).toString("hex"));
  console.log(`${label}: ${hash} status=${r.status} suffix=${suffixOk} code=${codeOk}`);
  if (!suffixOk || !codeOk || r.status !== "success") throw new Error("failed " + label);
  txs[label] = hash; return r;
}
if ((await pub.getChainId()) !== 84532) throw new Error("wrong chain");
for (const [n, w] of [["deployer", deployer], ["A", playerA], ["B", playerB]])
  console.log("BEFORE", n, w.account.address, formatEther(await pub.getBalance({ address: w.account.address })));

// fund B from A if needed (keep A >= 0.0105)
const need = parseEther("0.0105");
let balB = await pub.getBalance({ address: playerB.account.address });
if (balB < need) {
  const amt = need - balB + parseEther("0.0002");
  await send("fundB", await playerA.sendTransaction({ to: playerB.account.address, value: amt }));
}

const deployReceipt = await send("deploy", await deployer.deployContract({ abi, bytecode: artifact.bytecode.object, args: ["0x0000000000000000000000000000000000000000"] }));
const game = deployReceipt.contractAddress;
console.log("CONTRACT", game);
const code = await pub.getCode({ address: game });
console.log("codeBytes", (code.length - 2) / 2);
console.log("networkInfo", (await pub.readContract({ address: game, abi, functionName: "networkInfo" })).map(String).join(" "));

const salt = (s) => keccak256(toHex(s));
const nonce = randomBytes(6).toString("hex");
const target = 17 * 3600000 + 22 * 60000 + 8475; // 17:22:08.475
const guessA = target - 300, guessB = target + 900, bid = parseEther("0.01");
const sSecret = `fixed-secret-${nonce}`, sA = `fixed-a-${nonce}`, sB = `fixed-b-${nonce}`;
const roundId = await pub.readContract({ address: game, abi, functionName: "nextRoundId" });
console.log("roundId", roundId.toString(), "target", target);
const sc = await pub.readContract({ address: game, abi, functionName: "computeSecretCommitment", args: [roundId, 0n, target, salt(sSecret)] });
await send("createRound", await deployer.writeContract({ address: game, abi, functionName: "createRound", args: [sc, 2n, 3600n, 3600n] }));

// Creator-join guard: simulate exact-guess join by creator, must revert CreatorCannotJoin
const creatorCommit = await pub.readContract({ address: game, abi, functionName: "computeCommitment", args: [roundId, 0n, 0n, target, bid, salt("creator-cheat")] });
try {
  await pub.simulateContract({ address: game, abi, functionName: "join", args: [roundId, creatorCommit], value: bid, account: deployer.account });
  throw new Error("GUARD FAILED: creator join simulated OK");
} catch (e) {
  const msg = String(e.shortMessage || e.message);
  console.log("creatorJoinGuard revert:", msg.slice(0, 300));
  if (!/CreatorCannotJoin/.test(JSON.stringify(e) + msg)) throw e;
  console.log("GUARD OK CreatorCannotJoin");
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
console.log("round creator/phase/pot/winner:", round[0], round[1], round[6].toString(), round[8]);
console.log("expectedWinner A", playerA.account.address);
console.log("contractBalance", (await pub.getBalance({ address: game })).toString());
for (const [n, w] of [["deployer", deployer], ["A", playerA], ["B", playerB]])
  console.log("AFTER", n, formatEther(await pub.getBalance({ address: w.account.address })));
console.log("RESULT_JSON", JSON.stringify({ contract: game, roundId: roundId.toString(), winner: round[8], txs }));

#!/usr/bin/env node
// The UniKon MCP connector, end to end: a temper-blood node that checks ES256 tokens, unikon-mcp-blood in front of it,
// and a client that speaks JSON-RPC over HTTP. What the connector says of a refusal is held against what the node says
// when it is asked without the connector. Exits 1 if any check fails, and leaves no process or file behind.
//
//   blood build pkg/serve --release -o /tmp/temper-blood
//   blood build apps/unikon-mcp --release -o /tmp/unikon-mcp-blood
//   node scripts/verify_unikon_mcp.mjs [temper-blood] [unikon-mcp-blood]
//
// BLOOD_BIN names a `blood` that builds the module of one app, with BLOOD_CC and BLOOD_WASM_LD as README.md says. MCP_SDK
// names an installed @modelcontextprotocol/sdk, whose own client then connects too. What neither is given for is skipped,
// and said to be. TRANSCRIPT names a file for every request and answer, without the tokens. ROUNDS is how many times each
// call is timed.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const [NODE_BIN = "/tmp/temper-blood", MCP_BIN = "/tmp/unikon-mcp-blood"] = process.argv.slice(2);
const { BLOOD_BIN = "", MCP_SDK = "", TRANSCRIPT = "" } = process.env;
const ROUNDS = Number(process.env.ROUNDS ?? 300);
const DIR = fs.mkdtempSync(path.join(os.tmpdir(), "unikon-mcp."));
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

let passed = 0, failed = 0, skipped = 0;
async function check(what, body) {
  try {
    const note = await body();
    passed += 1;
    console.log(`PASS  ${what}${note ? `  (${note})` : ""}`);
  } catch (err) {
    failed += 1;
    console.log(`FAIL  ${what}\n      ${String(err?.message ?? err).split("\n").join("\n      ")}`);
  }
}
function skip(what, why) { skipped += 1; console.log(`SKIP  ${what}  (${why})`); }

// ---- The processes

const running = [];
function start(name, bin, args, env = {}) {
  const log = fs.openSync(path.join(DIR, `${name}.log`), "a");
  const child = spawn(bin, args, { cwd: ROOT, env: { PATH: process.env.PATH, ...env }, stdio: ["ignore", log, log] });
  child.on("error", (err) => console.log(`${name}: ${err.message}`));
  const one = { name, child, over: new Promise((done) => child.on("close", done)) };
  running.push(one);
  return one;
}
async function stop({ child, over }) { child.kill("SIGTERM"); await Promise.race([over, sleep(5_000).then(() => child.kill("SIGKILL"))]); }
const freePort = () => new Promise((done) => {
  const server = net.createServer().listen(0, "127.0.0.1", () => { const { port } = server.address(); server.close(() => done(port)); });
});
async function until(what, ask, within = 10_000) {
  for (const end = Date.now() + within; Date.now() < end; await sleep(25)) {
    const found = await ask().catch(() => null);
    if (found) return found;
  }
  throw new Error(`${what}: not within ${within} ms`);
}

// ---- Tokens

const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
const stranger = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
const tokens = [];
function mint(claims, { key = privateKey, seconds = 3_600 } = {}) {
  const packed = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const now = Math.floor(Date.now() / 1000);
  const signed = `${packed({ alg: "ES256", typ: "JWT" })}.${packed({ iss: "unikon-check", aud: "temper", iat: now, exp: now + seconds, ...claims })}`;
  const token = `${signed}.${crypto.sign("sha256", Buffer.from(signed), { key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
  tokens.push(token);
  return token;
}
const ADA = mint({ sub: "ada", roles: ["owner", "admin"] });
/** Kim's token says of no role. */
const KIM = mint({ sub: "kim" });
const NED = mint({ sub: "ned", roles: ["scribe"] });
const FORGED = mint({ sub: "ada", roles: ["owner", "admin"] }, { key: stranger.privateKey });
const EXPIRED = mint({ sub: "ada", roles: ["owner", "admin"] }, { seconds: -60 });

// ---- Asking

const [portNode, portMcp] = [await freePort(), await freePort()];
const NODE = `http://127.0.0.1:${portNode}`, MCP = `http://127.0.0.1:${portMcp}/mcp`;
/** Every byte that the connector answered, to look for tokens in. */
const heard = [];
const transcript = [];
let lastId = 0;

async function post(body, { token = ADA, headers = {}, quiet = false } = {}) {
  const sent = typeof body === "string" ? body : JSON.stringify(body);
  const began = performance.now();
  const answer = await fetch(MCP, {
    method: "POST", body: sent, signal: AbortSignal.timeout(90_000),
    headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...(token ? { Authorization: `Bearer ${token}` } : {}), ...headers },
  });
  const text = await answer.text();
  const ms = performance.now() - began;
  heard.push(`${JSON.stringify([...answer.headers])} ${text}`);
  const signIn = answer.headers.get("www-authenticate");
  if (!quiet) transcript.push(`>>> POST /mcp  ${sent}\n<<< ${answer.status}  ${ms.toFixed(2)} ms${signIn ? `  WWW-Authenticate: ${signIn}` : ""}\n${text}\n`);
  let json = null;
  try { json = JSON.parse(text); } catch { /* nothing to read */ }
  return { status: answer.status, text, json, ms, signIn };
}
const rpc = (method, params, options) => post({ jsonrpc: "2.0", id: (lastId += 1), method, ...(params ? { params } : {}) }, options);
/** Call a tool that should do what it is asked. */
async function does(name, args, options) {
  const answer = await rpc("tools/call", { name, arguments: args }, options);
  assert.equal(answer.status, 200, answer.text.slice(0, 600));
  assert.ok(answer.json.result && !answer.json.result.isError, answer.text.slice(0, 1_200));
  assert.deepEqual(JSON.parse(answer.json.result.content[0].text), answer.json.result.structuredContent);
  return answer.json.result.structuredContent;
}
/** Call a tool that should be refused, with this code. */
async function refuses(code, name, args, options) {
  const answer = await rpc("tools/call", { name, arguments: args }, options);
  assert.equal(answer.status, 200, answer.text.slice(0, 600));
  assert.equal(answer.json.result?.isError, true, `it was done: ${answer.text.slice(0, 600)}`);
  const said = answer.json.result.structuredContent;
  assert.equal(said.error, code, answer.text.slice(0, 900));
  assert.ok(said.reason && said.next, "it gives no reason or no next step");
  return said;
}
/** Ask the node without the connector. */
async function direct(rest, { method = "GET", token = ADA, body, headers = {} } = {}) {
  const answer = await fetch(`${NODE}${rest}`, { method, headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(body === undefined ? {} : { "Content-Type": "application/json" }), ...headers }, body: body === undefined ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(60_000) });
  const text = await answer.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* a page */ }
  return { status: answer.status, text, json };
}

/** Follow records as a client does. `events` grows as they come. */
async function follow(query, { token = ADA, after } = {}) {
  const gone = new AbortController();
  const answer = await fetch(`${MCP}?${query}`, { signal: gone.signal, headers: { Accept: "text/event-stream", ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(after ? { "Last-Event-ID": after } : {}) } });
  const events = [];
  if (answer.status !== 200) return { status: answer.status, text: await answer.text(), events, close() {} };
  (async () => {
    let rest = "";
    for await (const chunk of answer.body.pipeThrough(new TextDecoderStream())) {
      heard.push(chunk);
      const parts = (rest + chunk).split("\n\n");
      rest = parts.pop();
      for (const part of parts) {
        const data = part.match(/^data: (.*)$/m)?.[1];
        if (data) events.push({ id: part.match(/^id: (.*)$/m)?.[1], at: performance.now(), message: JSON.parse(data) });
      }
    }
  })().catch(() => { /* it was closed */ });
  return { status: 200, kind: answer.headers.get("content-type"), events, close: () => gone.abort() };
}

// ---- The apps

const SHOP = fs.readFileSync(path.join(ROOT, "fixtures/order.blood"), "utf8");
/** The same shop with a step that forgets a rule: it takes more off an order than is in it. */
const BROKEN = SHOP.replace("app shop {", "app leaky {").replace("move submit()", `move discount(cents: i64) from [Draft] {
            set total_cents = self.total_cents - cents
        }

        move submit()`);
const NOTES = fs.readFileSync(path.join(ROOT, "fixtures/notes.qnt"), "utf8");
const LETTERS = `app letters_desk {
    roles: ["owner"]
    module letters { source_hash: "@letters.blood", form: Pure }
    record Word {
        status WordStatus { Open, Counted, Failed }
        word: str
        letters: int
        move open(word: str) from FirstMove -> Open {
            guard word != "" else "A word is needed."
            set word = word
            set letters = 0
            run letters { word: word } on { applied: counted, failed: failed }
        }
        move counted(letters: int) from [Open] -> Counted { set letters = letters }
        move failed() from [Open] -> Failed {}
    }
    policy {
        permit role("owner") on app propose
        permit role("owner") on app deploy
        permit role("owner") on Word read *
        permit role("owner") on Word move [open]
        permit app on Word move [counted, failed]
    }
}
`;
const LETTERS_MODULE = `namespace module

/// How many letters the word has.
pub fn call(envelope: str) -> str {
    let doc = std.json.Doc.parse(envelope) catch { std.json.Bad { .. } => return "{}" }
    let word: str = if doc.root().get("input") is .Some(input) && input.get("word") is .Some(w) { w.as_str() ?? "" } else { "" }
    "{\\"letters\\":\${word.len()}}"
}
`;

const mcpArgs = ["serve", "--temper", NODE, "--listen", `127.0.0.1:${portMcp}`, "--app-url", `${NODE}/automatons/{app}/surface`, "--resource", MCP, "--auth-server", "https://id.example"];
const order = (args) => ({ app: "shop", thing: "Order", ...args });
const nodeWasm = path.join(DIR, "wasm");

try {
  fs.mkdirSync(nodeWasm);
  const node = start("node", NODE_BIN, ["serve", "--node", "check", "--port", String(portNode), "--data", path.join(DIR, "data"), "--wasm-dir", nodeWasm, ...(BLOOD_BIN ? ["--blood-bin", BLOOD_BIN] : [])], {
    TEMPER_JWT_ES256_PUBLIC_KEY: publicKey.export({ type: "spki", format: "pem" }), TEMPER_JWT_AUDIENCE: "temper", TEMPER_JWT_ISSUER: "unikon-check",
    ...Object.fromEntries(["BLOOD_CC", "BLOOD_WASM_LD", "HOME"].filter((name) => process.env[name]).map((name) => [name, process.env[name]])),
  });
  await until("the node", async () => (await fetch(`${NODE}/health`)).ok);
  start("mcp", MCP_BIN, mcpArgs);
  await until("the connector", async () => (await fetch(`http://127.0.0.1:${portMcp}/healthz`)).ok);
  console.log(`${MCP_BIN} (${fs.statSync(MCP_BIN).size} bytes) at ${MCP}\nin front of ${NODE_BIN} at ${NODE}\n`);

  // ---- The protocol
  await check("initialize agrees on a revision, and falls back to the newest", async () => {
    for (const [asked, given] of [["2025-06-18", "2025-06-18"], ["2025-03-26", "2025-03-26"], ["2025-11-25", "2025-11-25"], ["1999-01-01", "2025-11-25"]]) {
      const { json } = await rpc("initialize", { protocolVersion: asked, capabilities: {}, clientInfo: { name: "check", version: "1" } });
      assert.equal(json.result.protocolVersion, given);
      assert.deepEqual(json.result.capabilities, { tools: { listChanged: false } });
    }
    const heardIt = await post({ jsonrpc: "2.0", method: "notifications/initialized" });
    assert.deepEqual([heardIt.status, heardIt.text], [202, ""]);
    assert.deepEqual((await rpc("ping")).json.result, {});
  });
  await check("tools/list names the seven tools, each with a schema that is JSON Schema's object", async () => {
    const { tools } = (await rpc("tools/list")).json.result;
    assert.deepEqual(tools.map((t) => t.name), ["whoami", "find_app", "inspect_app", "use_app", "construct_app", "evolve_app", "set_app_interface"]);
    for (const tool of tools) assert.ok(tool.description && tool.inputSchema.type === "object" && tool.inputSchema.additionalProperties === false, tool.name);
  });
  await check("a message that is wrong gets JSON-RPC's own code", async () => {
    const wrong = async (body, status, code, options) => { const a = await post(body, options); assert.deepEqual([a.status, a.json.error?.code], [status, code], a.text); };
    await wrong("{not json", 400, -32700);
    await wrong([{ jsonrpc: "2.0", id: 1, method: "ping" }], 400, -32600);
    await wrong({ id: 1, method: "ping" }, 400, -32600);
    await wrong({ jsonrpc: "2.0", id: null, method: "ping" }, 400, -32600);
    await wrong({ jsonrpc: "2.0", id: 1, method: "resources/list" }, 200, -32601);
    await wrong({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "delete_everything" } }, 200, -32602);
    await wrong({ jsonrpc: "2.0", id: 1, method: "ping" }, 400, -32600, { headers: { "MCP-Protocol-Version": "1999-01-01" } });
    assert.equal((await post({ jsonrpc: "2.0", id: "a \"b\"", method: "ping" })).json.id, "a \"b\"");
  });

  // ---- The round that was asked for: make an app, read it, use it, be refused, read it again
  await check("construct_app proves an app and puts it live", async () => {
    const made = await does("construct_app", { temper: { spec: SHOP }, why: "The end-to-end check" });
    assert.deepEqual([made.app, made.version], ["shop", 1]);
    assert.ok((await direct("/status")).json.automatons.some((a) => a.name === "shop"));
    assert.match((await does("inspect_app", { app: "shop", part: "sheet" })).sheet, /paid_positive/);
  });
  await check("inspect_app tells an app's things, places and moves", async () => {
    const { app, things: [thing] } = await does("inspect_app", { app: "shop" });
    assert.deepEqual([app.name, app.version, thing.name, thing.records], ["shop", 1, "Order", 0]);
    assert.deepEqual(thing.places.map((p) => `${p.name} ${p.count}`), ["Draft 0", "Submitted 0", "Paid 0", "Expired 0"]);
    assert.deepEqual(thing.moves.map((m) => `${m.move}: ${m.from} > ${m.to}`), ["create:  > Draft", "add_item: Draft > Draft", "submit: Draft > Submitted", "mark_paid: Submitted > Paid", "expire: Submitted > Expired"]);
  });
  await check("use_app adds a record and moves it", async () => {
    const { record } = await does("use_app", order({ move: "add", id: "o1", input: { total_cents: 500, internal_margin: 40 } }));
    assert.deepEqual([record.id, record.place, record.values.owner, record.values.total_cents], ["o1", "Draft", "ada", 500]);
    assert.equal((await does("use_app", order({ id: "o1", move: "add_item", input: { amount_cents: 25 } }))).record.values.total_cents, 525);
    assert.equal((await direct("/automatons/shop/tdata/Order('o1')")).json.fields.total_cents, 525);
  });
  await check("a move that is not allowed is refused in Temper's own words, and changes nothing", async () => {
    const before = (await direct("/automatons/shop/tdata/Order('o1')/$history")).text;
    for (const [code, move, input] of [["PlaceRefused", "mark_paid", {}], ["GuardRefused", "add_item", { amount_cents: -5 }], ["InputRefused", "add_item", { amount_cents: "lots" }]]) {
      const asked = await direct(`/automatons/shop/tdata/Order('o1')/App.${move}`, { method: "POST", body: input });
      const said = await refuses(code, "use_app", order({ id: "o1", move, input }));
      assert.deepEqual(said.refusal, asked.json, move);
      assert.deepEqual([said.status, said.reason, said.would_pass], [asked.status, asked.json.why ?? asked.json.reason, asked.json.would_pass ?? null]);
    }
    assert.equal((await direct("/automatons/shop/tdata/Order('o1')/$history")).text, before);
  });
  await check("inspect_app says which moves the record can make now, and its history", async () => {
    const seen = await does("inspect_app", order({ id: "o1" }));
    assert.equal(seen.record.values.total_cents, 525);
    assert.deepEqual(seen.moves.map((m) => `${m.move} ${m.now}`), ["add_item needs_input", "submit yes", "mark_paid no", "expire no"]);
    assert.deepEqual(seen.history.map((h) => h.action), ["add_item", "create"]);
    assert.equal((await does("use_app", order({ id: "o1", move: "submit" }))).record.place, "Submitted");
    assert.equal((await does("use_app", order({ id: "o1", move: "mark_paid" }))).record.place, "Paid");
    assert.deepEqual((await does("inspect_app", { app: "shop" })).things[0].places.map((p) => p.count), [0, 0, 1, 0]);
  });

  // ---- Who is calling
  await check("a missing, forged, expired or changed token is a 401 for every tool, and does nothing", async () => {
    const [head, , signature] = KIM.split(".");
    const raised = `${head}.${Buffer.from(JSON.stringify({ iss: "unikon-check", aud: "temper", exp: 9_999_999_999, sub: "kim", roles: ["owner", "admin"] })).toString("base64url")}.${signature}`;
    tokens.push(raised);
    const { automatons } = (await direct("/status")).json;
    for (const [what, token] of [["missing", ""], ["forged", FORGED], ["expired", EXPIRED], ["changed", raised], ["nonsense", "x"]]) {
      const theirs = token ? await direct("/status", { token }) : null;
      for (const [name, args] of [["whoami", {}], ["find_app", {}], ["inspect_app", { app: "shop" }], ["inspect_app", order({ id: "o1" })], ["use_app", order({ move: "add", id: "evil", input: { total_cents: 1, internal_margin: 1 } })], ["construct_app", { temper: { spec: SHOP.replace("app shop", "app evil") } }], ["evolve_app", { app: "shop", base: 1, temper: { spec: SHOP } }], ["set_app_interface", { app: "shop", files: { "index.html": "<p>evil</p>" } }]]) {
        const answer = await rpc("tools/call", { name, arguments: args }, { token });
        assert.equal(answer.status, 401, `${what} ${name}: ${answer.text.slice(0, 300)}`);
        assert.match(answer.signIn, /^Bearer resource_metadata="http.*\/\.well-known\/oauth-protected-resource\/mcp"/);
        if (theirs) assert.equal(answer.json.error.message, theirs.json.why ?? theirs.json.error, "the words are not the node's");
      }
      assert.equal((await rpc("initialize", { protocolVersion: "2025-06-18" }, { token })).status, 401, what);
      assert.equal((await follow("app=shop&thing=Order", { token })).status, 401, what);
    }
    assert.equal((await direct("/automatons/shop/tdata/Order('evil')")).status, 404);
    assert.deepEqual((await direct("/status")).json.automatons, automatons);
  });
  await check("whoever is signed in gets no more than Temper's policy gives them", async () => {
    const me = await does("whoami", {}, { token: KIM });
    assert.deepEqual([me.signed_in, me.caller.sub, me.caller.roles], [true, "kim", undefined]);
    // Ada's record is not Kim's to read, to move or to deploy over.
    for (const [name, args, rest, options] of [
      ["inspect_app", order({ id: "o1" }), "/automatons/shop/tdata/Order('o1')", {}],
      ["use_app", order({ id: "o1", move: "add_item", input: { amount_cents: 1 } }), "/automatons/shop/tdata/Order('o1')/App.add_item", { method: "POST", body: { amount_cents: 1 } }],
      ["evolve_app", { app: "shop", base: 1, temper: { spec: SHOP } }, "/automatons/shop/evolve", { method: "POST", body: { base_version: 1, source: SHOP } }],
    ]) {
      const theirs = await direct(rest, { ...options, token: KIM });
      assert.ok(theirs.status >= 400, `${name}: the node allows it`);
      const said = await refuses(theirs.json.code, name, args, { token: KIM });
      assert.deepEqual([said.status, said.refusal], [theirs.status, theirs.json], name);
    }
    assert.equal((await does("inspect_app", order({}), { token: KIM })).records.length, 0);
    // Kim's own record is, without the field that only an admin reads.
    const { record } = await does("use_app", order({ move: "add", id: "k1", input: { total_cents: 10, internal_margin: 7 } }), { token: KIM });
    assert.equal(record.values.owner, "kim");
    const page = JSON.stringify(await does("inspect_app", order({}), { token: KIM }));
    assert.ok(page.includes("k1") && !page.includes("internal_margin") && !page.includes("o1"), page);
    assert.equal((await does("inspect_app", order({ id: "k1" }))).record.values.internal_margin, 7);
  });

  // ---- The proofs
  await check("an app that can break its rule is refused with the run that breaks it, and is not deployed", async () => {
    const theirs = await direct("/automatons", { method: "POST", body: { source: BROKEN } });
    const said = await refuses("RuleViolated", "construct_app", { temper: { spec: BROKEN } });
    assert.equal(said.status, 422);
    assert.deepEqual(said.refusal.counterexample, theirs.json.counterexample);
    const steps = said.refusal.counterexample.trace;
    assert.ok(steps.length >= 2);
    await refuses((await direct("/automatons/leaky/openapi.json")).json.code, "inspect_app", { app: "leaky" });
    return `${steps.length} steps in the counterexample`;
  });
  await check("a spec that does not parse says where, and an app is not made twice", async () => {
    const said = await refuses((await direct("/automatons", { method: "POST", body: { source: "app shop {" } })).json.code, "construct_app", { temper: "app shop {" });
    assert.equal(said.status, 422);
    const again = await rpc("tools/call", { name: "construct_app", arguments: { temper: SHOP.replace("Item amount must be positive.", "No.") } });
    assert.deepEqual([again.json.result.isError, again.json.result.structuredContent.status], [true, 409]);
  });
  await check("evolve_app changes an app from the version it was read at, and restore brings one back", async () => {
    const { base, spec } = await does("inspect_app", { app: "shop", part: "temper" });
    assert.deepEqual([base, spec], [1, SHOP]);
    const next = SHOP.replace("Item amount must be positive.", "An item costs something.");
    assert.equal((await does("evolve_app", { app: "shop", base, temper: { spec: next } })).version, 2);
    assert.equal((await refuses("GuardRefused", "use_app", order({ id: "k1", move: "add_item", input: { amount_cents: 0 } }))).reason, "An item costs something.");
    const stale = await rpc("tools/call", { name: "evolve_app", arguments: { app: "shop", base, temper: { spec: SHOP } } });
    assert.equal(stale.json.result.structuredContent.status, 409);
    await refuses("RuleViolated", "evolve_app", { app: "shop", base: 2, temper: { spec: BROKEN.replace("app leaky", "app shop") } });
    assert.equal((await does("evolve_app", { app: "shop", restore: 1 })).version, 3);
    assert.equal((await refuses("GuardRefused", "use_app", order({ id: "k1", move: "add_item", input: { amount_cents: 0 } }))).reason, "Item amount must be positive.");
    assert.equal((await does("inspect_app", { app: "shop" })).things[0].records, 2);
  });
  if (BLOOD_BIN) {
    await check("an app comes with a module in Blood, which is built and run", async () => {
      await does("construct_app", { temper: { spec: LETTERS, modules: { "letters.blood": LETTERS_MODULE } } });
      const word = (args) => ({ app: "letters_desk", thing: "Word", ...args });
      await does("use_app", word({ move: "add", id: "w1", input: { word: "seaweed" } }));
      const { record } = await until("the module's answer", async () => { const seen = await does("inspect_app", word({ id: "w1" })); return seen.record.place === "Open" ? null : seen; });
      assert.deepEqual([record.place, record.values.letters], ["Counted", 7]);
      const broken = await rpc("tools/call", { name: "construct_app", arguments: { temper: { spec: LETTERS.replace("letters_desk", "letters_broken"), modules: { "letters.blood": "namespace module\npub fn call(envelope: str) -> str { nonsense }\n" } } } });
      assert.equal(broken.json.result.structuredContent.status, 422);
      assert.match(broken.text, /nonsense/);
    });
  } else skip("an app comes with a module in Blood, which is built and run", "no BLOOD_BIN");
  await check("set_app_interface puts a page in use", async () => {
    const page = "<!doctype html><title>Shop</title><p>\"Orders\" & more — ünïcode</p>";
    const one = await does("set_app_interface", { app: "shop", files: { "index.html": page } });
    assert.equal((await fetch(one.url)).status, 200);
    assert.equal(await (await fetch(one.url)).text(), page);
    assert.equal((await does("inspect_app", { app: "shop", part: "surface" })).page, page);
    assert.equal((await does("find_app", { ask: "the shop" })).apps[0].interface, one.interface);
    await refuses("bad_input", "set_app_interface", { app: "shop", files: { "app.tsx": "export {}" } });
  });

  // ---- Records
  await check("the same request twice makes one record, and one name for two requests is refused", async () => {
    const add = order({ move: "add", input: { total_cents: 77, internal_margin: 1 } });
    const headers = { "Idempotency-Key": "add-77" };
    const [one, two] = [await does("use_app", add, { headers }), await does("use_app", add, { headers })];
    assert.equal(one.record.id, two.record.id);
    assert.equal((await does("inspect_app", order({ where: { total_cents: 77 } }))).count, 1);
    const twice = order({ id: one.record.id, move: "add_item", input: { amount_cents: 1 } });
    await does("use_app", twice, { headers: { "Idempotency-Key": "item-1" } });
    assert.equal((await does("use_app", twice, { headers: { "Idempotency-Key": "item-1" } })).record.values.total_cents, 78);
    const other = await rpc("tools/call", { name: "use_app", arguments: order({ id: one.record.id, move: "add_item", input: { amount_cents: 2 } }) }, { headers: { "Idempotency-Key": "item-1" } });
    assert.equal((await direct(`/automatons/shop/tdata/Order('${one.record.id}')`)).json.fields.total_cents, 78);
    assert.equal(other.json.result.isError, true);
    return other.json.result.structuredContent.reason;
  });
  await check("many moves each row, and says of each that was refused why", async () => {
    const rows = [{ id: "m0", input: { total_cents: 1000, internal_margin: 0 } }, { id: "m1", input: { total_cents: -1, internal_margin: 0 } }, { input: "{\"total_cents\":3000,\"internal_margin\":0}" }];
    const said = await does("use_app", order({ move: "add", many: rows }));
    assert.deepEqual([said.done, said.records.map((r) => r.index), said.refused.map((r) => [r.index, r.refused.error, r.refused.reason]), said.not_sent], [2, [0, 2], [[1, "GuardRefused", "Order total cannot be negative."]], []]);
    await refuses("bad_input", "use_app", order({ move: "add", many: [{ id: "m9", input: {} }, { nope: 1 }] }));
    assert.equal((await direct("/automatons/shop/tdata/Order('m9')")).status, 404);
  });
  await check("records are found by place, by words and by value, a page at a time", async () => {
    const ids = async (args) => (await does("inspect_app", order(args))).records.map((r) => r.id).sort();
    assert.deepEqual(await ids({ place: "Paid" }), ["o1"]);
    assert.deepEqual(await ids({ find: "KIM" }), ["k1"]);
    await does("construct_app", { temper: NOTES });
    for (const [id, title] of [["n1", "Seaweed soup"], ["n2", "soup for Kim's bowl"], ["n3", "Élan"]]) await does("use_app", { app: "notes", thing: "Note", move: "add", id, input: { title, mark: 1 } }, { token: NED });
    for (const [find, found] of [["soup", ["n1", "n2"]], ["SOUP seaweed", ["n1"]], ["kim's", ["n2"]], ["élan", ["n3"]], ["bread", []]]) {
      assert.deepEqual((await does("inspect_app", { app: "notes", thing: "Note", find }, { token: NED })).records.map((one) => one.id).sort(), found, find);
    }
    assert.deepEqual(await ids({ where: { total_cents: { ge: 500, lt: 1000 } } }), ["o1"]);
    assert.deepEqual(await ids({ where: { owner: ["kim", "nobody"] } }), ["k1"]);
    assert.deepEqual(await ids({ where: { owner: "x' or owner ne 'x" } }), []);
    const all = await ids({}), paged = [];
    let cursor = null;
    do {
      const page = await does("inspect_app", order({ limit: 2, ...(cursor ? { cursor } : {}) }));
      paged.push(...page.records.map((r) => r.id));
      cursor = page.cursor;
    } while (cursor);
    assert.deepEqual(paged.sort(), all);
    const [last] = (await does("inspect_app", { app: "shop", part: "activity" })).activity;
    assert.equal(last.move, "create");
    return `${all.length} records`;
  });
  await check("an id may hold anything, and stays inside its place in the path", async () => {
    for (const id of ["it's 100% / ok?", "x')/App.submit#", "../../status", "läuft"]) {
      assert.equal((await does("use_app", order({ move: "add", id, input: { total_cents: 5, internal_margin: 0 } }))).record.id, id);
      const seen = await does("inspect_app", order({ id }));
      assert.deepEqual([seen.record.id, seen.record.place], [id, "Draft"]);
    }
  });
  await check("an argument that would do nothing is refused, and names can't leave their path", async () => {
    assert.match((await refuses("bad_input", "use_app", order({ id: "o1", move: "submit", force: true }))).reason, /force/);
    await refuses("bad_input", "inspect_app", { app: "../status" });
    await refuses("bad_input", "use_app", order({ id: "o1", move: "submit?x=" }));
    await refuses("not_found", "inspect_app", { app: "shop", thing: "Kite" });
    await refuses("bad_input", "use_app", order({ id: "o1", move: "submit", input: { req_id: "x" } }));
  });

  // ---- Changes as they happen
  await check("GET /mcp tells of a change as it happens, and goes on from the last one heard", async () => {
    const stream = await follow("app=shop&thing=order");
    assert.deepEqual([stream.status, stream.kind], [200, "text/event-stream"]);
    await sleep(300);
    await does("use_app", order({ id: "m0", move: "add_item", input: { amount_cents: 1 } }));
    const moved = performance.now();
    const [first] = await until("the change", async () => (stream.events.length ? stream.events : null));
    assert.deepEqual([first.message.method, first.message.params.name, first.message.params.data.id, first.message.params.data.place], ["notifications/events/event", "record.changed", "m0", "Draft"]);
    stream.close();
    await does("use_app", order({ id: "m0", move: "submit" }));
    const again = await follow("app=shop&thing=order", { after: first.id });
    const [missed] = await until("the change that was missed", async () => (again.events.length ? again.events : null));
    assert.deepEqual([missed.message.params.data.id, missed.message.params.data.place], ["m0", "Submitted"]);
    again.close();
    // Kim hears nothing of a record that is not Kim's.
    const theirs = await follow("app=shop&thing=order", { token: KIM });
    await sleep(300);
    await does("use_app", order({ id: "m0", move: "mark_paid" }));
    await does("use_app", order({ id: "k1", move: "add_item", input: { amount_cents: 1 } }), { token: KIM });
    await until("Kim's change", async () => theirs.events.length);
    await sleep(200);
    assert.deepEqual(theirs.events.map((e) => e.message.params.data.id), ["k1"]);
    theirs.close();
    return `${Math.max(0, first.at - moved).toFixed(1)} ms after the move was answered`;
  });
  await check("a page of another site is turned away, and so are other methods and paths", async () => {
    assert.equal((await post({ jsonrpc: "2.0", id: 1, method: "ping" }, { headers: { Origin: "https://evil.example" } })).status, 403);
    const put = await fetch(MCP, { method: "PUT", headers: { Authorization: `Bearer ${ADA}` } });
    assert.deepEqual([put.status, put.headers.get("allow")], [405, "GET, POST"]);
    assert.equal((await fetch(MCP.replace("/mcp", "/status"))).status, 404);
    assert.deepEqual(await (await fetch(MCP.replace("/mcp", "/.well-known/oauth-protected-resource/mcp"))).json(), { resource: MCP, authorization_servers: ["https://id.example"], bearer_methods_supported: ["header"] });
  });
  await check("many clients at once each get their own answer", async () => {
    const all = await Promise.all(Array.from({ length: 64 }, (_, i) => does("whoami", {}, { token: i % 2 ? KIM : ADA, quiet: true })));
    assert.ok(all.every((one, i) => one.caller.sub === (i % 2 ? "kim" : "ada")));
  });
  if (MCP_SDK) {
    await check("the official MCP client connects, lists the tools and calls them", async () => {
      const from = (file) => import(pathToFileURL(path.join(MCP_SDK, "dist/esm/client", file)).href);
      const [{ Client }, { StreamableHTTPClientTransport }] = [await from("index.js"), await from("streamableHttp.js")];
      const client = new Client({ name: "check", version: "1" });
      await client.connect(new StreamableHTTPClientTransport(new URL(MCP), { requestInit: { headers: { Authorization: `Bearer ${ADA}` } } }));
      const { tools } = await client.listTools();
      const found = await client.callTool({ name: "find_app", arguments: { ask: "shop" } });
      const refused = await client.callTool({ name: "use_app", arguments: order({ id: "o1", move: "submit" }) });
      assert.deepEqual([tools.length, found.structuredContent.apps[0].app, refused.isError, refused.structuredContent.error], [7, "shop", true, "PlaceRefused"]);
      const { version } = client.getServerVersion();
      await client.close();
      return `server version ${version}`;
    });
  } else skip("the official MCP client connects, lists the tools and calls them", "no MCP_SDK");

  // ---- How long it takes. What else this machine does is in it, so its load is told too.
  const timed = [];
  await check("every call is timed", async () => {
    const at = (list, p) => list[Math.min(list.length - 1, Math.floor(list.length * p))];
    const time = async (what, call) => {
      const took = [];
      for (let i = -20; i < ROUNDS; i += 1) {
        const began = performance.now();
        await call(i + 20);
        if (i >= 0) took.push(performance.now() - began);
      }
      took.sort((a, b) => a - b);
      timed.push([what, took]);
    };
    const quiet = { quiet: true };
    const input = { total_cents: 1, internal_margin: 0 };
    const well = async (asked) => { const a = await asked; assert.ok(a.status === 200, a.text); };
    await time("initialize", () => rpc("initialize", { protocolVersion: "2025-06-18" }, quiet));
    await time("ping", () => rpc("ping", undefined, quiet));
    await time("tools/list", () => rpc("tools/list", undefined, quiet));
    await time("whoami", () => does("whoami", {}, quiet));
    await time("find_app", () => does("find_app", { ask: "shop" }, quiet));
    await time("inspect_app, the app", () => does("inspect_app", { app: "shop" }, quiet));
    await time("inspect_app, 50 records", () => does("inspect_app", order({}), quiet));
    await time("inspect_app, one record", () => does("inspect_app", order({ id: "o1" }), quiet));
    await time("  one record, Temper alone", () => well(direct("/automatons/shop/tdata/Order('o1')")));
    await time("use_app, add", (i) => does("use_app", order({ move: "add", id: `t${i}`, input }), quiet));
    await time("  add, Temper alone", (i) => well(direct(`/automatons/shop/tdata/Order('d${i}')/App.create`, { method: "POST", body: input, headers: { "Idempotency-Key": `d${i}` } })));
    await time("use_app, a refused move", () => refuses("PlaceRefused", "use_app", order({ id: "o1", move: "submit" }), quiet));
    for (const [what, took] of timed) console.log(`      ${what.padEnd(28)} p50 ${at(took, 0.5).toFixed(2).padStart(7)} ms   p95 ${at(took, 0.95).toFixed(2).padStart(7)} ms   p99 ${at(took, 0.99).toFixed(2).padStart(7)} ms`);
    return `${ROUNDS} rounds each, one after another, this client's own time in it, load ${os.loadavg()[0].toFixed(1)} on ${os.cpus().length} cores`;
  });
  await check("construct_app, timed", async () => {
    const took = [];
    for (let i = 0; i < 20; i += 1) took.push((await rpc("tools/call", { name: "construct_app", arguments: { temper: SHOP.replace("app shop", `app shop_${i}`) } }, { quiet: true })).ms);
    took.sort((a, b) => a - b);
    return `p50 ${took[10].toFixed(1)} ms, p95 ${took[18].toFixed(1)} ms, 20 apps`;
  });

  // ---- When Temper is gone, and what was said of anyone's token
  await check("with Temper gone a call says so, and says nothing of where it was", async () => {
    await stop(node);
    const said = await refuses("unavailable", "inspect_app", { app: "shop" });
    await refuses("unavailable", "use_app", order({ id: "m0", move: "submit" }));
    assert.ok(!JSON.stringify(said).includes(String(portNode)));
    assert.equal((await rpc("ping")).status, 200);
  });
  await check("no token is in an answer or in a log", async () => {
    const places = [["the answers", heard.join("\n")], ["the connector's log", fs.readFileSync(path.join(DIR, "mcp.log"), "utf8")], ["the node's log", fs.readFileSync(path.join(DIR, "node.log"), "utf8")]];
    // The log is there and holds something, so a token would be found.
    assert.match(places[1][1], /listening on/);
    for (const token of tokens) for (const part of [token, token.split(".")[1], token.split(".")[2]]) for (const [where, text] of places) assert.ok(!text.includes(part), `${where} has a token`);
    return `${tokens.length} tokens, ${places.reduce((n, [, text]) => n + text.length, 0)} characters`;
  });
} catch (err) {
  failed += 1;
  console.log(`FAIL  ${err?.stack ?? err}`);
} finally {
  await Promise.all(running.map(stop));
  if (failed) for (const { name } of running) console.log(`---- ${name}\n${fs.readFileSync(path.join(DIR, `${name}.log`), "utf8").slice(-1_500)}`);
  if (TRANSCRIPT) fs.writeFileSync(TRANSCRIPT, transcript.join("\n"));
  fs.rmSync(DIR, { recursive: true, force: true });
}
console.log(`\n${passed} passed, ${failed} failed, ${skipped} skipped`);
process.exit(failed ? 1 : 0);

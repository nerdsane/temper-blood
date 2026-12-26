#!/usr/bin/env node
// What an automaton is given while it runs, end to end: two temper-blood nodes that share a database, and a gateway in
// front of the second. Each check runs once at the first node and once through the gateway, and what one node writes is
// read from the other. Exits 1 if any check fails, and leaves no process or file behind.
//
//   blood build pkg/serve --release -o /tmp/temper-blood
//   blood build pkg/gateway --release -o /tmp/temper-blood-gateway
//   node scripts/verify_live_capabilities.mjs [temper-blood] [gateway]
//
// The nodes keep their records in SQLite. With TEMPER_PG_URL they keep them in that Postgres, and pg_dump (or PG_DUMP)
// reads it to look for keys.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const [BIN = "/tmp/temper-blood", GATEWAY = "/tmp/temper-blood-gateway"] = process.argv.slice(2);
const PG_URL = process.env.TEMPER_PG_URL ?? "";
const DIR = fs.mkdtempSync(path.join(os.tmpdir(), "temper-live."));
const SECRET = crypto.randomBytes(24).toString("hex");
const MASTER = crypto.randomBytes(32).toString("hex");
const ISSUER = "https://id.example";
/** A run's own names, so that one Postgres takes many runs. */
const RUN = crypto.randomBytes(3).toString("hex");
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

let passed = 0, failed = 0;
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

// ---- The processes

const running = [];
function start(name, bin, args, env = {}) {
  const log = fs.openSync(path.join(DIR, `${name}.log`), "w");
  const child = spawn(bin, args, { cwd: DIR, env: { PATH: process.env.PATH, ...env }, stdio: ["ignore", log, log] });
  child.on("error", (err) => console.log(`${name}: ${err.message}`));
  running.push({ name, child, over: new Promise((done) => child.on("close", done)) });
}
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

/** Every byte that anyone was answered, to look for keys in. */
const heard = [];
async function ask(url, { method = "GET", token, body, headers = {} } = {}) {
  const began = performance.now();
  const answer = await fetch(url, {
    method, signal: AbortSignal.timeout(90_000), body: body === undefined || typeof body === "string" ? body : JSON.stringify(body),
    headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(method === "POST" ? { "Idempotency-Key": crypto.randomUUID() } : {}), ...headers },
  });
  const text = await answer.text();
  heard.push(`${JSON.stringify([...answer.headers])} ${text}`);
  let json = null;
  try { json = JSON.parse(text); } catch { /* a page */ }
  return { status: answer.status, text, json, ms: performance.now() - began, at: performance.now() };
}
function wants(answer, status, code) {
  assert.equal(answer.status, status, `answered ${answer.status}: ${answer.text.slice(0, 500)}`);
  if (code) assert.equal(answer.json?.code, code, answer.text.slice(0, 500));
  return answer.json;
}

function token(claims) {
  const packed = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const signed = `${packed({ alg: "HS256", typ: "JWT" })}.${packed({ aud: "records", iss: ISSUER, exp: Math.floor(Date.now() / 1000) + 900, ...claims })}`;
  return `${signed}.${crypto.createHmac("sha256", SECRET).update(signed).digest("base64url")}`;
}
const RITA = token({ sub: "rita", roles: ["owner"] });
const NED = token({ sub: "ned", roles: ["scribe"] });
/** Kim's one token, which says of no role. */
const KIM = token({ sub: "kim" });

// ---- A door, which remembers the key that each call came with

const doorKeys = [];
const door = http.createServer((req, res) => {
  doorKeys.push(req.headers["x-key-probe-token"] ?? "");
  res.end(JSON.stringify({ score: 98, cost: 0 }));
});

const fixture = (name, called) => fs.readFileSync(path.join(ROOT, `fixtures/${name}.qnt`), "utf8").replace(`module ${name} {`, `module ${called} {`);
const [portA, portB, portGate] = [await freePort(), await freePort(), await freePort()];
const A = `http://127.0.0.1:${portA}`, B = `http://127.0.0.1:${portB}`, GATE = `http://127.0.0.1:${portGate}`;
const WAYS = [
  { way: "node", tag: "direct", at: (app, rest) => `${A}/automatons/${app}${rest}`, api: `${A}/api`, other: B },
  { way: "gateway", tag: "gated", at: (app, rest) => `${GATE}/api/automatons/${app}${rest}`, api: `${GATE}/api`, other: A },
];
const written = { title: "one", mark: 2 };
const note = (id) => `/tdata/Note('${id}')`;

async function run({ way, tag, at, api, other }) {
  const app = `notes_${tag}_${RUN}`, watch = `watch_${tag}_${RUN}`, copy = `copy_${tag}_${RUN}`;
  const source = fixture("notes", app);
  const go = (rest, options) => ask(at(app, rest), options);
  const write = (id, by, base) => ask(base ? `${base}/automatons/${app}${note(id)}/App.write` : at(app, `${note(id)}/App.write`), { method: "POST", token: by, body: written });
  const say = (what) => `${way.padEnd(7)}  ${what}`;
  wants(await ask(`${A}/automatons`, { method: "POST", token: RITA, body: source }), 200);
  await until("the automaton is known", async () => (await go("/tdata/$metadata", { token: RITA })).status === 200);

  // ---- 1. $events
  let tip = 0;
  await check(say("$events starts with what is there, and says what is wrong with a request"), async () => {
    wants(await write("n1", NED), 200);
    const first = wants(await go("/tdata/$events?set=Note", { token: NED }), 200);
    assert.deepEqual(first.rows.map((r) => [r.id, r.position, r.fields.title]), [["n1", 0, "one"]]);
    assert.equal(first.several_actors, true);
    tip = first.after;
    wants(await go("/tdata/$events", { token: NED }), 400, "missing_query_option");
    wants(await go("/tdata/$events?set=Note&after=x", { token: NED }), 400, "bad_query_value");
    wants(await go("/tdata/$events?set=Kite", { token: NED }), 404, "undeclared_set");
    wants(await go("/tdata/$events?set=Note", { token: KIM }), 403);
  });
  await check(say("$events is held, and told at once of a move on this node and on the other"), async () => {
    const took = [];
    for (const [id, base] of [["n2", null], ["n3", other]]) {
      const waits = go(`/tdata/$events?set=Note&after=${tip}`, { token: NED });
      assert.equal(await Promise.race([waits.then(() => "answered"), sleep(400).then(() => "held")]), "held");
      const moved = await write(id, NED, base);
      wants(moved, 200);
      const told = await waits;
      const got = wants(told, 200);
      took.push(Math.max(0, told.at - moved.at));
      assert.deepEqual(got.rows.map((r) => r.id), [id]);
      assert.ok(got.after > tip);
      tip = got.after;
    }
    assert.ok(Math.max(...took) < 1_000, `it took ${took}`);
    return `${took.map((ms) => ms.toFixed(1)).join(" ms and ")} ms after the move was answered`;
  });
  await check(say("$events pages through many changes, with each record once as it is now"), async () => {
    wants(await go(`${note("n2")}/App.seal`, { method: "POST", token: NED, body: {} }), 200);
    let after = 0;
    const seen = [];
    for (let i = 0; i < 9; i += 1) {
      const page = wants(await go(`/tdata/$events?set=Note&after=${after}&$top=1&timeout_ms=0`, { token: NED }), 200);
      if (!page.rows.length) break;
      assert.ok(page.after > after);
      after = page.after;
      seen.push(...page.rows.map((r) => `${r.id} ${r.fields.place}`));
    }
    tip = after;
    assert.deepEqual(seen, ["n1 Open", "n3 Open", "n2 Sealed"]);
  });
  // This goes on beside all that follows, which changes no note of this kind before it is over.
  const quiet = `quiet_${tag}_${RUN}`;
  wants(await ask(`${A}/automatons`, { method: "POST", token: RITA, body: fixture("notes", quiet) }), 200);
  await until("the quiet one is known", async () => (await ask(at(quiet, "/tdata/$metadata"), { token: RITA })).status === 200);
  const longest = ask(at(quiet, "/tdata/$events?set=Note&after=0"), { token: NED });

  // ---- 2. Grants
  await check(say("a grant counts on the very next request of the same token, and on both nodes"), async () => {
    wants(await write("g1", KIM), 403);
    wants(await go("/grants", { method: "POST", token: RITA, body: { subject: "kim", role: "scribe" } }), 200);
    wants(await write("g1", KIM), 200);
    wants(await write("g2", KIM, other), 200);
    const { grants } = wants(await go("/grants", { token: RITA }), 200);
    assert.deepEqual(grants.map((g) => [g.subject, g.issuer, g.kind, g.value, g.expiry_ms]), [["kim", ISSUER, "role", "scribe", null]]);
  });
  await check(say("grants are the owner's to give, and what is wrong with one has a word"), async () => {
    wants(await go("/grants", { method: "POST", token: KIM, body: { subject: "eve", role: "owner" } }), 403, "not_allowed");
    wants(await go("/grants", { token: KIM }), 403, "not_allowed");
    wants(await go("/grants", { method: "POST", token: RITA, body: { subject: "kim", role: "scribe", group: "lefts" } }), 400, "malformed_body");
    wants(await go("/grants", { method: "POST", token: RITA, body: { subject: "kim", role: "boss" } }), 422, "bad_grant");
    wants(await go("/grants", { method: "POST", token: RITA, body: { subject: "kim", role: "scribe" } }), 422, "no_change");
  });
  await check(say("a grant that is taken back or has ended counts no more"), async () => {
    wants(await go("/grants/take", { method: "POST", token: RITA, body: { subject: "kim", role: "scribe" } }), 200);
    wants(await write("g3", KIM), 403);
    wants(await go("/grants/take", { method: "POST", token: RITA, body: { subject: "kim", role: "scribe" } }), 404, "no_such_grant");
    wants(await go("/grants", { method: "POST", token: RITA, body: { subject: "kim", role: "scribe", expiry: Date.now() + 1_200 } }), 200);
    wants(await write("g3", KIM), 200);
    await sleep(1_300);
    wants(await write("g4", KIM), 403);
    assert.deepEqual(wants(await go("/grants", { token: RITA }), 200).grants, []);
  });

  // ---- 3. Asking first
  await check(say("/api/authorize says what each move would come to, in order, and makes none"), async () => {
    const before = (await go(`${note("n1")}/$history`, { token: NED })).text;
    const moves = [
      { set: "Note", id: "n1", action: "seal" }, { set: "Note", id: "z1", action: "write", input: written }, { set: "Note", id: "n2", action: "seal", input: {} },
      { set: "Note", id: "n1", action: "write", input: written }, { set: "Kite", id: "n1", action: "fly" },
    ];
    const said = wants(await ask(`${api}/authorize`, { method: "POST", token: NED, body: { app, moves } }), 200);
    assert.deepEqual(said.answers.map((a) => [a.id, a.allowed, a.position, a.refusal?.code ?? ""]), [["n1", true, 0, ""], ["z1", true, null, ""], ["n2", false, 1, "wrong_status"], ["n1", false, 0, "record_exists"], ["n1", false, null, "undeclared_set"]]);
    const eve = wants(await ask(`${api}/authorize`, { method: "POST", token: KIM, body: { app, moves } }), 200);
    assert.ok(eve.answers.every((a) => a.allowed === false));
    assert.equal((await go(`${note("n1")}/$history`, { token: NED })).text, before);
    wants(await go(note("z1"), { token: NED }), 404);
    wants(await ask(`${api}/authorize`, { method: "POST", token: NED, body: { app, moves: [], as: "rita" } }), 400, "malformed_body");
    wants(await ask(`${api}/authorize`, { method: "POST", token: NED, body: { app, moves: Array(65).fill(moves[0]) } }), 400, "too_many_asks");
    assert.deepEqual(wants(await ask(`${api}/authorize`, { method: "POST", token: NED, body: { app, moves: [] } }), 200).answers, []);
    return `caller ${said.caller}`;
  });

  // ---- 4. Keys
  const canaries = [`CANARY-${tag}-one-${crypto.randomBytes(8).toString("hex")}`, `CANARY-${tag}-two-${crypto.randomBytes(8).toString("hex")}`];
  await check(say("a key is written by its version, is what the door gets from then on, and is told to nobody"), async () => {
    wants(await ask(`${A}/automatons`, { method: "POST", token: RITA, body: fixture("watchloop", watch).replaceAll("WaitFor(seconds(5))", "WaitFor(millis(300))") }), 200);
    await until("the watchloop is known", async () => (await ask(at(watch, "/tdata/$metadata"), { token: RITA })).status === 200);
    const key = (version, body, { method = "POST", by = RITA } = {}) => ask(at(watch, "/vault/probe_token"), { method, token: by, body, headers: version === null ? {} : { "x-temper-vault-version": String(version) } });
    wants(await key(7, canaries[0], { by: KIM }), 403, "not_allowed");
    assert.equal(wants(await key(0, canaries[0]), 200).version, 1);
    wants(await ask(at(watch, "/tdata/Probe('p')/App.create"), { method: "POST", token: RITA, body: { title: "api", budget: 100_000, max_retries: 2 } }), 200);
    await until("a call with the first key", async () => doorKeys.includes(canaries[0]));
    assert.equal(wants(await key(0, canaries[1]), 409, "stale_version").current, 1);
    wants(await key(null, canaries[1]), 400);
    assert.equal(wants(await key(1, canaries[1]), 200).version, 2);
    await until("a call with the second key", async () => doorKeys.includes(canaries[1]));
    const from = doorKeys.length;
    await until("more calls", async () => doorKeys.length > from + 1);
    assert.ok(!doorKeys.slice(from + 1).includes(canaries[0]), "the first key went out again");
    const listed = wants(await ask(at(watch, "/vault"), { token: RITA }), 200);
    assert.deepEqual(listed.keys.map((k) => Object.keys(k).join()), ["handle,version,updated_at"]);
    wants(await ask(at(watch, "/vault"), { token: KIM }), 403, "not_allowed");
    assert.equal(wants(await key(2, undefined, { method: "DELETE" }), 200).version, 3);
    await sleep(700);
    const gone = doorKeys.length;
    await sleep(900);
    assert.ok(!doorKeys.slice(gone).some((k) => k.includes("CANARY")), "a key that is gone went out");
    for (const rest of ["/openapi", "/sheet", "/versions", "/grants", "/webhooks", "/policies/temporal", "/tdata/$events?set=Probe", "/tdata/Probe('p')/$history"]) {
      const target = way === "node" && rest === "/openapi" ? "/openapi.json" : rest;
      wants(await ask(at(watch, target), { token: RITA }), 200);
    }
    return `${doorKeys.length} calls at the door`;
  });

  // ---- 5 and 6. Versions, and another one like it
  await check(say("an owner rewinds to an older version, which is the next one, and none is lost"), async () => {
    const next = source.replace("{ ...t, place: Sealed }", "{ ...t, place: Sealed, mark: 0 }");
    assert.notEqual(next, source);
    wants(await go("/evolve", { method: "POST", token: RITA, body: { base_version: 1, source: next } }), 200);
    wants(await go("/surface", { method: "POST", token: RITA, body: "<p>notes</p>", headers: { "Content-Type": "text/html" } }), 200);
    wants(await go("/versions", { token: NED }), 403);
    wants(await go("/rewind", { method: "POST", token: NED, body: { target_version: 1 } }), 403);
    wants(await go("/rewind", { method: "POST", token: RITA, body: { target_version: 9 } }), 404, "no_such_version");
    const back = wants(await go("/rewind", { method: "POST", token: RITA, body: { target_version: 1 } }), 200);
    assert.equal(back.version, 3);
    const all = wants(await go("/versions", { token: RITA }), 200);
    assert.deepEqual([all.ok, all.automaton, all.current_version, all.versions.map((v) => v.version)], [true, app, 3, [1, 2, 3]]);
    assert.equal(all.versions[2].bundle_hash, all.versions[0].bundle_hash);
    assert.equal(back.bundle_hash, all.versions[0].bundle_hash);
    assert.deepEqual(all.versions.map((v) => v.source), [source, next, source]);
    // Records go on, by the older rule again.
    wants(await go(`${note("n1")}/App.seal`, { method: "POST", token: NED, body: {} }), 200);
    assert.equal(wants(await go(note("n1"), { token: NED }), 200).fields.mark, 2);
  });
  await check(say("an owner replicates it with its page, and nothing else goes along"), async () => {
    wants(await go("/replicate", { method: "POST", token: NED, body: { new_name: copy } }), 403);
    wants(await go("/replicate", { method: "POST", token: RITA, body: { new_name: "no name" } }), 400, "bad_name");
    wants(await go("/replicate", { method: "POST", token: RITA, body: { new_name: app } }), 409);
    const made = wants(await go("/replicate", { method: "POST", token: RITA, body: { new_name: copy } }), 200);
    assert.deepEqual([made.app, made.version], [copy, 1]);
    await until("the copy is known", async () => (await ask(at(copy, "/tdata/$metadata"), { token: RITA })).status === 200);
    assert.equal((await ask(at(copy, "/surface"))).text, "<p>notes</p>");
    wants(await ask(at(copy, note("n1")), { token: NED }), 404);
    wants(await ask(at(copy, `${note("c1")}/App.write`), { method: "POST", token: NED, body: written }), 200);
    wants(await go(note("c1"), { token: NED }), 404);
    assert.equal(wants(await ask(at(copy, "/versions"), { token: RITA }), 200).current_version, 1);
    if (way === "gateway") {
      const row = (await ask(`${GATE}/api/automatons`)).json.automatons.find((a) => a.name === copy);
      assert.equal(row?.ui, `/apps/${copy}/ui/`);
    }
  });

  await check(say("live rules and webhooks are added, listed and taken away"), async () => {
    const forbids = 'forbid person on Note move [write] when temporal count(write, same_caller, within 10m) >= 1';
    const rule = wants(await go("/policies/temporal", { method: "POST", token: RITA, body: { id: "calm", statement: forbids } }), 200);
    assert.ok(JSON.stringify(rule).includes("calm"));
    wants(await write("r1", NED), 403);
    wants(await go("/policies/temporal", { token: RITA }), 200);
    wants(await go("/policies/temporal/calm", { method: "DELETE", token: RITA }), 200);
    wants(await write("r1", NED), 200);
    wants(await go("/webhooks", { token: RITA }), 200);
    wants(await go("/webhooks/none", { method: "DELETE", token: RITA }), 404);
  });

  await check(say("$events with nothing to tell is a 200 after its whole minute"), async () => {
    const got = await longest;
    assert.deepEqual(wants(got, 200), { rows: [], after: 0, several_actors: true });
    assert.ok(got.ms > 59_000 && got.ms < 65_000, `after ${got.ms} ms`);
    return `${(got.ms / 1000).toFixed(1)} s`;
  });
  return canaries;
}

try {
  await new Promise((done) => door.listen(0, "127.0.0.1", done));
  const env = { TEMPER_JWT_SECRET: SECRET, TEMPER_JWT_AUDIENCE: "records", TEMPER_VAULT_MASTER_KEY: MASTER, ...(PG_URL ? { TEMPER_PG_URL: PG_URL } : {}) };
  for (const [name, port] of [["a", portA], ["b", portB]]) {
    start(name, BIN, ["serve", "--node", name, "--port", String(port), ...(PG_URL ? [] : ["--sql-dir", path.join(DIR, "sql")]), "--door-override", `target_health=http://127.0.0.1:${door.address().port}`], env);
    await until(`node ${name}`, async () => (await fetch(`http://127.0.0.1:${port}/health`)).ok);
  }
  start("gateway", GATEWAY, ["serve", "--temper", B, "--issuer", GATE, "--listen", `127.0.0.1:${portGate}`, "--dynamic"]);
  await until("the gateway", async () => (await fetch(`${GATE}/healthz`)).ok);
  console.log(`${BIN} at ${A} and ${B} over ${PG_URL ? "Postgres" : "SQLite"}, ${GATEWAY} at ${GATE}\n`);

  const canaries = (await Promise.all(WAYS.map(run))).flat();

  await check("no key is in an answer, a log or the database", async () => {
    const places = [["the answers", Buffer.from(heard.join("\n"))]];
    for (const name of ["a", "b", "gateway"]) places.push([`${name}'s log`, fs.readFileSync(path.join(DIR, `${name}.log`))]);
    if (PG_URL) {
      places.push(["the dump", execFileSync(process.env.PG_DUMP ?? "pg_dump", ["--inserts", PG_URL], { maxBuffer: 1 << 30 })]);
    } else {
      for (const name of fs.readdirSync(path.join(DIR, "sql"))) places.push([name, fs.readFileSync(path.join(DIR, "sql", name))]);
    }
    // The names of keys are in there, so the keys would be found.
    assert.ok(places.slice(4).some(([, bytes]) => bytes.includes("probe_token")));
    for (const key of [...canaries, MASTER]) {
      for (const form of [key, Buffer.from(key).toString("hex"), Buffer.from(key).toString("base64url"), Buffer.from(key).toString("base64")]) {
        for (const [where, bytes] of places) assert.ok(!bytes.includes(form), `${where} has a key`);
      }
    }
    return `${places.length} places, ${places.reduce((n, [, bytes]) => n + bytes.length, 0)} bytes`;
  });
} catch (err) {
  failed += 1;
  console.log(`FAIL  ${err?.stack ?? err}`);
} finally {
  for (const { child } of running) child.kill("SIGTERM");
  await Promise.all(running.map((one) => Promise.race([one.over, sleep(5_000).then(() => one.child.kill("SIGKILL"))])));
  door.closeAllConnections();
  door.close();
  if (failed) for (const { name } of running) console.log(`---- ${name}\n${fs.readFileSync(path.join(DIR, `${name}.log`), "utf8").slice(-1_500)}`);
  fs.rmSync(DIR, { recursive: true, force: true });
}
console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);

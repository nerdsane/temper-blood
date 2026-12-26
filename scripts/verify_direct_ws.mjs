#!/usr/bin/env node
// The WebSocket of `temper-blood` itself, end to end: real nodes, real tokens, real sockets, and no gateway anywhere.
// Exits 1 if any check fails, and leaves no process or file behind. It takes about a minute, most of it waiting for a
// socket that never answers to be cut off.
//
//   blood build pkg/serve --release -o bin/temper-blood
//   node scripts/verify_direct_ws.mjs [temper-blood]
//
// It runs one node on SQLite, and then two nodes on one Postgres, where what one does has to reach the sockets of the
// other by LISTEN/NOTIFY. TEMPER_PG_URL names that Postgres. Without it a throwaway one is started from PG_BIN, the PATH
// or Homebrew, and if there is none the run says so and exits 1.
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
const BIN = path.resolve(process.argv[2] ?? path.join(ROOT, "bin/temper-blood"));
const DIR = fs.mkdtempSync(path.join(os.tmpdir(), "temper-ws."));
const SECRET = crypto.randomBytes(24).toString("hex");
const RUN = crypto.randomBytes(3).toString("hex");
const MOVES = 50;
/** What a push may take. */
const PUSH_MS = 20;
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

let passed = 0, failed = 0;
async function check(what, body) {
  try {
    const note = await body();
    passed += 1;
    console.log(`PASS  ${what}${note ? `\n        ${note}` : ""}`);
  } catch (err) {
    failed += 1;
    console.log(`FAIL  ${what}\n        ${String(err?.message ?? err).split("\n").join("\n        ")}`);
  }
}

// ---- Processes

const running = [];
function start(name, bin, args, env = {}) {
  const log = path.join(DIR, `${name}.log`);
  const fd = fs.openSync(log, "w");
  const child = spawn(bin, args, { cwd: DIR, env: { PATH: process.env.PATH, ...env }, stdio: ["ignore", fd, fd] });
  fs.closeSync(fd);
  const one = { name, bin, child, log, over: new Promise((done) => { child.on("close", done); child.on("error", done); }) };
  running.push(one);
  return one;
}
async function stop(one, signal = "SIGKILL") { one.child.kill(signal); await one.over; }
const freePort = () => new Promise((done) => {
  const server = net.createServer().listen(0, "127.0.0.1", () => { const { port } = server.address(); server.close(() => done(port)); });
});
async function until(what, ask, within = 15_000) {
  for (const end = Date.now() + within; Date.now() < end; await sleep(20)) {
    const found = await ask().catch(() => null);
    if (found) return found;
  }
  throw new Error(`${what}: not within ${within} ms`);
}
async function node(name, database) {
  const port = await freePort();
  const one = start(name, BIN, ["serve", "--node", name, "--port", String(port), ...database.args], { TEMPER_JWT_SECRET: SECRET, TEMPER_JWT_AUDIENCE: "records", TEMPER_VAULT_MASTER_KEY: "ab".repeat(32), ...database.env });
  await until(`${name} answers`, async () => (await fetch(`http://127.0.0.1:${port}/health`)).ok).catch((err) => { throw new Error(`${err.message}\n${fs.readFileSync(one.log, "utf8")}`); });
  return { ...one, port, at: `http://127.0.0.1:${port}`, ws: `ws://127.0.0.1:${port}` };
}

/** A Postgres for this run, or `null` if there is none to be had. */
async function postgres() {
  if (process.env.TEMPER_PG_URL) return process.env.TEMPER_PG_URL;
  const dirs = [process.env.PG_BIN, ...(process.env.PATH ?? "").split(":"), "/opt/homebrew/opt/postgresql@17/bin", "/opt/homebrew/opt/postgresql@16/bin"];
  const bin = dirs.find((dir) => dir && fs.existsSync(path.join(dir, "initdb")) && fs.existsSync(path.join(dir, "postgres")));
  if (!bin) return null;
  const data = path.join(DIR, "pg");
  const env = { PATH: process.env.PATH, LC_ALL: "C" };
  execFileSync(path.join(bin, "initdb"), ["-D", data, "-U", "temper", "--auth=trust", "--encoding=UTF8", "--no-sync"], { env, stdio: "ignore" });
  const port = await freePort();
  start("postgres", path.join(bin, "postgres"), ["-D", data, "-p", String(port), "-c", "listen_addresses=127.0.0.1", "-c", "unix_socket_directories="], env);
  await until("Postgres answers", async () => { execFileSync(path.join(bin, "createdb"), ["-h", "127.0.0.1", "-p", String(port), "-U", "temper", "temper"], { env, stdio: "ignore" }); return true; });
  return `postgres://temper@127.0.0.1:${port}/temper?sslmode=disable`;
}

// ---- Tokens and requests

function token(claims, secret = SECRET) {
  const packed = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const signed = `${packed({ alg: "HS256", typ: "JWT" })}.${packed({ aud: "records", exp: Math.floor(Date.now() / 1000) + 900, ...claims })}`;
  return `${signed}.${crypto.createHmac("sha256", secret).update(signed).digest("base64url")}`;
}
const RITA = token({ sub: "rita", roles: ["owner"] });
const NED = token({ sub: "ned", roles: ["scribe"] });
/** Reads `mark` of a note and nothing else. */
const OLA = token({ sub: "ola", groups: ["others"] });
/** A good token of someone the policy lets read nothing. */
const EVE = token({ sub: "eve", roles: ["owner"] });
const FORGED = token({ sub: "ned", roles: ["scribe"] }, "not the secret of this node");

/** Not `fetch`: in Node 26 one that comes a few milliseconds after the last takes half a second, whatever the server. */
const agent = new http.Agent({ keepAlive: true });
function ask(url, { method = "POST", by = NED, body = "" } = {}) {
  const sent = typeof body === "string" ? body : JSON.stringify(body);
  return new Promise((done, fail) => {
    const began = performance.now();
    const headers = { Authorization: `Bearer ${by}`, "Content-Length": Buffer.byteLength(sent), ...(method === "POST" ? { "Idempotency-Key": crypto.randomUUID() } : {}) };
    const req = http.request(url, { method, agent, headers }, (res) => {
      let text = "";
      res.on("data", (d) => { text += d; });
      res.on("end", () => {
        const ended = performance.now();
        if (res.statusCode === 200) done({ json: JSON.parse(text), began, ended });
        else fail(new Error(`${method} ${url} answered ${res.statusCode}: ${text.slice(0, 500)}`));
      });
    });
    req.on("error", fail);
    req.end(sent);
  });
}
const move = (at, app, id, name, body = {}) => ask(`${at}/apps/${app}/tdata/Note('${id}')/App.${name}`, { body });

/** Node's own WebSocket client. It can't come back once it is closed, so one that hears of two versions never was. */
class Client {
  heard = []; closed = null; waiting = [];
  constructor(url) {
    this.ws = new WebSocket(url);
    this.ws.onmessage = ({ data }) => this.put({ ...JSON.parse(data), got: performance.now() });
    this.over = new Promise((done) => { this.ws.onclose = ({ code, reason }) => { this.closed = { code, reason, got: performance.now() }; this.put({ type: "closed" }); done(this.closed); }; });
    this.ws.onerror = () => {};
  }
  put(message) { this.heard.push(message); for (const look of [...this.waiting]) look(); }
  /** The first message that `is` this one, among those there are and those to come. */
  find(what, is, within = 5_000) {
    return new Promise((done, fail) => {
      const look = () => {
        const found = this.heard.find(is);
        if (!found && !this.closed) return;
        clearTimeout(timer);
        this.waiting = this.waiting.filter((w) => w !== look);
        if (found) done(found); else fail(new Error(`${what}: the socket was closed with ${JSON.stringify(this.closed)}`));
      };
      const timer = setTimeout(() => { this.waiting = this.waiting.filter((w) => w !== look); fail(new Error(`${what}: not within ${within} ms. Heard ${JSON.stringify(this.heard.slice(-3))}`)); }, within);
      this.waiting.push(look);
      look();
    });
  }
  get isOpen() { return this.ws.readyState === WebSocket.OPEN && this.closed === null; }
}
const socketUrl = (n, app, by) => `${n.ws}/apps/${app}/ws${by ? `?token=${by}` : ""}`;
async function open(n, app, by) {
  const c = new Client(socketUrl(n, app, by));
  const hello = await c.find("HELLO", (m) => m.type === "HELLO");
  return { c, hello };
}

/** Ask for a WebSocket by hand, and see whether the answer is a status or an upgrade. */
function handshake(n, url, headers = {}) {
  const key = crypto.randomBytes(16).toString("base64");
  return new Promise((done, fail) => {
    const req = http.request(`${n.at}${url}`, { agent: false, headers: { Connection: "Upgrade", Upgrade: "websocket", "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": key, ...headers } });
    req.on("upgrade", (res, socket, head) => done({ upgraded: true, status: res.statusCode, key, accept: res.headers["sec-websocket-accept"], socket, head }));
    req.on("response", (res) => { let text = ""; res.on("data", (d) => { text += d; }); res.on("end", () => done({ upgraded: false, status: res.statusCode, headers: res.headers, text })); });
    req.on("error", fail);
    req.end();
  });
}

/** A socket spoken to in frames, for what Node's client keeps to itself. */
async function raw(n, app, by) {
  const { upgraded, socket, head } = await handshake(n, `/apps/${app}/ws`, { Authorization: `Bearer ${by}` });
  assert.ok(upgraded);
  let rest = Buffer.from(head);
  const frames = [];
  const read = (d) => {
    rest = Buffer.concat([rest, d]);
    for (;;) {
      if (rest.length < 2) return;
      let [size, start] = [rest[1] & 0x7f, 2];
      if (size === 126) { if (rest.length < 4) return; size = rest.readUInt16BE(2); start = 4; }
      if (rest.length < start + size) return;
      frames.push({ opcode: rest[0] & 0x0f, data: rest.subarray(start, start + size), got: performance.now() });
      rest = rest.subarray(start + size);
    }
  };
  read(Buffer.alloc(0));
  socket.on("data", read);
  socket.on("error", () => {});
  const over = new Promise((done) => socket.on("close", () => done(performance.now())));
  const send = (opcode, data = Buffer.alloc(0), first = 0x80 | opcode) => {
    const mask = crypto.randomBytes(4);
    const size = data.length < 126 ? Buffer.from([0x80 | data.length]) : Buffer.from([0x80 | 126, data.length >> 8, data.length & 0xff]);
    socket.write(Buffer.concat([Buffer.from([first]), size, mask, data.map((b, i) => b ^ mask[i % 4])]));
  };
  const frame = (what, opcode, within = 5_000) => until(what, async () => frames.find((f) => f.opcode === opcode), within);
  return { socket, frames, send, frame, over };
}
const codeOf = (frame) => frame.data.readUInt16BE(0);

// ---- The automaton and its next versions

const V1 = fs.readFileSync(path.join(ROOT, "fixtures/notes.qnt"), "utf8");
function changed(source, pairs) {
  for (const [from, to] of pairs) { assert.equal(source.split(from).length, 2, `the fixture has no one place that says ${from}`); source = source.replace(from, to); }
  return source;
}
/** A move that version 1 does not have. */
const V2 = changed(V1, [
  [`{ name: "seal", from: Statuses([Open]) },`, `{ name: "seal", from: Statuses([Open]) },\n    { name: "unseal", from: Statuses([Sealed]) },`],
  [`  pure def is_open(`, `  pure def unseal_guard(t: Row, i: NoInput, c: Ctx): bool = true\n  pure def unseal_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, place: Open }, follow: [] }\n\n  pure def is_open(`],
  [`moves: ["seal"]`, `moves: ["seal", "unseal"]`],
]);
/** Those who read only `mark` may read nothing any more. */
const V3 = changed(V2, [[`    { decide: Permit, who: InGroup("others"), what: ReadsOf({ record: "Note", fields: OnlyFields(["mark"]) }), when: Always },\n`, ""]]);
const named = (source, app) => changed(source, [["module notes {", `module ${app} {`]]);

const spread = (all) => { const s = [...all].sort((a, b) => a - b); const at = (p) => s[Math.min(s.length - 1, Math.floor(s.length * p))]; return { p50: at(0.5), p95: at(0.95), max: s[s.length - 1] }; };
const inMs = ({ p50, p95, max }) => `median ${p50.toFixed(2)} ms, p95 ${p95.toFixed(2)} ms, max ${max.toFixed(2)} ms`;

/** The files and sockets a process has open. */
const openFiles = (one) => execFileSync("lsof", ["-n", "-P", "-p", String(one.child.pid)], { encoding: "utf8" }).trim().split("\n").length - 1;

/** `here` has the sockets, and `there` gets the requests. They may be one node. */
async function run(tag, here, there) {
  const app = `notes_${tag}_${RUN}`;
  const say = (what) => `[${tag}] ${what}`;
  await ask(`${there.at}/automatons`, { by: RITA, body: named(V1, app) });
  await until("the automaton is known", async () => (await fetch(`${here.at}/apps/${app}/openapi.json`)).ok);
  const evolve = (base, source) => ask(`${there.at}/apps/${app}/evolve`, { by: RITA, body: { base_version: base, source: named(source, app) } });

  await check(say("the instrument: a good token does get an upgrade, in the header and in the query"), async () => {
    for (const [url, headers] of [[`/apps/${app}/ws`, { Authorization: `Bearer ${NED}` }], [`/apps/${app}/ws?token=${NED}`, {}], [`/automatons/${app}/ws?token=${NED}`, {}]]) {
      const got = await handshake(here, url, headers);
      assert.ok(got.upgraded && got.status === 101, `${url.split("?")[0]} answered ${got.status}`);
      assert.equal(got.accept, crypto.createHash("sha1").update(`${got.key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest("base64"));
      got.socket.destroy();
    }
  });
  for (const [what, by, status] of [["(a) no token", null, 401], ["(b) a bad signature", FORGED, 401], ["(c) a role that may read nothing", EVE, 403], ["    a token that has expired", token({ sub: "ned", roles: ["scribe"], exp: 1_000 }), 401]]) {
    await check(say(`${what} is turned away with ${status} before any upgrade`), async () => {
      const seen = [];
      for (const [url, headers] of [[`/apps/${app}/ws`, by ? { Authorization: `Bearer ${by}` } : {}], [`/apps/${app}/ws${by ? `?token=${by}` : ""}`, {}]]) {
        const got = await handshake(here, url, headers);
        assert.equal(got.upgraded, false, "it was upgraded");
        assert.equal(got.status, status, got.text);
        assert.equal(got.headers["sec-websocket-accept"], undefined);
        seen.push(`HTTP ${got.status} ${JSON.parse(got.text).why}`);
      }
      const c = new Client(socketUrl(here, app, by));
      await c.over;
      assert.ok(!c.heard.some((m) => m.type !== "closed"), "it was told something");
      return seen[0];
    });
  }
  await check(say("no automaton is a 404, and a plain GET a 426 that says how"), async () => {
    assert.equal((await handshake(here, `/apps/nobodys_${RUN}/ws?token=${NED}`)).status, 404);
    const plain = await fetch(`${here.at}/apps/${app}/ws`, { headers: { Authorization: `Bearer ${NED}` } });
    assert.equal(plain.status, 426);
    assert.equal(plain.headers.get("sec-websocket-version"), "13");
  });

  // This one says nothing from here on, not even to pings, and is looked at last.
  const began = performance.now();
  const mute = await raw(here, app, NED);
  const { c: ned, hello } = await open(here, app, NED);
  const { c: ola } = await open(here, app, OLA);
  await check(say("HELLO says which version it is"), async () => { assert.deepEqual([hello.app, hello.version, hello.surface_version], [app, 1, 0]); });

  await check(say(`RECORD is pushed for each of ${MOVES} moves, in under ${PUSH_MS} ms from when the move is answered`), async () => {
    const [sent, answered] = [[], []];
    for (let i = 0; i < MOVES; i += 1) {
      const done = await move(there.at, app, `n${i}`, "write", { title: `t${i}`, mark: i });
      const told = await ned.find(`RECORD n${i}`, (m) => m.type === "RECORD" && m.id === `n${i}`);
      assert.deepEqual([told.app, told.record, told.move, told.status, told.seq, told.fields.title, told.fields.mark, told.fields.writer], [app, "Note", "write", "Open", 1, `t${i}`, i, "ned"]);
      sent.push(told.got - done.began);
      answered.push(told.got - done.ended);
      await sleep(5);
    }
    // A move is answered once it is committed, so the first of these is the push and the second has the disk in it too.
    const under = (all) => `${all.filter((ms) => ms < PUSH_MS).length} of ${MOVES} under ${PUSH_MS} ms`;
    const note = `from the move's answer to RECORD: ${inMs(spread(answered))}; ${under(answered)}\n        from sending the move to RECORD:   ${inMs(spread(sent))}; ${under(sent)}`;
    assert.ok(spread(answered).p95 < PUSH_MS, note);
    return note;
  });
  await check(say("each socket is told only what its caller may read"), async () => {
    const told = await ola.find("RECORD n7", (m) => m.id === "n7");
    assert.equal(told.status, null);
    assert.deepEqual(told.fields, { mark: 7 });
  });

  await check(say("version 2 is pushed as EVOLVED on the same socket, which goes on to hear of a move only version 2 has"), async () => {
    const done = await evolve(1, V2);
    assert.equal(done.json.version, 2);
    const told = await ned.find("EVOLVED 2", (m) => m.type === "EVOLVED" && m.version === 2);
    assert.equal(told.bundle_hash, done.json.bundle_hash);
    assert.notEqual(told.bundle_hash, hello.bundle_hash);
    await move(there.at, app, "n1", "seal");
    await move(there.at, app, "n1", "unseal");
    const after = await ned.find("RECORD of unseal", (m) => m.move === "unseal");
    assert.deepEqual([after.id, after.seq, after.status], ["n1", 3, "Open"]);
    assert.ok(ned.isOpen && ola.isOpen, "a socket was closed");
    assert.equal(ned.heard.filter((m) => m.type === "HELLO").length, 1);
    return `${(told.got - done.ended).toFixed(2)} ms after the deploy was answered; the socket is still open, with one HELLO in all`;
  });
  await check(say("a new page is pushed as EVOLVED too"), async () => {
    const done = await ask(`${there.at}/apps/${app}/surface`, { by: RITA, body: "<!doctype html><p>two" });
    const told = await ned.find("EVOLVED with a page", (m) => m.type === "EVOLVED" && m.surface_version === 1);
    assert.equal(told.version, 2);
    return `${(told.got - done.ended).toFixed(2)} ms after it was answered`;
  });
  await check(say("version 3 takes a reader's rights away: that socket is closed with 1008, and the other hears EVOLVED"), async () => {
    await evolve(2, V3);
    await ned.find("EVOLVED 3", (m) => m.type === "EVOLVED" && m.version === 3);
    const closed = await Promise.race([ola.over, sleep(5_000)]);
    assert.equal(closed?.code, 1008, JSON.stringify(closed));
    assert.ok(!ola.heard.some((m) => m.version === 3), "it was told of version 3");
    assert.ok(ned.isOpen);
  });

  await check(say("a ping has its pong, by the protocol and as a message, and a close its close"), async () => {
    const r = await raw(here, app, NED);
    r.send(0x9, Buffer.from("beat"));
    assert.equal((await r.frame("a pong", 0xa)).data.toString(), "beat");
    r.send(0x8, Buffer.from([0x03, 0xe8]));
    assert.equal(codeOf(await r.frame("a close", 0x8)), 1000);
    await r.over;
    ned.ws.send(`{"type":"PING"}`);
    await ned.find("PONG", (m) => m.type === "PONG");
  });
  await check(say("a frame that is too long is refused by its length alone, and one that is not masked ends it too"), async () => {
    const big = await raw(here, app, NED);
    big.socket.write(Buffer.from([0x81, 0xff, 0, 0, 0, 0, 0xff, 0, 0, 0]));
    assert.equal(codeOf(await big.frame("a close", 0x8)), 1009);
    const bare = await raw(here, app, NED);
    bare.socket.write(Buffer.from([0x81, 0x02, 0x6f, 0x6b]));
    assert.equal(codeOf(await bare.frame("a close", 0x8)), 1002);
    big.socket.destroy(); bare.socket.destroy();
  });
  await check(say("a socket ends with the token it came with"), async () => {
    const { c } = await open(here, app, token({ sub: "ned", roles: ["scribe"], exp: Math.floor(Date.now() / 1000) + 2 }));
    const closed = await Promise.race([c.over, sleep(6_000)]);
    assert.equal(closed?.code, 1008, JSON.stringify(closed));
  });
  await check(say("100 sockets that are closed, cut off or reset leave no file open"), async () => {
    const before = openFiles(here);
    const [polite, rude] = [[], []];
    for (let i = 0; i < 50; i += 1) { polite.push((await open(here, app, NED)).c); rude.push(await raw(here, app, NED)); }
    const during = openFiles(here);
    assert.ok(during >= before + 100, `${before} files, then ${during}`);
    for (const c of polite) c.ws.close();
    rude.forEach((r, i) => { if (i % 2) r.socket.destroy(); else r.socket.resetAndDestroy(); });
    const codes = new Set((await Promise.all(polite.map((c) => c.over))).map((c) => c.code));
    // A connection that `fetch` keeps for its next request may go in the meantime, so it may be fewer.
    const after = await until("the files are closed", async () => { const n = openFiles(here); return n <= before && n; });
    return `${before} files before, ${during} with them open, ${after} after; the polite ones were closed with ${[...codes]}`;
  });

  await check(say("one that never answers is pinged, and then cut off"), async () => {
    const ping = await mute.frame("a ping", 0x9, 20_000);
    const cut = await Promise.race([mute.over, sleep(60_000)]);
    assert.ok(cut, "it is still open");
    assert.ok(ned.isOpen, "the one that answers was cut off as well");
    return `pinged after ${((ping.got - began) / 1_000).toFixed(1)} s, cut off after ${((cut - began) / 1_000).toFixed(1)} s; a client that answers pings stayed`;
  });
  await check(say("retiring the automaton closes its sockets with 4410"), async () => {
    await ask(`${there.at}/apps/${app}`, { method: "DELETE", by: RITA });
    const closed = await Promise.race([ned.over, sleep(5_000)]);
    assert.equal(closed?.code, 4410, JSON.stringify(closed));
  });
}

try {
  console.log(`${BIN}\nsha256 ${crypto.createHash("sha256").update(fs.readFileSync(BIN)).digest("hex")}\n`);
  const only = await node("solo", { args: ["--sql-dir", path.join(DIR, "sql")] });
  await run("sqlite", only, only);
  await stop(only);

  const url = await postgres();
  await check("[postgres] there is a Postgres to run two nodes on", async () => { assert.ok(url, "set TEMPER_PG_URL or PG_BIN"); });
  if (url) {
    const database = { args: [], env: { TEMPER_PG_URL: url } };
    const [a, b] = [await node("a", database), await node("b", database)];
    // The words of the other node are heard on a connection of its own, which takes a moment to open.
    await sleep(500);
    await run("postgres", b, a);
  }
  await check("nothing ran but temper-blood and its database", async () => {
    const ran = [...new Set(running.map((r) => path.basename(r.bin)))];
    assert.deepEqual(ran.filter((name) => name !== "postgres"), [path.basename(BIN)]);
    return `started: ${running.map((r) => `${r.name} (${path.basename(r.bin)})`).join(", ")}`;
  });
  for (const r of running.filter((one) => one.bin === BIN)) {
    const said = fs.readFileSync(r.log, "utf8").trim().split("\n").slice(1);
    if (said.length) console.log(`\n${r.name} also said:\n  ${said.join("\n  ")}`);
  }
} catch (err) {
  failed += 1;
  console.log(`FAIL  the run ended early\n        ${err?.stack ?? err}`);
} finally {
  // Postgres goes last, and by the signal on which it stops at once with its own processes.
  for (const r of [...running].reverse()) await stop(r, r.name === "postgres" ? "SIGQUIT" : "SIGKILL");
  fs.rmSync(DIR, { recursive: true, force: true });
}
console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);

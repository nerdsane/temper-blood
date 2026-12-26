#!/usr/bin/env node
// Native UniKon end to end: a temper-blood node and its gateway with --dynamic, and two people, Alice and Bob, who
// stay on the same sockets while automatons are born, refused, evolved and given pages around them. The sources and
// changes are the ones the UI offers. Everyone deploys and dresses with the token they signed in for, and Temper keeps
// every page. Exits 1 if any check fails, and leaves no process or file behind.
//
//   blood build pkg/serve --release -o /tmp/temper-blood
//   blood build pkg/gateway --release -o /tmp/temper-blood-gateway
//   node scripts/test_native_unikon_live.mjs [temper-blood] [gateway]
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const [BIN = "/tmp/temper-blood", GATEWAY = "/tmp/temper-blood-gateway"] = process.argv.slice(2);
const UI = path.join(ROOT, "apps/unikon/ui");
const { addBrokenCredit, addCheers, nameTemplate } = await import(pathToFileURL(path.join(UI, "quint.js")).href);
const read = (...parts) => fs.readFileSync(path.join(ROOT, "apps/unikon", ...parts), "utf8");
const UNIKON = read("unikon.qnt");
const CHILD = "team_counter";
const CHILD_SOURCE = nameTemplate(read("ui/templates/counter.qnt"), CHILD);

const DIR = fs.mkdtempSync(path.join(os.tmpdir(), "native-unikon."));
const OPERATOR = crypto.randomBytes(24).toString("hex");
const SECRET = crypto.randomBytes(24).toString("hex");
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

// ---- The two processes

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

const temperPort = await freePort();
const gatePort = await freePort();
const TEMPER = `http://127.0.0.1:${temperPort}`;
const GATE = `http://127.0.0.1:${gatePort}`;
const KEY_FILE = path.join(DIR, "public.pem");

async function ask(url, { method = "GET", token, body, headers = {}, redirect = "manual" } = {}) {
  const answer = await fetch(url, {
    method, redirect, signal: AbortSignal.timeout(60_000),
    headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(body === undefined ? {} : { "Content-Type": typeof body === "string" ? "text/html; charset=utf-8" : "application/json" }), ...headers },
    body: body === undefined ? undefined : typeof body === "string" ? body : JSON.stringify(body),
  });
  const text = await answer.text();
  let said = text;
  try { said = JSON.parse(text); } catch { /* a page */ }
  return { status: answer.status, headers: answer.headers, said, text };
}
const api = (rest = "", options) => ask(`${GATE}/api/automatons${rest}`, options);
const list = async () => (await api()).said.automatons;
const wants = (answer, status) => assert.equal(answer.status, status, `answered ${answer.status}: ${answer.text.slice(0, 600)}`);

/** A token of the operator's own, for the changes that UniKon's policy leaves to its owner. */
function ownerToken() {
  const packed = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const signed = `${packed({ alg: "HS256", typ: "JWT" })}.${packed({ aud: "records", sub: "owner", roles: ["owner"], exp: Math.floor(Date.now() / 1000) + 600 })}`;
  return `${signed}.${crypto.createHmac("sha256", SECRET).update(signed).digest("base64url")}`;
}

// ---- A person's socket. It never opens again by itself, so whatever it hears, it hears on the one it had.

class Line {
  constructor(who, app, record, id, token, paths = "apps") {
    Object.assign(this, { who, app, record, id, heard: [], closes: 0, n: 0 });
    this.socket = new WebSocket(`${GATE.replace("http", "ws")}/${paths}/${app}/ws/${record}/${id}?token=${token}`);
    this.socket.onmessage = (event) => this.heard.push({ ...JSON.parse(event.data), at: performance.now() });
    this.socket.onclose = () => { this.closes += 1; };
    this.opened = new Promise((done, fail) => { this.socket.onopen = done; this.socket.onerror = () => fail(new Error(`${who} can't open ${app}/${record}`)); });
  }
  async hears(what, fits, from = 0, within = 5_000) {
    for (const end = performance.now() + within; performance.now() < end; await sleep(1)) {
      const found = this.heard.slice(from).find(fits);
      if (found) return found;
    }
    throw new Error(`${this.who} did not hear ${what}. Heard: ${JSON.stringify(this.heard.slice(from)).slice(0, 600)}`);
  }
  async move(move, input = {}) {
    const commandId = `${this.who}-${this.app}-${(this.n += 1)}`.replaceAll(/[^\w-]/g, "").padEnd(8, "0");
    const from = this.heard.length;
    this.socket.send(JSON.stringify({ type: "MOVE", commandId, move, input }));
    const answer = await this.hears(`the answer to ${move}`, (m) => m.commandId === commandId, from);
    assert.equal(answer.type, "ACK", `${move}: ${JSON.stringify(answer)}`);
    return answer.result;
  }
  fields() { return this.heard.findLast((m) => m.type === "SNAPSHOT")?.data?.fields; }
}
const lines = [];
async function join(who, app, record, id, token, paths) {
  const line = new Line(who, app, record, id, token, paths);
  lines.push(line);
  await line.opened;
  await line.hears("its first snapshot", (m) => m.type === "SNAPSHOT");
  return line;
}

/** `from` moves, and `to` has it on its socket: how long after the move was sent. */
async function reaches(from, to, move, input, shows) {
  const heard = to.heard.length;
  const sent = performance.now();
  await from.move(move, input);
  const seen = await to.hears(`what ${from.who} did`, (m) => m.type === "SNAPSHOT" && m.data && shows(m.data.fields), heard);
  return seen.at - sent;
}

async function proveIt() {
  start("gateway", GATEWAY, ["serve", "--temper", TEMPER, "--issuer", GATE, "--listen", `127.0.0.1:${gatePort}`, "--dynamic", "--allow-constructor",
    "--ui", `unikon=${UI}`, "--presence", "unikon/Workspace=join_room,leave_room", "--pubkey-out", KEY_FILE]);
  const key = await until("the gateway's public key", async () => fs.readFileSync(KEY_FILE, "utf8"));
  fs.mkdirSync(path.join(DIR, "sql"));
  start("temper", BIN, ["serve", "--node", "n1", "--port", String(temperPort), "--sql-dir", path.join(DIR, "sql")],
    { TEMPER_JWT_ES256_PUBLIC_KEY: key, TEMPER_JWT_AUDIENCE: "records", TEMPER_JWT_SECRET: SECRET, TEMPER_AUTH_TOKEN: OPERATOR });
  await until("Temper", async () => (await ask(`${TEMPER}/status`)).status === 200);

  console.log("\nThe gateway finds what Temper runs");
  await check("Temper starts with no automaton at all", async () => assert.deepEqual(await list(), []));
  await check("UniKon is admitted, and the running gateway serves it with no --app", async () => {
    wants(await ask(`${TEMPER}/automatons`, { method: "POST", token: OPERATOR, body: { source: UNIKON } }), 200);
    const all = await list();
    assert.deepEqual(all.map((a) => [a.name, a.version, a.ui]), [["unikon", 1, "/apps/unikon/ui/"]]);
  });
  await check("the UI is at /, /apps/unikon/ui/ and /automatons/unikon/ui/", async () => {
    const root = await ask(`${GATE}/`, { redirect: "follow" });
    for (const page of [root, await ask(`${GATE}/apps/unikon/ui/`), await ask(`${GATE}/automatons/unikon/ui/`)]) {
      wants(page, 200);
      assert.equal(page.text, read("ui/index.html"));
    }
    for (const file of ["app.js", "net.js", "shape.js", "quint.js", "app.css", "icon.svg", "templates/counter.qnt", "templates/page.html"]) {
      const got = await ask(`${GATE}/apps/unikon/ui/${file}`);
      wants(got, 200);
      assert.equal(got.text, read("ui", file));
    }
  });
  await check("an automaton nobody has made is a 404", async () => {
    wants(await ask(`${GATE}/apps/nobody/auth/guest`, { method: "POST" }), 404);
    wants(await api("/nobody/openapi"), 404);
  });

  console.log("\nAlice and Bob in one room");
  const signIn = async (paths) => (await ask(`${GATE}/${paths}/unikon/auth/guest`, { method: "POST" })).said;
  const alice = await signIn("apps");
  const bob = await signIn("automatons");
  const roomA = await join("Alice", "unikon", "Workspace", "main", alice.token, "apps");
  const roomB = await join("Bob", "unikon", "Workspace", "main", bob.token, "automatons");
  await check("both are in Workspace('main')", async () => {
    assert.notEqual(alice.subject, bob.subject);
    await roomA.move("open_workspace", { title: "Main room", name: "Alice" });
    await roomB.move("join_room", { name: "Bob" });
    await roomA.hears("that Bob is in", (m) => m.type === "SNAPSHOT" && JSON.stringify(m.data?.fields.p_name ?? "").includes("Bob"));
  });
  await check("a pulse of either reaches the other in under 100 ms", async () => {
    const took = [];
    for (let n = 1; n <= 10; n += 1) {
      const [from, to] = n % 2 ? [roomA, roomB] : [roomB, roomA];
      took.push(await reaches(from, to, "post_pulse", { summary: `pulse ${n}` }, (f) => f.last_move_summary === `pulse ${n}`));
    }
    assert.ok(Math.max(...took) < 100, `took ${took.map((t) => t.toFixed(1)).join(", ")} ms`);
    return `Alice's first ${took[0].toFixed(1)} ms, slowest of 10 ${Math.max(...took).toFixed(1)} ms`;
  });

  console.log("\nAlice makes a new automaton");
  await check("nobody makes one without signing in", async () => {
    const answer = await api("", { method: "POST", body: { source: CHILD_SOURCE } });
    wants(answer, 401);
    assert.deepEqual((await list()).map((a) => a.name), ["unikon"]);
  });
  await check("she spawns it with one POST, and it is in the directory at once", async () => {
    const born = await api("", { method: "POST", token: alice.token, body: { source: CHILD_SOURCE } });
    wants(born, 200);
    assert.deepEqual([born.said.app, born.said.version], [CHILD, 1]);
    assert.ok((await list()).some((a) => a.name === CHILD && a.version === 1));
    return `proved and live in ${Math.round(born.said.admit_ms)} ms`;
  });
  const childA = await join("Alice", CHILD, "Counter", "main", alice.token, "automatons");
  const childB = await join("Bob", CHILD, "Counter", "main", bob.token, "apps");
  await check("it takes live moves from both, on sockets and over REST", async () => {
    await childA.move("open", { title: "Team count" });
    const took = await reaches(childB, childA, "add", { amount: 5 }, (f) => f.count === 5);
    wants(await api(`/${CHILD}/tdata/Counter('main')/App.add`, { method: "POST", token: bob.token, body: { amount: 2 }, headers: { "Idempotency-Key": "rest-add-1" } }), 200);
    wants(await api(`/${CHILD}/tdata/Counter('main')/App.add`, { method: "POST", token: bob.token, body: { amount: 2 }, headers: { "Idempotency-Key": "rest-add-1" } }), 200);
    const row = await api(`/${CHILD}/tdata/Counter('main')`, { token: alice.token });
    assert.equal(row.said.fields.count, 7, "the same Idempotency-Key moves once");
    await childA.hears("7", (m) => m.type === "SNAPSHOT" && m.data?.fields.count === 7);
    return `reached the other in ${took.toFixed(1)} ms`;
  });

  console.log("\nA change that breaks a rule");
  const broken = addBrokenCredit(CHILD_SOURCE);
  await check("it is refused with the very run that breaks it", async () => {
    const no = await api(`/${CHILD}/evolve`, { method: "POST", token: alice.token, body: { base_version: 1, source: broken.source } });
    wants(no, 422);
    const { counterexample: c } = no.said;
    assert.ok(c.trace.length > 0);
    assert.match(JSON.stringify(c), /never_negative/);
    console.log(`      ${c.sentence} Broken by: ${c.trace.map((s) => s.move).join(" -> ")}`);
    return c.rule;
  });
  await check("the automaton and every socket are as they were", async () => {
    await sleep(2_000);
    assert.equal((await list()).find((a) => a.name === CHILD).version, 1);
    assert.equal(lines.reduce((sum, l) => sum + l.closes, 0), 0);
    assert.ok(!lines.some((l) => l.heard.some((m) => m.type === "EVOLVED")), "nobody hears of a change that was refused");
    await reaches(childA, childB, "add", { amount: 1 }, (f) => f.count === 8);
  });

  console.log("\nA change that holds, while both have it open");
  const cheers = addCheers(CHILD_SOURCE);
  const heardBefore = [childA, childB].map((l) => l.heard.length);
  await check("v2 is proved and live, and both hear EVOLVED on the sockets they had", async () => {
    const sent = performance.now();
    const yes = await api(`/${CHILD}/evolve`, { method: "POST", token: alice.token, body: { base_version: 1, source: cheers.source } });
    wants(yes, 200);
    const waits = [];
    for (const [k, line] of [childA, childB].entries()) {
      const { at, ...said } = await line.hears("EVOLVED", (m) => m.type === "EVOLVED", heardBefore[k]);
      assert.deepEqual(said, { type: "EVOLVED", automaton: CHILD, version: 2, bundle_hash: yes.said.bundle_hash, surface_version: 0 });
      waits.push(at - sent);
    }
    return `${Math.max(...waits).toFixed(0)} ms from asking to both knowing, ${Math.round(yes.said.admit_ms)} ms of it proof`;
  });
  await check(`both make the new move ${cheers.move} at once, and the count is kept`, async () => {
    await reaches(childA, childB, cheers.move, {}, (f) => f[cheers.field] === 1 && f.count === 8);
    await reaches(childB, childA, cheers.move, {}, (f) => f[cheers.field] === 2 && f.count === 8);
    assert.ok((await api(`/${CHILD}/openapi`)).text.includes(`App.${cheers.move}`));
  });
  await check("a change made from v1 by someone who missed v2 is a 409", async () =>
    wants(await api(`/${CHILD}/evolve`, { method: "POST", token: bob.token, body: { base_version: 1, source: cheers.source } }), 409));
  await check("its page is new, live, and both hear of that too", async () => {
    wants(await ask(`${GATE}/apps/${CHILD}/ui/`), 404);
    for (const version of [1, 2]) {
      const from = [childA, childB].map((l) => l.heard.length);
      const html = `${nameTemplate(read("ui/templates/page.html"), CHILD).replaceAll("record_name", "Counter")}<!-- ${version} -->`;
      wants(await api(`/${CHILD}/surface`, { method: "POST", token: alice.token, body: html }), 200);
      for (const [k, line] of [childA, childB].entries()) {
        const said = await line.hears("the new page", (m) => m.type === "EVOLVED", from[k]);
        assert.deepEqual([said.version, said.surface_version], [2, version]);
      }
      const page = await ask(`${GATE}/apps/${CHILD}/ui/`);
      wants(page, 200);
      assert.equal(page.text, html);
      assert.match(page.headers.get("content-type"), /text\/html/);
    }
    assert.equal((await list()).find((a) => a.name === CHILD).ui, `/apps/${CHILD}/ui/`);
  });
  await check("Temper says who may give an automaton a page, and the gateway doesn't", async () => {
    wants(await api(`/${CHILD}/surface`, { method: "POST", body: "<p>nobody's" }), 401);
    wants(await api("/unikon/surface", { method: "POST", token: alice.token, body: "<p>a guest's" }), 403);
    assert.equal((await list()).find((a) => a.name === CHILD).surface_version, 2);
  });
  await check("the page is Temper's: it has it itself, and so does a gateway that has just started", async () => {
    const [own, kept] = [await ask(`${TEMPER}/automatons/${CHILD}/surface`), await ask(`${GATE}/apps/${CHILD}/ui/`)];
    wants(own, 200);
    assert.deepEqual([own.headers.get("x-temper-surface-version"), own.text], ["2", kept.text]);
    const port = await freePort();
    start("gateway2", GATEWAY, ["serve", "--temper", TEMPER, "--issuer", GATE, "--listen", `127.0.0.1:${port}`, "--dynamic"]);
    const page = await until("the page at the other gateway", async () => { const got = await ask(`http://127.0.0.1:${port}/apps/${CHILD}/ui/`); return got.status === 200 && got; });
    assert.equal(page.text, kept.text);
    assert.deepEqual(fs.readdirSync(DIR).sort(), ["gateway.log", "gateway2.log", "public.pem", "sql", "temper.log"], "no gateway wrote anything but its key and its log");
  });

  console.log("\nUniKon changes itself, with both in its room");
  const next = addCheers(UNIKON, "Workspace");
  await check("a guest may not change UniKon", async () =>
    wants(await api("/unikon/evolve", { method: "POST", token: alice.token, body: { base_version: 1, source: next.source } }), 403));
  await check("its owner may: both hear it in the room and make the new move there", async () => {
    const from = [roomA, roomB].map((l) => l.heard.length);
    wants(await api("/unikon/evolve", { method: "POST", token: ownerToken(), body: { base_version: 1, source: next.source } }), 200);
    for (const [k, line] of [roomA, roomB].entries()) {
      const said = await line.hears("EVOLVED", (m) => m.type === "EVOLVED", from[k]);
      assert.deepEqual([said.automaton, said.version], ["unikon", 2]);
    }
    await reaches(roomA, roomB, next.move, {}, (f) => f[next.field] === 1 && f.move_count === 10);
    await reaches(roomB, roomA, next.move, {}, (f) => f[next.field] === 2);
  });

  await check("no socket closed at any time", async () => {
    assert.ok(lines.every((l) => l.closes === 0 && l.socket.readyState === WebSocket.OPEN), lines.map((l) => `${l.who} ${l.app}: ${l.closes}`).join(", "));
    return `${lines.length} sockets, 0 closes`;
  });
}

try {
  await proveIt();
} catch (err) {
  failed += 1;
  console.log(`FAIL  the run stopped: ${err.stack}`);
} finally {
  for (const line of lines) line.socket.close();
  for (const { child } of running) child.kill("SIGTERM");
  for (const { name, child, over } of running) {
    const late = setTimeout(() => { console.log(`${name} did not stop, so it was killed`); child.kill("SIGKILL"); }, 5_000);
    await over;
    clearTimeout(late);
  }
  if (failed) for (const { name } of running) console.log(`\n${name}.log\n${fs.readFileSync(path.join(DIR, `${name}.log`), "utf8").slice(-3_000)}`);
  fs.rmSync(DIR, { recursive: true, force: true });
}
console.log(`\n${failed ? "FAILED" : "OK"}: ${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);

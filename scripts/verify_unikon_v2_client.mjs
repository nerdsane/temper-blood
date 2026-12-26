#!/usr/bin/env node
// Run UniKon's own client code against a live temper-blood node: katagami's v2.ts is imported as it is, describes
// fixtures/bloody_temper.qnt from the node, turns UniKon's paths into this node's, and reads its answers back. Then
// a game gateway's long polls, and callers proved by ES256 tokens that Node signs. Exits 1 if any check fails.
//
//   blood build pkg/serve --release -o /tmp/temper-blood
//   node scripts/verify_unikon_v2_client.mjs [binary]
//
// Needs Node 23.6 or later, which runs TypeScript, and katagami beside this checkout or at KATAGAMI_DIR.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const BIN = process.argv[2] ?? "/tmp/temper-blood";
const V2_TS = path.join(process.env.KATAGAMI_DIR ?? path.join(ROOT, "..", "katagami"), "ui/src/lib/apps/v2.ts");
const { fromPlaces, keyOf, placesNotHeld, shapeOf, v1Answer, v1Refusal, v2Lacks, v2Path } = await import(pathToFileURL(V2_TS).href);

const DIR = fs.mkdtempSync(path.join(os.tmpdir(), "temper-unikon."));
const APP = "blood_temper";
const NS = "A7bloodtemper"; // what UniKon calls this app's things: `<NS>Waves`, `<NS>.Plan`
const AUDIENCE = `https://unikon.dev/temper-t0123456789ab/app-${APP}`;
/** Below this an answer did not wait out the node's five seconds, however busy this machine's disk is. */
const SOON = 2_500;
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

let failed = 0, passed = 0;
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

// ---- Tokens

const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "prime256v1" });
const stranger = crypto.generateKeyPairSync("ec", { namedCurve: "prime256v1" }).privateKey;
const PEM = publicKey.export({ type: "spki", format: "pem" });
const jwk = publicKey.export({ format: "jwk" });
const POINT = `04${Buffer.from(jwk.x, "base64url").toString("hex")}${Buffer.from(jwk.y, "base64url").toString("hex")}`;
const HS_SECRET = "a shared secret";
const packed = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
const now = () => Math.floor(Date.now() / 1000);

/** A token with these claims, `iss`, `aud` and `exp` filled in, as UniKon's issueV2Credential signs one. */
function es256(claims, key = privateKey) {
  const signed = `${packed({ alg: "ES256", kid: "k1" })}.${packed({ iss: "https://unikon.dev", aud: AUDIENCE, iat: now(), exp: now() + 300, ...claims })}`;
  return `${signed}.${crypto.sign("sha256", Buffer.from(signed), { key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
}
function hs256(claims, secret) {
  const signed = `${packed({ alg: "HS256", typ: "JWT" })}.${packed({ aud: AUDIENCE, exp: now() + 300, ...claims })}`;
  return `${signed}.${crypto.createHmac("sha256", secret).update(signed).digest("base64url")}`;
}
const OWNER = es256({ sub: "rita", roles: ["owner"] });
const PERSON = es256({ sub: "ada" });
const DESK = es256({ sub: "rita", client_id: "report-desk", agent_kind: "report_desk" });

// ---- The node

const nodes = [];
async function start(name, env) {
  const log = fs.openSync(path.join(DIR, `${name}.log`), "w");
  const keep = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith("TEMPER_")));
  const child = spawn(BIN, ["serve", "--node", name, "--port", "0", "--sql-dir", path.join(DIR, `${name}-sql`)], { env: { ...keep, ...env }, stdio: ["ignore", log, log] });
  nodes.push(child);
  child.on("error", (err) => fs.appendFileSync(path.join(DIR, `${name}.log`), String(err)));
  for (let i = 0; i < 100; i += 1) {
    const at = /serves (http:\/\/[\d.:]+)/.exec(fs.readFileSync(path.join(DIR, `${name}.log`), "utf8"))?.[1];
    if (at) return at;
    if (child.exitCode !== null) break;
    await sleep(50);
  }
  throw new Error(`${BIN} did not start: ${fs.readFileSync(path.join(DIR, `${name}.log`), "utf8")}`);
}

let NODE = "";
async function call(method, at, { token = OWNER, body, headers = {}, node = NODE } = {}) {
  const began = performance.now();
  const res = await fetch(`${node}${at}`, {
    method,
    headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(method === "POST" ? { "Idempotency-Key": crypto.randomUUID() } : {}), ...headers },
    body: body === undefined || typeof body === "string" ? body : JSON.stringify(body),
    signal: AbortSignal.timeout(20_000),
  });
  const text = await res.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* a text answer */ }
  return { status: res.status, text, json, ms: performance.now() - began };
}

// ---- UniKon's calls, as its kernel.ts sendV2 makes them with v2.ts

let shape = {};
async function read(v1, options) {
  const asked = v2Path({ app: APP }, NS, shape, v1);
  assert.equal(v2Lacks(shape, asked), false, `v2.ts finds ${asked.path} in the shape`);
  const res = await call("GET", asked.path, options);
  assert.equal(res.status, 200, `${asked.path}: ${res.text}`);
  return v1Answer(res.json, shape[asked.set], asked.id);
}
async function move(v1, body, options = {}) {
  const asked = v2Path({ app: APP }, NS, shape, v1);
  assert.equal(v2Lacks(shape, asked), false, `v2.ts finds ${asked.path} in the shape`);
  return { asked, res: await call("POST", asked.path, { ...options, body, headers: { "Idempotency-Key": crypto.randomUUID() } }) };
}
/** Make a move and read the record as it left it, with a read that waits for the move's own position. */
async function act(v1, body, options) {
  const { asked, res } = await move(v1, body, options);
  assert.equal(res.status, 200, `${asked.path}: ${res.text}`);
  assert.ok(Number.isInteger(res.json.position) && res.json.position >= 0, `the move's position: ${res.text}`);
  assert.equal(res.json.position + 1, res.json.event_seq);
  const after = await call("GET", asked.path.replace(/\/App\.\w+$/, ""), { ...options, headers: { "x-temper-min-position": String(res.json.position) } });
  assert.equal(after.status, 200, after.text);
  assert.ok(after.ms < SOON, `a read of what was just written took ${after.ms.toFixed(0)} ms`);
  return v1Answer(after.json, shape[asked.set], asked.id);
}
/** V1 writes a quote in an id twice. */
const wave = (id) => `/tdata/${NS}Waves('${keyOf(id)}')`;
const plan = (title, order) => ({ title, wave_order: order, owner_label: "kim", headline: `${title} headline`, summary: "" });
const NUMBERS = { headline: "done", summary: "s", repo_ref: "4c0260f", tests_passed: 57, states_proved: 453, lines_of_blood: 7477 };

try {
  NODE = await start("a", { TEMPER_JWT_ES256_PUBLIC_KEY: PEM, TEMPER_JWT_SECRET: HS_SECRET, TEMPER_JWT_AUDIENCE: AUDIENCE });
  console.log(`${BIN} at ${NODE}\n${V2_TS}\n`);

  console.log("---- 1. Admission");
  await check("POST /apps admits bloody_temper.qnt for an ES256 caller, and for nobody without a token", async () => {
    const source = fs.readFileSync(path.join(ROOT, "fixtures/bloody_temper.qnt"), "utf8");
    assert.equal((await call("POST", "/apps", { token: "", body: source })).status, 401);
    const res = await call("POST", "/apps", { body: source });
    assert.equal(res.status, 200, res.text);
    assert.equal(res.json.app, APP);
    return `bundle ${res.json.bundle_hash}`;
  });

  console.log("---- 2. The shape, by fromPlaces and shapeOf");
  await check("Wave and Dispatch have the status, places, moves and row the source declares", async () => {
    const api = await call("GET", `/apps/${APP}/openapi.json`);
    const sheet = await call("GET", `/apps/${APP}/$sheet`);
    const from = fromPlaces(sheet.json.lines);
    assert.deepEqual(from, { Wave: ["Queued", "Paused", "Running", "Shipped"], Dispatch: ["Live", "Pinned", "Archived"] });
    shape = shapeOf(api.json, from);
    assert.deepEqual(shape, {
      Wave: {
        status: "phase", places: ["Queued", "Running", "Shipped", "Paused"],
        moves: { Plan: "plan", Begin: "begin", UpdateProgress: "update_progress", Ship: "ship", Pause: "pause", Reopen: "reopen" },
        row: ["id", "created", "updated", "phase", "title", "wave_order", "owner_label", "headline", "summary", "repo_ref", "tests_passed", "states_proved", "lines_of_blood"],
      },
      Dispatch: {
        status: "status", places: ["Live", "Pinned", "Archived"],
        moves: { Publish: "publish", Revise: "revise", Pin: "pin", Unpin: "unpin", AddNote: "add_note", Archive: "archive", Restore: "restore" },
        row: ["id", "created", "updated", "status", "seq", "title", "wave_label", "tag", "lead", "body", "metric_line", "commit_ref", "author_note"],
      },
    });
    const one = api.json.paths["/tdata/Wave('{id}')"].get.responses["200"].content["application/json"].schema;
    assert.equal(one["x-temper-status"], "phase");
    const input = api.json.paths["/tdata/Wave('{id}')/App.plan"].post.requestBody.content["application/json"].schema;
    assert.deepEqual(Object.fromEntries(Object.entries(input.properties).map(([name, s]) => [name, s.type])), { title: "string", wave_order: "integer", owner_label: "string", headline: "string", summary: "string" });
  });
  await check("a list, a set and a map among a record's fields are described as such (dispatch_queue.qnt)", async () => {
    const made = await call("POST", "/apps", { body: fs.readFileSync(path.join(ROOT, "fixtures/dispatch_queue.qnt"), "utf8") });
    assert.equal(made.status, 200, made.text);
    const api = (await call("GET", `/apps/${made.json.app}/openapi.json`)).json;
    const fields = api.paths["/tdata/Queue('{id}')"].get.responses["200"].content["application/json"].schema.properties;
    assert.deepEqual([fields.pending.type, fields.pending.items, fields.pending.uniqueItems], ["array", { type: "string" }, undefined]);
    assert.deepEqual([fields.workers.type, fields.workers.items, fields.workers.uniqueItems], ["array", { type: "string" }, true]);
    assert.deepEqual([fields.load.type, fields.load.additionalProperties.type], ["object", "integer"]);
  });

  console.log("---- 3. UniKon's paths, and answers it reads");
  await check("Wave.Plan and Wave.Begin leave V1 rows with status, id and times", async () => {
    const planned = await act(`${wave("w-1")}/${NS}.Plan`, plan("Wire", 1));
    assert.equal(planned.entity_id, "w-1");
    assert.equal(planned.status, "Queued");
    assert.equal(planned.title, "Wire");
    assert.ok(Math.abs(Date.parse(planned.first_event_at) - Date.now()) < 5_000, planned.first_event_at);
    const begun = await act(`${wave("w-1")}/${NS}.Begin`, {});
    assert.equal(begun.status, "Running");
    assert.equal(begun.first_event_at, planned.first_event_at);
    assert.ok(begun.last_event_at >= planned.last_event_at);
    assert.deepEqual(await read(wave("w-1")), begun);
  });
  await check("a move whose name has an underscore, made by a program for a person", async () => {
    assert.equal((await act(`${wave("w-1")}/${NS}.UpdateProgress`, NUMBERS, { token: DESK })).tests_passed, 57);
  });
  await check("Dispatch.Publish and AddNote", async () => {
    const at = `/tdata/${NS}Dispatchs('d-1')`;
    const row = await act(`${at}/${NS}.Publish`, { seq: 1, title: "t", wave_label: "w", tag: "note", lead: "l", body: "b", metric_line: "", commit_ref: "" });
    assert.deepEqual([row.entity_id, row.status, row.seq, row.author_note], ["d-1", "Live", 1, ""]);
    assert.equal((await act(`${at}/${NS}.AddNote`, { author_note: "seen" })).author_note, "seen");
  });
  await check("an id with a quote, a slash, a space and an é in it", async () => {
    const id = "it's a/b é";
    assert.equal((await act(`${wave(id.replace(/'/g, "''"))}/${NS}.Plan`, plan("Odd", 9))).entity_id, id);
  });
  await check("lists by $filter, $orderby, $top, $select and the next page", async () => {
    for (const n of [2, 3, 4]) await act(`${wave(`w-${n}`)}/${NS}.Plan`, plan(`Wave ${n}`, n));
    const list = `/tdata/${NS}Waves?$filter=${encodeURIComponent("status eq 'Queued'")}&$orderby=${encodeURIComponent("last_event_at desc")}&$top=2`;
    const first = await read(`${list}&$count=true`);
    assert.deepEqual(first.value.map((row) => [row.entity_id, row.status]), [["w-4", "Queued"], ["w-3", "Queued"]]);
    assert.equal(first["@odata.count"], 4);
    const token = /\$skiptoken=(.+)$/.exec(first["@odata.nextLink"])[1];
    const second = await read(`${list}&$skiptoken=${encodeURIComponent(token)}`);
    assert.deepEqual(second.value.map((row) => row.entity_id), ["w-2", "it's a/b é"]);
    assert.equal(second["@odata.nextLink"], undefined);
    // v2.ts passes on every name of these but `last_event_agent_type`, which V1 never had.
    const who = (end) => ["at", "by", "for", "via"].map((name) => `${end}_event_${name}`);
    const oldest = await read(`/tdata/${NS}Waves?$orderby=first_event_at%20asc&$top=1&$select=entity_id,status,title,last_event_via`);
    assert.deepEqual(Object.keys(oldest.value[0]).filter((name) => !name.startsWith("@")).sort(), ["created", "entity_id", "first_event_agent_type", ...who("first"), ...who("last"), "phase", "status", "title", "updated"]);
    assert.equal((await read(`/tdata/${NS}Waves?$filter=${encodeURIComponent("title eq 'Wave 3' and wave_order eq 3")}`)).value.length, 1);
    assert.deepEqual(placesNotHeld("$filter=status eq 'Posted'", shape.Wave), ["Posted"]);
  });
  await check("a record's history is V1's events, oldest first, from any end of it", async () => {
    await act(`${wave("w-1")}/${NS}.Ship`, NUMBERS);
    const story = `/observe/entities/${NS}Wave/w-1/history`;
    const all = (await read(story)).events;
    assert.deepEqual(all.map((e) => [e.action, e.from_state, e.to_state]), [["Plan", "", "Queued"], ["Begin", "Queued", "Running"], ["UpdateProgress", "Running", "Running"], ["Ship", "Running", "Shipped"]]);
    for (const e of all) assert.ok(Math.abs(Date.parse(e.timestamp) - Date.now()) < 60_000, e.timestamp);
    assert.deepEqual((await read(`${story}?limit=2`)).events.map((e) => e.action), ["UpdateProgress", "Ship"]);
    assert.equal((await read(`${story}?limit=1000`)).events.length, 4);
    const raw = (await call("GET", `/apps/${APP}/tdata/Wave('w-1')/$history?$top=1`)).json;
    assert.deepEqual(Object.keys(raw.moves[0]), ["position", "action", "time", "via", "by", "for", "agent_type", "fields"]);
    assert.deepEqual([raw.moves.length, raw.moves[0].position, raw.moves[0].action, raw.moves[0].fields.phase], [1, 3, "ship", "Shipped"]);
    assert.equal((await call("GET", `/apps/${APP}/tdata/Wave('w-1')/$history`, { token: "" })).status, 403);
  });

  console.log("---- 4. Refusals, by v1Refusal");
  await check("a guard's refusal in the app's own words", async () => {
    const { res } = await move(`${wave("w-9")}/${NS}.Plan`, plan("", 1));
    assert.equal(res.status, 422);
    assert.deepEqual(v1Refusal(res.text), { code: "guard", message: "guard: A wave needs a title.", why: "A wave needs a title.", from: [] });
    return v1Refusal(res.text).message;
  });
  await check("a move from the wrong place says where it works from", async () => {
    const { res } = await move(`${wave("w-2")}/${NS}.Pause`, {});
    const said = v1Refusal(res.text);
    assert.deepEqual([res.status, said.code, said.from], [409, "wrong_status", ["Running"]]);
    return said.message;
  });
  await check("a person who is no owner may read and not move", async () => {
    assert.equal((await read(wave("w-2"), { token: PERSON })).title, "Wave 2");
    const { res } = await move(`${wave("w-2")}/${NS}.Begin`, {}, { token: PERSON });
    assert.deepEqual([res.status, v1Refusal(res.text).code], [403, "not_allowed"]);
  });

  console.log("---- 5. x-temper-min-position");
  const at = (id) => `/apps/${APP}/tdata/Wave('${id}')`;
  const from = (position) => ({ "x-temper-min-position": String(position) });
  await check("a gateway's poll for the next position wakes on the move that reaches it", async () => {
    const last = (await call("GET", at("w-2"))).json.position;
    assert.equal(last, 0);
    let woken = 0;
    const poll = call("GET", at("w-2"), { headers: from(last + 1) }).then((res) => { woken = performance.now(); return res; });
    await sleep(700);
    assert.equal(woken, 0, "it answered before anything moved");
    const beside = await call("GET", "/health");
    assert.ok(beside.ms < SOON && woken === 0, `another request took ${beside.ms.toFixed(0)} ms beside it`);
    const moved = await call("POST", `${at("w-2")}/App.begin`, { body: {} });
    const done = performance.now();
    const res = await poll;
    assert.equal(moved.json.position, last + 1);
    assert.deepEqual([res.status, res.json.position, res.json.event_seq, res.json.fields.phase], [200, last + 1, last + 2, "Running"]);
    assert.ok(woken - done < SOON, `it woke ${(woken - done).toFixed(0)} ms after the move`);
    return `held ${res.ms.toFixed(0)} ms, woke ${(woken - done).toFixed(1)} ms after the move's own answer`;
  });
  await check("a poll for a record that is not there yet wakes when it is made", async () => {
    const poll = call("GET", at("w-new"), { headers: from(0) });
    await sleep(400);
    await call("POST", `${at("w-new")}/App.plan`, { body: plan("New", 5) });
    const res = await poll;
    assert.deepEqual([res.status, res.json.position], [200, 0]);
    assert.ok(res.ms >= 390 && res.ms < SOON, `${res.ms} ms`);
  });
  await check("fifty polls wake on one move, and requests go on beside them", async () => {
    const polls = Array.from({ length: 50 }, () => call("GET", at("w-3"), { headers: from(1) }));
    await sleep(300);
    await call("POST", `${at("w-3")}/App.begin`, { body: {} });
    const done = performance.now();
    for (const res of await Promise.all(polls)) assert.deepEqual([res.status, res.json.position], [200, 1]);
    return `all within ${(performance.now() - done).toFixed(0)} ms`;
  });
  await check("a position already reached is answered at once, and one that never comes after the wait", async () => {
    const res = await call("GET", at("w-2"), { headers: from(1) });
    assert.ok(res.status === 200 && res.ms < SOON, `${res.status} in ${res.ms} ms`);
    const [never, none] = await Promise.all([call("GET", at("w-2"), { headers: from(99) }), call("GET", at("w-none"), { headers: from(0) })]);
    assert.deepEqual([never.status, never.json.position, none.status], [200, 1, 404]);
    for (const late of [never, none]) assert.ok(late.ms > 4_500 && late.ms < 5_000 + SOON, `${late.ms} ms`);
    assert.equal((await call("GET", at("w-2"), { headers: from("soon") })).status, 400);
    return `after ${never.ms.toFixed(0)} ms`;
  });

  console.log("---- 6. ES256");
  await check("a caller's token is good, and by headers alone nobody is anyone", async () => {
    assert.equal((await call("GET", at("w-1"), { token: PERSON })).status, 200);
    assert.equal((await call("GET", at("w-1"), { token: "", headers: { "X-Caller-Person": "rita", "X-Caller-Role": "owner" } })).status, 403);
  });
  await check("tampered, expired, misdirected and foreign tokens are 401", async () => {
    const [head, body, sig] = OWNER.split(".");
    const raw = Buffer.from(sig, "base64url");
    raw[40] ^= 1;
    const as = {
      "a changed signature": `${head}.${body}.${raw.toString("base64url")}`,
      "changed claims": `${head}.${packed({ sub: "eve", roles: ["owner"], aud: AUDIENCE, exp: now() + 300 })}.${sig}`,
      "no signature": `${head}.${body}.`,
      "a DER signature": `${head}.${body}.${crypto.sign("sha256", Buffer.from(`${head}.${body}`), privateKey).toString("base64url")}`,
      "another key": es256({ sub: "rita", roles: ["owner"] }, stranger),
      "an expired one": es256({ sub: "rita", exp: now() - 1 }),
      "another audience": es256({ sub: "rita", aud: "https://unikon.dev/temper-other" }),
      "alg none": `${packed({ alg: "none" })}.${body}.`,
      "HS256 with the public PEM as its secret": hs256({ sub: "rita", roles: ["owner"] }, PEM),
      "HS256 with the public point as its secret": hs256({ sub: "rita", roles: ["owner"] }, Buffer.from(POINT, "hex")),
    };
    const codes = { "an expired one": "expired", "another audience": "unknown_issuer", "alg none": "malformed" };
    for (const [what, token] of Object.entries(as)) {
      const res = await call("GET", at("w-1"), { token });
      assert.deepEqual([what, res.status, res.json?.code], [what, 401, codes[what] ?? "bad_signature"]);
    }
    return `${Object.keys(as).length} kinds`;
  });
  await check("HS256 tokens still work beside ES256 ones", async () => {
    assert.equal((await call("GET", at("w-1"), { token: hs256({ sub: "ada" }, HS_SECRET) })).status, 200);
  });
  await check("a hundred signatures, whatever bytes they start with", async () => {
    const res = await Promise.all(Array.from({ length: 100 }, (_, n) => call("GET", at("w-1"), { token: es256({ sub: `p${n}` }) })));
    assert.deepEqual([...new Set(res.map((r) => r.status))], [200]);
  });
  await check("the key as a point in hex is the same key, and a bad one keeps the node from starting", async () => {
    const node = await start("b", { TEMPER_JWT_ES256_PUBLIC_KEY: POINT });
    assert.equal((await call("GET", "/apps/none/sheet", { node })).status, 404);
    assert.equal((await call("GET", "/apps/none/sheet", { node, token: es256({ sub: "rita" }, stranger) })).status, 401);
    await assert.rejects(start("c", { TEMPER_JWT_ES256_PUBLIC_KEY: "04abcd" }), /TEMPER_JWT_ES256_PUBLIC_KEY should be/);
  });
} catch (err) {
  failed += 1;
  console.log(`FAIL  ${err?.stack ?? err}`);
} finally {
  for (const node of nodes) node.kill("SIGKILL");
  const log = path.join(DIR, "a.log");
  if (failed && fs.existsSync(log)) console.log(`\n${fs.readFileSync(log, "utf8")}`);
  fs.rmSync(DIR, { recursive: true, force: true });
}
console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);

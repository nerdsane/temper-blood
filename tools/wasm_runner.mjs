#!/usr/bin/env node
// Runs the WebAssembly modules an automaton brings, for `pkg/modules`. It needs Node and nothing else.
//
//   node wasm_runner.mjs <wasm_dir>                            one envelope on stdin, its answer on stdout
//   node wasm_runner.mjs --serve 127.0.0.1:<port> <wasm_dir>   the same as POST /run, until it is stopped
//
// The envelope is JSON. Its `module` names the file `<wasm_dir>/<module>.wasm`, and if it has a
// `source_hash`, the file's BLAKE3 has to start with it. The module gets the whole envelope as it came.
//
// A module exports
//
//   memory
//   alloc(len: i32) -> i32          room for the envelope
//   run(ptr: i32, len: i32) -> i64  the answer's place, as ptr << 32 | len
//
// or, as `pkg/modules/build.blood` builds one from Blood,
//
//   memory
//   blood_alloc(len: i32, align: i32) -> i32
//   answer(ptr: i32, len: i32, room: i32, size: i32) -> i64
//                                   the answer's length. It is in the room if it fits there
//
// or, for one from Blood that is written against the types of its contract, `memory`, `alloc` as above, and
//
//   call(ptr: i32, len: i32) -> i64  as `run`, and it is asked once
//
// It has no clock, network or files, and may import two functions of `env` and nothing else:
//
//   temper_debug(ptr: i32, len: i32) -> i32   a text for stderr, unless keys are in the envelope. 1 if it was taken
//   temper_egress(ptr: i32, len: i32) -> i64  one call to a destination, and the place of what came of it
//
// The second is there only for a module that came as `{"egress": {"url", "nonce"}, "envelope": "<text>"}`. The module
// gets the envelope alone. What it asks is POSTed to `url`, on this machine, with the nonce as the bearer token, and
// whoever listens there decides whether the call is made, and makes it. No key of a door is ever in this process then.
//
// Every call gets a new instance, so a module keeps nothing from one call to the next.
//
// An envelope holds keys. A failure is therefore told by a number alone, an exit code or an HTTP status.
// Not even an exception's message is printed, because JSON.parse quotes what it could not read.
//
//   66  404  there is no such module
//   67  409  the file is not the one that `source_hash` names, and it was not run
//   70  500  the module failed
//   64  400  the command line or the envelope is no good

import { readFile, stat } from 'node:fs/promises'
import { createServer, request as ask } from 'node:http'
import { isIPv4 } from 'node:net'
import { join } from 'node:path'
import { isMainThread, MessageChannel, parentPort, receiveMessageOnPort, Worker } from 'node:worker_threads'

class Fault extends Error {
  constructor(exit, status) {
    super()
    this.exit = exit
    this.status = status
  }
}
const unusable = () => new Fault(64, 400)
const unknown = () => new Fault(66, 404)
const mismatch = () => new Fault(67, 409)
const failed = () => new Fault(70, 500)
const asFault = (e) => (e instanceof Fault ? e : failed())

// ---- Modules

const isLocal = (host) => host === 'localhost' || host === '[::1]' || (isIPv4(host ?? '') && host.startsWith('127.'))

/// What an envelope says about which module to run, and what the module gets.
function readEnvelope(bytes) {
  try {
    const told = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
    if (told.egress) {
      const { url, nonce } = told.egress
      const { protocol, hostname } = new URL(url)
      if (protocol !== 'http:' || !isLocal(hostname) || typeof nonce !== 'string') throw unusable()
      const inner = readEnvelope(Buffer.from(told.envelope))
      // The keys of a door never go to a module that can send them somewhere.
      if (inner.egress || !inner.canSpeak) throw unusable()
      return { ...inner, egress: { url, nonce } }
    }
    const { kind, module, source_hash = '' } = told
    if (typeof module === 'string' && typeof source_hash === 'string') return { name: module, declared: source_hash, envelope: bytes, canSpeak: kind === 'pure' }
  } catch {
    // The reason may quote a key.
  }
  throw unusable()
}

/// Reads and compiles modules, and keeps each one until its file changes.
class Modules {
  #dir
  #kept = new Map()

  constructor(dir) {
    this.#dir = dir
  }

  async get({ name, declared }) {
    // The name becomes a file's name.
    if (!/^[A-Za-z0-9_-]+$/.test(name)) throw unknown()
    const path = join(this.#dir, `${name}.wasm`)
    const { ino, size, mtimeNs, ctimeNs } = await stat(path, { bigint: true }).catch(() => {
      throw unknown()
    })
    const stamp = [ino, size, mtimeNs, ctimeNs].join()
    let kept = this.#kept.get(name)
    if (kept?.stamp !== stamp) {
      const bytes = await readFile(path)
      kept = { stamp, hash: blake3(bytes), bytes, compiled: null }
      this.#kept.set(name, kept)
    }
    if (!kept.hash.startsWith(declared)) throw mismatch()
    // These are the bytes that were hashed, whatever the file holds by now.
    kept.compiled ??= WebAssembly.compile(kept.bytes)
    return kept.compiled
  }
}

/// How much one call may put on stderr. It is there to be read by a person.
const DEBUG_BYTES = 65536

/// One call of a module that has been compiled. `reach` makes the calls it asks for, if it may ask for any.
async function call(module, { envelope, canSpeak }, reach) {
  let inside
  // `memory.buffer` is another one whenever the module has grown its memory.
  const taken = (at, length) => new Uint8Array(inside.memory.buffer, at >>> 0, length >>> 0).slice()
  const put = (bytes) => {
    const at = inside.alloc(bytes.length) >>> 0
    new Uint8Array(inside.memory.buffer, at, bytes.length).set(bytes)
    return at
  }
  let left = DEBUG_BYTES
  const env = {
    temper_debug: (at, length) => {
      if (!canSpeak || length >>> 0 > left) return 0
      left -= length >>> 0
      process.stderr.write(Buffer.concat([taken(at, length), Buffer.from('\n')]))
      return 1
    },
  }
  if (reach) {
    env.temper_egress = (at, length) => {
      const reply = reach(taken(at, length))
      return (BigInt(put(reply)) << 32n) | BigInt(reply.length)
    }
  }
  const { exports } = await WebAssembly.instantiate(module, { env })
  inside = exports
  if (!exports.run && exports.answer) return callBuilt(exports.memory, exports.blood_alloc, exports.answer, envelope)
  const answer = BigInt.asUintN(64, (exports.run ?? exports.call)(put(envelope), envelope.length))
  return taken(Number(answer >> 32n), Number(answer & 0xffff_ffffn))
}

/// One call of a module built from Blood. It says how long its answer is, and says it again to a larger room.
function callBuilt(memory, room, say, envelope) {
  const place = (length) => {
    const at = room(length, 16) >>> 0
    if (!at) throw failed()
    return at
  }
  const at = place(envelope.length)
  new Uint8Array(memory.buffer, at, envelope.length).set(envelope)
  for (let size = 65536; ; ) {
    const to = place(size)
    const length = Number(say(at, envelope.length, to, size))
    if (length <= size) return new Uint8Array(memory.buffer, to, length).slice()
    size = length
  }
}

// ---- One envelope on stdin

async function readAll(stream) {
  const parts = []
  for await (const part of stream) parts.push(part)
  return Buffer.concat(parts)
}

async function runOnce(dir) {
  const told = readEnvelope(await readAll(process.stdin))
  const module = await new Modules(dir).get(told)
  if (!told.egress) return process.stdout.write(await call(module, told))
  const threads = new Threads()
  try {
    process.stdout.write(await threads.run(module, told, new AbortController().signal))
  } finally {
    threads.end()
  }
}

// ---- Calls to destinations

/// Have whoever listens at the bridge make this call, and give back what it says came of it.
function makeCall({ url, nonce }, body, signal) {
  return new Promise((resolve) => {
    const headers = { Authorization: `Bearer ${nonce}`, 'Content-Type': 'application/json', 'Content-Length': body.length }
    // Nobody can say whether the call was made.
    const lost = () => resolve(Buffer.from('"Unknown"'))
    const request = ask(url, { method: 'POST', headers, signal, agent: false }, (response) => {
      readAll(response).then((reply) => {
        const turnedAway = response.statusCode >= 400 && response.statusCode < 500
        if (response.statusCode === 200) resolve(reply)
        else resolve(Buffer.from(turnedAway ? '"Refused"' : '"Unknown"'))
      }, lost)
    })
    request.on('error', lost)
    request.end(body)
  })
}

/// On a module's thread: have the main thread make a call, and wait. A module's function has to return its answer, so
/// its thread stands still until then, and every other goes on.
function reachThroughMain(asked) {
  const gate = new Int32Array(new SharedArrayBuffer(4))
  const { port1, port2 } = new MessageChannel()
  parentPort.postMessage({ asked, gate, port: port2 }, [port2])
  Atomics.wait(gate, 0, 0)
  const { message } = receiveMessageOnPort(port1)
  port1.close()
  return message
}

// ---- Threads

/// Threads for modules to run on. A module that never ends holds up only its own caller, and is stopped
/// when that caller hangs up.
class Threads {
  #idle = []

  #start() {
    const thread = new Worker(new URL(import.meta.url))
    // A thread that breaks must not end this process, whoever is listening.
    thread.on('error', () => {})
    thread.on('exit', () => {
      this.#idle = this.#idle.filter((other) => other !== thread)
    })
    return thread
  }

  end() {
    for (const thread of this.#idle) thread.terminate()
  }

  run(module, { envelope, canSpeak, egress }, hungUp) {
    const thread = this.#idle.pop() ?? this.#start()
    return new Promise((resolve, reject) => {
      const settle = () => {
        thread.off('message', hear).off('error', stop).off('exit', stop)
        hungUp.removeEventListener('abort', stop)
      }
      const hear = async ({ answer, asked, gate, port }) => {
        if (asked) {
          port.postMessage(await makeCall(egress, asked, hungUp))
          Atomics.store(gate, 0, 1)
          Atomics.notify(gate, 0)
          return
        }
        settle()
        this.#idle.push(thread)
        if (answer) resolve(answer)
        else reject(failed())
      }
      const stop = () => {
        settle()
        thread.terminate()
        reject(failed())
      }
      thread.on('message', hear).on('error', stop).on('exit', stop)
      hungUp.addEventListener('abort', stop)
      if (hungUp.aborted) stop()
      else thread.postMessage({ module, envelope, canSpeak, calls: Boolean(egress) })
    })
  }
}

// ---- A server that stays up

function serve(address, dir) {
  const [, host, port] = /^(.+):(\d{1,5})$/.exec(address) ?? []
  // Envelopes come in the clear, so on a network anyone on the way could read the keys.
  if (!isLocal(host) || Number(port) > 65535) throw unusable()

  const modules = new Modules(dir)
  const threads = new Threads()
  const server = createServer(async (request, response) => {
    const hungUp = new AbortController()
    response.on('close', () => hungUp.abort())
    try {
      if (request.method !== 'POST' || request.url !== '/run') throw unusable()
      const told = readEnvelope(await readAll(request))
      const module = await modules.get(told)
      const answer = await threads.run(module, told, hungUp.signal)
      response.writeHead(200, { 'Content-Type': 'application/json', 'Content-Length': answer.length })
      response.end(answer)
    } catch (e) {
      response.writeHead(asFault(e).status, { 'Content-Length': 0 })
      response.end()
    }
  })
  server.on('error', () => process.exit(70))
  server.listen(Number(port), host === '[::1]' ? '::1' : host, () => {
    process.stdout.write(`listening on ${host}:${server.address().port}\n`)
  })
}

// ---- BLAKE3, which Node does not have

const IV = Uint32Array.of(0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19)
const MIX = [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8]
/// Which word each step takes, round by round.
const ORDER = [MIX.map((_, i) => i)]
while (ORDER.length < 7) ORDER.push(MIX.map((from) => ORDER.at(-1)[from]))
const CHUNK_START = 1
const CHUNK_END = 2
const PARENT = 4
const ROOT = 8

function mix(v, a, b, c, d, x, y) {
  let t
  v[a] += v[b] + x
  t = v[d] ^ v[a]
  v[d] = (t >>> 16) | (t << 16)
  v[c] += v[d]
  t = v[b] ^ v[c]
  v[b] = (t >>> 12) | (t << 20)
  v[a] += v[b] + y
  t = v[d] ^ v[a]
  v[d] = (t >>> 8) | (t << 24)
  v[c] += v[d]
  t = v[b] ^ v[c]
  v[b] = (t >>> 7) | (t << 25)
}

/// The chaining value of one block of sixteen words.
function compress(chain, m, counter, length, flags) {
  const v = new Uint32Array(16)
  v.set(chain)
  v.set(IV.subarray(0, 4), 8)
  v[12] = counter
  v[13] = counter / 2 ** 32
  v[14] = length
  v[15] = flags
  for (const o of ORDER) {
    mix(v, 0, 4, 8, 12, m[o[0]], m[o[1]])
    mix(v, 1, 5, 9, 13, m[o[2]], m[o[3]])
    mix(v, 2, 6, 10, 14, m[o[4]], m[o[5]])
    mix(v, 3, 7, 11, 15, m[o[6]], m[o[7]])
    mix(v, 0, 5, 10, 15, m[o[8]], m[o[9]])
    mix(v, 1, 6, 11, 12, m[o[10]], m[o[11]])
    mix(v, 2, 7, 8, 13, m[o[12]], m[o[13]])
    mix(v, 3, 4, 9, 14, m[o[14]], m[o[15]])
  }
  for (let i = 0; i < 8; i++) v[i] ^= v[i + 8]
  return v.subarray(0, 8)
}

/// The hash of `bytes` in hex. `root` marks the one node that is not under another.
function blake3(bytes) {
  const chunk = (from, to, root) => {
    let chain = IV
    for (let at = from; at === from || at < to; at += 64) {
      const length = Math.min(64, to - at)
      const block = new Uint32Array(16)
      for (let i = 0; i < length; i++) block[i >> 2] |= bytes[at + i] << (8 * (i & 3))
      const last = at + 64 >= to
      const flags = (at === from ? CHUNK_START : 0) | (last ? CHUNK_END | root : 0)
      chain = compress(chain, block, from / 1024, length, flags)
    }
    return chain
  }
  const node = (from, to, root) => {
    if (to - from <= 1024) return chunk(from, to, root)
    // The left side is the largest whole power of two of chunks that leaves something for the right.
    let left = 1024
    while (left * 2 < to - from) left *= 2
    const both = new Uint32Array(16)
    both.set(node(from, from + left, 0))
    both.set(node(from + left, to, 0), 8)
    return compress(IV, both, 0, 64, PARENT | root)
  }
  return Array.from(node(0, bytes.length, ROOT), (word) => Buffer.of(word, word >>> 8, word >>> 16, word >>> 24).toString('hex')).join('')
}

// ---- Start

if (!isMainThread) {
  parentPort.on('message', async ({ module, envelope, canSpeak, calls }) => {
    const answer = await call(module, { envelope, canSpeak }, calls ? reachThroughMain : undefined).catch(() => null)
    parentPort.postMessage({ answer })
  })
} else {
  const args = process.argv.slice(2)
  try {
    if (args.length === 1 && !args[0].startsWith('--')) await runOnce(args[0])
    else if (args.length === 3 && args[0] === '--serve') serve(args[1], args[2])
    else {
      process.stderr.write('usage: wasm_runner.mjs [--serve 127.0.0.1:<port>] <wasm_dir>\n')
      throw unusable()
    }
  } catch (e) {
    process.exitCode = asFault(e).exit
  }
}

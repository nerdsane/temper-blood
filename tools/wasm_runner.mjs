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
// and imports nothing: it has no clock, network, files or log. Every call gets a new instance, so a module
// keeps nothing from one call to the next.
//
// An envelope holds keys. A failure is therefore told by a number alone, an exit code or an HTTP status.
// Not even an exception's message is printed, because JSON.parse quotes what it could not read.
//
//   66  404  there is no such module
//   67  409  the file is not the one that `source_hash` names, and it was not run
//   70  500  the module failed
//   64  400  the command line or the envelope is no good

import { readFile, stat } from 'node:fs/promises'
import { createServer } from 'node:http'
import { isIPv4 } from 'node:net'
import { join } from 'node:path'
import { isMainThread, parentPort, Worker } from 'node:worker_threads'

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

/// What an envelope says about which module to run.
function readEnvelope(bytes) {
  try {
    const { module, source_hash = '' } = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
    if (typeof module === 'string' && typeof source_hash === 'string') return { name: module, declared: source_hash }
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

/// One call of a module that has been compiled.
async function call(module, envelope) {
  const { memory, alloc, run, blood_alloc: room, answer: say } = (await WebAssembly.instantiate(module)).exports
  if (!run && say) return callBuilt(memory, room, say, envelope)
  const at = alloc(envelope.length) >>> 0
  new Uint8Array(memory.buffer, at, envelope.length).set(envelope)
  const answer = BigInt.asUintN(64, run(at, envelope.length))
  // `memory.buffer` is another one if the module has grown its memory.
  return new Uint8Array(memory.buffer, Number(answer >> 32n), Number(answer & 0xffff_ffffn)).slice()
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
  const envelope = await readAll(process.stdin)
  const module = await new Modules(dir).get(readEnvelope(envelope))
  process.stdout.write(await call(module, envelope))
}

// ---- A server that stays up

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

  run(module, envelope, hungUp) {
    const thread = this.#idle.pop() ?? this.#start()
    return new Promise((resolve, reject) => {
      const settle = () => {
        thread.off('message', hear).off('error', stop).off('exit', stop)
        hungUp.removeEventListener('abort', stop)
      }
      const hear = (answer) => {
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
      else thread.postMessage({ module, envelope })
    })
  }
}

function serve(address, dir) {
  const [, host, port] = /^(.+):(\d{1,5})$/.exec(address) ?? []
  // Envelopes come in the clear, so on a network anyone on the way could read the keys.
  const local = host === 'localhost' || host === '[::1]' || (isIPv4(host ?? '') && host.startsWith('127.'))
  if (!local || Number(port) > 65535) throw unusable()

  const modules = new Modules(dir)
  const threads = new Threads()
  const server = createServer(async (request, response) => {
    const hungUp = new AbortController()
    response.on('close', () => hungUp.abort())
    try {
      if (request.method !== 'POST' || request.url !== '/run') throw unusable()
      const envelope = await readAll(request)
      const module = await modules.get(readEnvelope(envelope))
      const answer = await threads.run(module, envelope, hungUp.signal)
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
  parentPort.on('message', async ({ module, envelope }) => {
    parentPort.postMessage(await call(module, envelope).catch(() => null))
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

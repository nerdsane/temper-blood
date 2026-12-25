#!/usr/bin/env bash
# Builds ../wasm/sepcheck.wasm and ../wasm/sepcheck.wasm.json, which says its hash, its sizes and how long it took.
#
#   BLOOD          the compiler, 0.0.20
#   BLOOD_DB       its store
#   BLOOD_CC       a clang that can emit wasm32. Apple's cannot, and the linker then says "input module has no datalayout"
#   BLOOD_WASM_LD  a wasm-ld
set -euo pipefail
cd "$(dirname "$0")"
BLOOD="${BLOOD:-/tmp/blood-eval/blood-0.0.20/blood}"
RUNNER="${WASM_RUNNER:-/Users/openclaw/Development/temper-blood/tools/wasm_runner.mjs}"
export BLOOD_DB="${BLOOD_DB:-/tmp/blood-eval/stores/tb-w8c-atc}"
export BLOOD_CC="${BLOOD_CC:-/opt/homebrew/opt/llvm@20/bin/clang}"
export BLOOD_WASM_LD="${BLOOD_WASM_LD:-/tmp/blood-eval/wasm-ld}"

node --input-type=module - "$BLOOD" "$RUNNER" <<'JS'
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { gzipSync } from 'node:zlib'
const [, , blood, runner] = process.argv
const out = '../wasm/sepcheck.wasm'
mkdirSync('../wasm', { recursive: true })

const start = performance.now()
execFileSync(blood, ['build', '.', '--target=wasm32-unknown-unknown', '--emit=cdylib', '--release', '--opt=z', '-o', out], { stdio: 'inherit' })
const build_ms = Math.round(performance.now() - start)

// Node has no BLAKE3, so this takes the runner's own. It also refuses a module that imports anything.
const [, code] = /\/\/ ---- BLAKE3[^\n]*\n([^]*?)\/\/ ---- /.exec(readFileSync(runner, 'utf8'))
const { blake3 } = await import(`data:text/javascript,${encodeURIComponent(`${code}\nexport { blake3 }`)}`)
const bytes = readFileSync(out)
const imports = WebAssembly.Module.imports(new WebAssembly.Module(bytes))
if (imports.length) throw new Error(`it imports ${imports.map((i) => i.name)}`)
const built = { blake3: blake3(bytes), bytes: bytes.length, gzip_bytes: gzipSync(bytes, { level: 9 }).length, imports: 0, build_ms }
writeFileSync(`${out}.json`, `${JSON.stringify(built)}\n`)
console.log(`sepcheck.wasm: ${built.bytes} bytes, ${built.gzip_bytes} gzipped, built in ${build_ms} ms, BLAKE3 ${built.blake3}`)
JS

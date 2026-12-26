// Shows that a rule counts as proved only with a proof that Carcara has checked.
//
//   node scripts/verify_proof_certificates.mjs <temper-blood> [<automaton> ...]
//
// Needs cvc5 (1.5.0) and carcara (1.2.0) on the PATH. Each automaton is admitted, its certificates are worked out
// again from the files they stand for, and Carcara is run on those once more. Then the solver is made to lie, in each
// way that there is, and none of it may be proved.
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { spawn, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const [binaryArg, ...named] = process.argv.slice(2)
if (!binaryArg) { console.error('usage: node scripts/verify_proof_certificates.mjs <temper-blood> [<automaton> ...]'); process.exit(2) }
const binary = resolve(binaryArg)
const files = named.length ? named : ['watchloop.qnt', 'order.blood', 'bloody_temper.qnt'].map(f => join(root, 'fixtures', f))
const onPath = name => { for (const d of process.env.PATH.split(':')) if (d && existsSync(join(d, name))) return join(d, name); console.error(`there is no ${name} on the PATH`); process.exit(2) }
const cvc5 = onPath('cvc5')
const carcara = onPath('carcara')
const work = mkdtempSync(join(tmpdir(), 'temper-certificates-'))
process.on('exit', () => rmSync(work, { recursive: true, force: true }))

let failed = 0
const check = (ok, what) => { if (!ok) failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'} ${what}`) }
const sha256 = text => createHash('sha256').update(text).digest('hex')

/** A directory with these programs, for a PATH that has no others of theirs. A text is the source of a Node program. */
function tools(name, programs) {
  const dir = join(work, name)
  mkdirSync(dir)
  for (const [program, is] of Object.entries(programs)) {
    const path = join(dir, program)
    if (existsSync(is)) { symlinkSync(is, path); continue }
    writeFileSync(path, `#!${process.execPath}\n${is}`)
    chmodSync(path, 0o755)
  }
  return dir
}
const admit = (dir, file, ...more) => {
  const run = spawnSync(binary, ['admit', '--smt', ...more, file], { encoding: 'utf8', env: { ...process.env, PATH: dir } })
  return { code: run.status, text: run.stdout, err: run.stderr }
}
const PROVED = /Proved for all values on (\d+) moves by (\S+) in (\d+) ms: (\w+)\..*\n +Checked by (carcara \S+) in (\d+) ms, certificate sha256 ([0-9a-f]{64})/g

const honest = tools('honest', { cvc5, carcara })
for (const [n, file] of files.entries()) {
  console.log(`\n${file}`)
  const kept = join(work, `kept-${n}`)
  const start = performance.now()
  const run = admit(honest, file, '--keep-proofs', kept)
  const ms = Math.round(performance.now() - start)
  const proved = [...run.text.matchAll(PROVED)]
  check(run.code === 0 && proved.length > 0 && !/NOT PROVED|REJECTED/.test(run.text), `admitted in ${ms} ms, with ${proved.length} rules proved`)
  const again = admit(honest, file).text
  for (const [, moves, solver, solveMs, rule, checker, checkMs, certificate] of proved) {
    const at = join(kept, readdirSync(kept).find(d => d.endsWith(`.${rule}`)))
    const sums = readFileSync(join(at, 'SHA256SUMS'), 'utf8')
    const lines = sums.trim().split('\n').map(l => l.split('  '))
    const whole = sha256(sums) === certificate && lines.every(([sum, name]) => sha256(readFileSync(join(at, name))) === sum) && lines.length === 1 + 2 * moves
    const proofs = lines.map(l => l[1]).filter(name => name.endsWith('.alethe'))
    const verdicts = proofs.map(name => spawnSync(carcara, ['check', '--rare-file', join(kept, 'rules.eo'), join(at, name), join(at, name.replace('.alethe', '.smt2'))], { encoding: 'utf8' }).stdout.trim())
    check(whole && verdicts.every(v => v === 'valid') && again.includes(certificate), `${rule.padEnd(24)} ${moves} moves | ${solver} ${solveMs} ms | ${checker} ${checkMs} ms | ${certificate.slice(0, 16)}… is its files' digest, and the same the next time`)
  }
}

// ---- A solver that is wrong

// A sale of 1234567 seats sells one too many. The walk over samples never tries that number, so it admits this, and
// only the solver can find it.
const sound = join(root, 'fixtures', 'shows.qnt')
const source = readFileSync(sound, 'utf8')
const SALE = '{ ...t, sold: t.sold + i.seats }'
if (!source.includes(SALE)) throw new Error('shows.qnt has no sale to change')
const oversells = join(work, 'oversells.qnt')
writeFileSync(oversells, source.replace(SALE, '{ ...t, sold: if (i.seats + i.seats == 2469134) { t.capacity + 1 } else { t.sold + i.seats } }'))
const caught = admit(honest, oversells)
console.log('\nAn automaton that oversells at one number, and a solver that is right')
check(caught.code === 1 && /^admitted in/m.test(caught.text) && caught.text.includes('sell can break it: never_oversold') && caught.text.includes('input.seats = 1234567'), 'the walk admits it, and the solver finds input.seats = 1234567')

const ASK = `const { spawnSync } = require('node:child_process')
const question = require('node:fs').readFileSync(0, 'utf8')
const real = (q = question) => spawnSync(${JSON.stringify(cvc5)}, process.argv.slice(2), { input: q, encoding: 'utf8' }).stdout
`
/** Runs with `answer` for a cvc5, on each of `on`. */
function lie(title, name, answer, wants, on = [sound, oversells]) {
  console.log(`\n${title}`)
  const dir = tools(name, { cvc5: ASK + answer, carcara })
  for (const file of on) {
    const run = admit(dir, file)
    const line = (run.text.match(/PROOF REJECTED.*\n.*|NOT PROVED.*/) ?? ['nothing'])[0].replace(/: \w+\. .*\n\s*/, ' => ').slice(0, 200)
    check(wants(run) && !/Proved for all values .*: never_oversold\./.test(run.text), `${file === sound ? 'the sound automaton' : 'the one that oversells'}: exit ${run.code}, ${line}`)
  }
}
const rejected = run => run.code === 1 && run.text.includes('PROOF REJECTED by carcara')

lie('A solver that only says unsat', 'bare', `console.log('unsat')`, rejected)
lie('A solver that gives a right proof of something else: that no other number of seats oversells', 'other',
  `process.stdout.write(real(question.includes('in_seats') ? question.replace('(check-sat)', '(assert (not (= (+ in_seats in_seats) 2469134)))\\n(check-sat)') : question))`, rejected, [oversells])
lie('A solver whose proof assumes what was never said', 'assumes',
  `console.log('unsat\\n(\\n(assume a0 false)\\n(step t1 (cl (not false)) :rule false)\\n(step t2 (cl) :rule resolution :premises (a0 t1))\\n)')`, rejected)
lie('A solver whose proof has lost a step', 'lost', `const said = real().split('\\n')
const at = said.findIndex(l => l.startsWith('(step'))
if (at > 0) said.splice(at, 1)
process.stdout.write(said.join('\\n'))`, rejected, [sound])
lie('A solver whose proof has a wrong number in it', 'number', `process.stdout.write(real().replace(/^(\\(step \\S+ \\(cl.*)\\b0\\b/m, '$17'))`, rejected, [sound])
lie('A solver whose proof leaves out its reason: Carcara calls it holey, and ends well', 'hole',
  `console.log('unsat\\n(\\n(step t1 (cl) :rule hole)\\n)')`, run => run.code === 0 && !/Proved for all values/.test(run.text) && run.text.includes("can't check a step of the proof"))

// ---- Without a checker

console.log('\nNo carcara, and then only a z3')
const unchecked = admit(tools('unchecked', { cvc5 }), sound)
check(unchecked.code === 0 && !/Proved for all values/.test(unchecked.text) && unchecked.text.includes('there is no carcara'), 'cvc5 alone proves nothing')
const z3 = process.env.PATH.split(':').map(d => join(d, 'z3')).find(p => existsSync(p))
if (z3) {
  const dir = tools('z3', { z3 })
  const right = admit(dir, sound)
  const wrong = admit(dir, oversells)
  check(right.code === 0 && !/Proved for all values/.test(right.text), 'z3 alone proves nothing')
  check(wrong.code === 1 && wrong.text.includes('sell can break it: never_oversold'), 'z3 alone still finds what breaks a rule')
} else console.log('  skipped: there is no z3 on the PATH')

// ---- A node

console.log('\nA node with --smt-on-admit')
async function deploy(name, dir, port, body = source) {
  const node = spawn(binary, ['serve', '--node', name, '--port', `${port}`, '--sql-dir', join(work, `sql-${name}`), '--smt-on-admit'], { env: { ...process.env, PATH: dir, TEMPER_PG_URL: '' }, stdio: ['ignore', 'ignore', 'pipe'] })
  let err = ''
  node.stderr.on('data', d => { err += d })
  const ended = new Promise(done => node.on('exit', code => done({ code, err })))
  try {
    for (let i = 0; i < 100 && node.exitCode === null; i++) {
      if (err.includes(' serves ')) {
        const answer = await fetch(`http://127.0.0.1:${port}/automatons`, { method: 'POST', body })
        return { status: answer.status, body: await answer.json() }
      }
      await new Promise(done => setTimeout(done, 50))
    }
    return await ended
  } finally { node.kill('SIGKILL'); await ended }
}
const good = await deploy('good', honest, 18071)
check(good.status === 200 && good.body.unbounded.length === 2 && good.body.unbounded.every(r => r.proved && /^[0-9a-f]{64}$/.test(r.certificate.sha256)), `deploys the sound automaton: ${JSON.stringify(good.body?.unbounded?.[0]?.certificate)}`)
const lied = await deploy('lied', join(work, 'bare'), 18072, readFileSync(oversells, 'utf8'))
check(lied.status === 422 && lied.body.code === 'SmtProofRejected', `refuses the one that oversells when the solver only says unsat: ${lied.status} ${lied.body?.error}`)
const alone = await deploy('alone', join(work, 'unchecked'), 18073)
check(alone.code === 2 && alone.err.includes('needs carcara'), `doesn't start without a checker: ${alone.err?.trim()}`)

console.log(failed ? `\n${failed} FAILED` : '\nAll as it should be')
process.exit(failed ? 1 : 0)

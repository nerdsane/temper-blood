// Takes each safety check out of sydney_atc.qnt in turn, and asks for the result to be refused.
//
//   node verify_mutations.mjs <temper-blood>
//
// The clean automaton has to be admitted with every rule proved for all values. `admit --smt` also exits 0 when
// the solver can't settle a rule, so its words are read and not only its exit code. Each mutation has to be
// refused for the rule it is about, with a run or values that break that rule.
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const binary = process.argv[2]
if (!binary) { console.error('usage: node verify_mutations.mjs <temper-blood>'); process.exit(2) }
const clean = readFileSync(join(here, 'sydney_atc.qnt'), 'utf8')

const MUTATIONS = [
  {
    name: 'M1_drop_runway_exclusivity', rule: 'crossing_runway_exclusive',
    what: 'the Sector no longer asks whether a crossing runway is held',
    edits: [['    else if (i.runway != "" and (t.runway_34l_flight != "" or t.runway_0725_flight != "")) "crossing_runway"\n', '']],
  },
  {
    name: 'M2_weaken_5nm_minima', rule: 'active_clearance_sep_verified',
    what: '3 nm or 500 ft is taken for separated',
    edits: [['pure def is_separated(nm_x100: int, ft: int): bool = nm_x100 >= 500 or ft >= 1000', 'pure def is_separated(nm_x100: int, ft: int): bool = nm_x100 >= 300 or ft >= 500']],
  },
  {
    name: 'M3_drop_3000ft_msa_floor', rule: 'active_clearance_msa_floor',
    what: 'approval no longer looks at the 3,000 ft floor',
    edits: [['    require(t.target_alt_ft >= 3000 or t.is_emergency, "Sydney\'s minimum safe altitude is 3,000 ft."),\n', '']],
  },
  {
    name: 'M4_routine_override_emergency', rule: 'routine_cannot_override_emergency',
    what: 'the Sector grants a runway to a routine flight during an emergency',
    edits: [['    if (t.emergency_active and i.callsign != t.emergency_callsign) "emergency_hold"\n    else if', '    if']],
  },
  {
    name: 'M5_approve_unverified_clearance', rule: 'active_clearance_sep_verified',
    what: 'a clearance can be approved while its check is still running',
    edits: [
      ['{ name: "approve", from: Statuses([Verified]) }', '{ name: "approve", from: Statuses([Checking, Verified]) }'],
      ['    require(t.sep_verified, "Separation has not been verified."),\n', ''],
      ['    require(match t.verified_at { | Some(at) => c.now <= after(at, seconds(90)) | None => false }, "The check is older than 90 s. Propose it again."),\n', ''],
    ],
  },
  {
    name: 'M6_rollback_triage_counter', rule: 'monotonic_sweep_and_triage',
    what: 'a sweep starts the count of triage changes again',
    edits: [['        triage_seq: t.triage_seq + bump(level != t.triage_level),\n      },\n      follow: [],\n    }\n  }\n\n  pure def declare_emergency_guard', '        triage_seq: 0,\n      },\n      follow: [],\n    }\n  }\n\n  pure def declare_emergency_guard']],
  },
]

// The solver's values with the row before and after it: what was asked for, and what the move changed.
function inBrief(line) {
  const values = new Map([...line.matchAll(/([\w.]+) = ("(?:[^"\\]|\\.)*"|[^,]+)/g)].map(m => [m[1], m[2]]))
  const changed = [...values].filter(([k, v]) => k.startsWith('after.') && values.get(`before.${k.slice(6)}`) !== v)
  const named = [...values].filter(([k]) => /^before\.(runway_\w+_flight|emergency_active|emergency_callsign|triage_seq)$/.test(k))
  return [...values].filter(([k]) => /^input\.(callsign|runway|squawk|proximity_alerts)$/.test(k)).concat(named).concat(changed).map(([k, v]) => `${k} = ${v}`).join(', ')
}

const failures = []
function admit(file) {
  const started = performance.now()
  const run = spawnSync(binary, ['admit', '--smt', file], { encoding: 'utf8' })
  return { code: run.status, text: `${run.stdout}${run.stderr}`, ms: Math.round(performance.now() - started) }
}

const names = [...clean.matchAll(/^ {2}(?:pure def|val) (\w+)(?:\(.*\))?: bool = (?:step_rule|rule)\(/gm)].map(m => m[1])
const base = admit(join(here, 'sydney_atc.qnt'))
const proved = new Map([...base.text.matchAll(/Unbounded SMT Proved for all values on (\d+) moves by (\S+) in (\d+) ms: (\w+)\./g)].map(m => [m[4], `${m[2]}, ${m[1]} moves, ${m[3]} ms`]))
const walked = new Map([...base.text.matchAll(/Held on (\d+) (states|transitions): (\w+)\./g)].map(m => [m[3], `${m[1]} ${m[2]}`]))
console.log(`clean sydney_atc.qnt: exit ${base.code} in ${base.ms} ms`)
for (const name of names) {
  const ok = proved.has(name) && walked.has(name)
  console.log(`  ${ok ? 'proved ' : 'MISSING'} ${name.padEnd(36)} SMT: ${proved.get(name) ?? 'not proved'} | BFS: held on ${walked.get(name) ?? 'nothing'}`)
  if (!ok) failures.push(`${name} is not proved`)
}
if (base.code !== 0) failures.push('the clean automaton was refused')
if (names.length === 0) failures.push('no rules were found in the automaton')

mkdirSync(join(here, 'mutations'), { recursive: true })
const results = []
for (const m of MUTATIONS) {
  let text = clean
  for (const [from, to] of m.edits) {
    if (text.split(from).length !== 2) throw new Error(`${m.name}: what it changes is not in the automaton exactly once`)
    text = text.replace(from, () => to)
  }
  const file = join(here, 'mutations', `${m.name}.qnt`)
  writeFileSync(file, text)
  const run = admit(file)
  writeFileSync(file.replace(/qnt$/, 'refusal.txt'), run.text)
  const ran = run.text.match(/^.*NOT ADMITTED[\s\S]*$/m)?.[0] ?? run.text.match(/^.*NOT PROVED, .*\n.*$/m)?.[0] ?? ''
  const refused = run.code === 1 && ran.includes(m.rule)
  console.log(`\n${m.name}: ${refused ? 'REFUSED' : 'NOT REFUSED'} (exit ${run.code}, ${run.ms} ms): ${m.what}`)
  console.log(ran.trim().split('\n').map(line => `  | ${line.trim().startsWith('With ') ? `  With ${inBrief(line)}` : line}`).slice(0, 24).join('\n'))
  if (!refused) failures.push(`${m.name} was not refused for ${m.rule}`)
  results.push({ name: m.name, rule: m.rule, what: m.what, refused, by: ran.startsWith('NOT ADMITTED') ? 'BFS' : 'SMT' })
}

const caught = results.filter(r => r.refused).length
console.log(`\n${caught}/${MUTATIONS.length} mutations refused, ${proved.size}/${names.length} rules of the clean automaton proved for all values`)
writeFileSync(join(here, 'mutations', 'results.json'), `${JSON.stringify({ rules: names.map(name => ({ name, smt: proved.get(name) ?? null, bfs: walked.get(name) ?? null })), mutations: results }, null, 2)}\n`)
for (const f of failures) console.error(`FAILED: ${f}`)
process.exit(failures.length === 0 ? 0 : 1)

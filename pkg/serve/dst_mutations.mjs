// Takes one check at a time out of the store, and asks the simulation in dst_tests.blood to notice.
//
//   node pkg/serve/dst_mutations.mjs [--seeds 100] [--only name] [--blood blood]
//
// It works on a copy of the checkout in a temporary directory, which it deletes again. A mutation counts as found if
// some seed fails, the same seed alone fails again with the same words, and that seed passes on the code as it is.
import { spawnSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..')
const option = (name, otherwise) => { const i = process.argv.indexOf(`--${name}`); return i < 0 ? otherwise : process.argv[i + 1] }
const [seeds, only, blood] = [option('seeds', '100'), option('only', ''), option('blood', 'blood')]

const MUTATIONS = [
  {
    name: 'repeat_a_request',
    what: 'a request that comes again under the same key is made again',
    edits: [
      ['pkg/sqldb/engine.blood', '    if rows[0][2] is .Null { return .None }\n', '    if rows[0][2] is .Null || true { return .None }\n'],
      // The table takes a key once, which would find this by itself.
      ['pkg/sqldb/engine.blood', '        w.bind(values[i].clone())\n    }\n    w.push(")")\n    w\n}\n\nfn Here.write_row', '        w.bind(values[i].clone())\n    }\n    w.push(if name == "__idempotency" { ") ON CONFLICT DO NOTHING" } else { ")" })\n    w\n}\n\nfn Here.write_row'],
    ],
  },
  {
    name: 'forget_the_claim',
    what: 'an effect that another node carries out is taken as well',
    edits: [['pkg/sqldb/work.blood', 'w.push(") AND (\\"claimed_ms\\" = 0 OR \\"claimed_ms\\" <= ")', 'w.push(") AND (\\"claimed_ms\\" >= 0 OR \\"claimed_ms\\" <= ")']],
  },
  {
    name: 'fire_a_timer_unasked',
    what: 'a node fires a timer that it read about, whether or not it is still armed',
    edits: [['pkg/sqldb/work.blood', '    if rows.is_empty() { return .None }\n    let _ = ask(here.drop_timer', '    if rows.is_empty() { rows = [[.Text(t.fires.clone()), .Text("{}"), .Null]] }\n    let _ = ask(here.drop_timer']],
  },
  {
    name: 'fire_a_timer_early',
    what: 'a timer that was moved to later fires at the time a node first read',
    edits: [['pkg/sqldb/work.blood', 'w.push(" AND \\"due_ms\\" <= ")', 'w.push(" AND 0 <= ")']],
  },
  {
    name: 'answer_an_effect_twice',
    what: 'the answer to an effect is taken whether or not it is still waited for',
    edits: [['pkg/sqldb/work.blood', '    if rows.is_empty() || cell_text(rows[0], 1)? != "pending" || cell_int(rows[0], 2)? != e.claimed_ms { return .None }\n', '    if rows.is_empty() { rows = [[.Null, .Text("pending"), .Null]] }\n']],
  },
  {
    name: 'answer_for_a_lost_claim',
    what: 'the answer of a node whose claim ran out counts, though another node has the effect now',
    edits: [['pkg/sqldb/work.blood', ' || cell_int(rows[0], 2)? != e.claimed_ms { return .None }', ' { return .None }']],
  },
  {
    name: 'read_a_claim_unlocked',
    what: 'another node can claim an effect while its answer is written down',
    edits: [['pkg/sqldb/work.blood', 'ask(here.this_effect(move find, e, true))?', 'ask(here.this_effect(move find, e))?']],
  },
  {
    name: 'write_at_an_old_version',
    what: 'a node that has not heard of an upgrade goes on writing',
    edits: [['pkg/sqldb/engine.blood', '    if bundle != here.bundle { fail .Stale', '    if bundle != here.bundle && version < here.app.version { fail .Stale']],
  },
  {
    name: 'look_back_without_a_turn',
    what: 'two moves that a time window counts are decided side by side',
    edits: [
      ['pkg/sqldb/engine.blood', '    if in_turn { let _ = ask(here.turn())? }\n', ''],
      ['pkg/sqldb/past.blood', '    if here.dialect is .Postgres && !in_turn { let _ = ask(here.turn())? }\n', ''],
    ],
  },
  {
    name: 'overwrite_a_new_name',
    what: 'of two that store one new name at once, the later one replaces the earlier',
    edits: [['pkg/sqldb/registry.blood', '    if !there.is_empty() { w.push(" ON CONFLICT', '    if true { w.push(" ON CONFLICT']],
  },
]

const copy = mkdtempSync(join(tmpdir(), 'temper-dst-'))
process.on('exit', () => rmSync(copy, { recursive: true, force: true }))
process.on('SIGINT', () => process.exit(130))
const listed = spawnSync('git', ['ls-files', '-co', '--exclude-standard'], { cwd: root, encoding: 'utf8' }).stdout.trim().split('\n')
for (const file of listed) { mkdirSync(dirname(join(copy, file)), { recursive: true }); cpSync(join(root, file), join(copy, file)) }

/// The first seed that fails and what it says, or that none does.
function run(...which) {
  const got = spawnSync(blood, ['test', 'pkg/serve', '-k', 'every promise holds under faults', '--release', ...which], { cwd: copy, env: { ...process.env, BLOOD_TEST_TIMEOUT_MS: '1200000' }, encoding: 'utf8', maxBuffer: 1 << 28 })
  const text = `${got.stdout}${got.stderr}`
  const failed = text.match(/fail cases=\d+ seed=(\d+): (.*)/)
  if (!failed && !/pass cases=\d+/.test(text)) throw new Error(`the simulation did not run:\n${text.slice(0, 3000)}`)
  return failed ? { seed: failed[1], says: failed[2] } : null
}

let missed = 0
for (const m of MUTATIONS.filter(m => !only || m.name === only)) {
  const clean = new Map(m.edits.map(([file]) => [file, readFileSync(join(copy, file), 'utf8')]))
  const restore = () => { for (const [file, text] of clean) writeFileSync(join(copy, file), text) }
  for (const [file, from, to] of m.edits) {
    const text = readFileSync(join(copy, file), 'utf8')
    if (text.split(from).length !== 2) throw new Error(`${m.name}: this is not in ${file} once: ${from}`)
    writeFileSync(join(copy, file), text.replace(from, () => to))
  }
  const start = performance.now()
  const found = run('--seeds', `1:${seeds}`)
  const again = found && run('--seed', found.seed)
  restore()
  const without = found && run('--seed', found.seed)
  const ok = found && again?.says === found.says && !without
  if (!ok) missed += 1
  console.log(`${ok ? 'found ' : 'MISSED'} ${m.name}: ${m.what}`)
  if (found) console.log(`       seed ${found.seed}, ${again?.says === found.says ? 'and again' : 'NOT AGAIN'}, ${without ? 'AND WITHOUT IT' : 'and not without it'}, in ${Math.round((performance.now() - start) / 1000)} s: ${found.says.slice(0, 220)}`)
}
process.exit(missed ? 1 : 0)

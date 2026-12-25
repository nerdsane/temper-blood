// The whole of it at once: temper-blood, the module runner with the Blood sepcheck.wasm, the gateway, the radar feed
// and two browsers' sockets, on this machine.
//
//   node test_atc_e2e.mjs <temper-blood> <temper-blood-gateway>
//
// The records are in SQLite in a folder of their own, or in the Postgres that ATC_PG_URL names.
import { spawn, spawnSync } from 'node:child_process'
import { createECDH, randomBytes, randomUUID } from 'node:crypto'
import { mkdtempSync, openSync, readFileSync, rmSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { push, tokenOf } from './adsb_feeder.mjs'
import { CASES } from './sepcheck/cases.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const [binary, gatewayBinary] = process.argv.slice(2)
if (!gatewayBinary) { console.error('usage: node test_atc_e2e.mjs <temper-blood> <temper-blood-gateway>'); process.exit(2) }
const RUNNER = process.env.WASM_RUNNER ?? '/Users/openclaw/Development/temper-blood/tools/wasm_runner.mjs'
const wasm = JSON.parse(readFileSync(join(here, 'wasm/sepcheck.wasm.json'), 'utf8'))
const spec = readFileSync(join(here, 'sydney_atc.qnt'), 'utf8')

const sleep = ms => new Promise(next => setTimeout(next, ms))
const freePort = () => new Promise(done => { const s = createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => done(port)) }) })
let failed = 0
function check(what, ok, note = '') {
  if (!ok) failed++
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${what}${note ? `\n        ${note}` : ''}`)
}

const dir = mkdtempSync(join(tmpdir(), 'atc-e2e-'))
const [nodePort, runnerPort, gatewayPort] = [await freePort(), await freePort(), await freePort()]
const keyHex = randomBytes(32).toString('hex')
const pair = createECDH('prime256v1')
pair.setPrivateKey(keyHex, 'hex')
const children = []
function start(name, command, args, env = {}) {
  const log = openSync(join(dir, `${name}.log`), 'a')
  const child = spawn(command, args, { stdio: ['ignore', log, log], env: { ...process.env, ...env } })
  children.push({ name, child })
  return child
}
async function answers(url, name) {
  for (let i = 0; i < 100; i++) {
    try { await fetch(url); return } catch { await sleep(50) }
  }
  throw new Error(`${name} did not start: ${readFileSync(join(dir, `${name}.log`), 'utf8').slice(-600)}`)
}

const node = `http://127.0.0.1:${nodePort}`
const gateway = `http://127.0.0.1:${gatewayPort}`
const bearer = claims => ({ authorization: `Bearer ${tokenOf(keyHex, claims)}`, 'content-type': 'application/json' })
const ask = async (method, path, body, headers) => {
  const answer = await fetch(`${node}${path}`, { method, headers, body: body && JSON.stringify(body) })
  return { status: answer.status, body: await answer.json().catch(() => ({})) }
}

/// A visitor's browser: a guest's token, and one socket that follows records and makes moves.
class Browser {
  static async open(name, sector) {
    const b = new Browser()
    b.name = name; b.rows = new Map(); b.seen = []; b.waiting = new Map(); b.errors = []
    const guest = await (await fetch(`${gateway}/apps/sydney_atc/auth/guest`, { method: 'POST', body: '{}' })).json()
    b.subject = guest.subject
    b.socket = new WebSocket(`ws://127.0.0.1:${gatewayPort}/apps/sydney_atc/ws/Sector/${sector}?token=${guest.token}`)
    b.socket.onmessage = ({ data }) => b.heard(JSON.parse(data))
    await new Promise((done, fail) => { b.socket.onopen = done; b.socket.onerror = () => fail(new Error('the socket did not open')) })
    return b
  }
  heard(m) {
    if (m.type === 'SNAPSHOT') {
      // The gateway sends a map as pairs. `active_clearances_json` is the only one here.
      const data = m.data?.fields && { ...m.data.fields, ...(m.record === 'Sector' ? { active_clearances_json: Object.fromEntries(m.data.fields.active_clearances_json) } : {}) }
      if (data) { this.rows.set(`${m.record}/${m.id}`, data); this.seen.push({ at: Date.now(), key: `${m.record}/${m.id}`, data }) }
    }
    if (m.type === 'ACK' || m.type === 'ERROR') { this.waiting.get(m.commandId)?.(m); this.waiting.delete(m.commandId) }
  }
  move(record, id, move, input = {}) {
    const commandId = randomUUID()
    return new Promise(done => { this.waiting.set(commandId, done); this.socket.send(JSON.stringify({ type: 'MOVE', commandId, record, id, move, input })) })
  }
  follow(record, id) { this.socket.send(JSON.stringify({ type: 'SUBSCRIBE', record, id })) }
  leave(record, id) { this.socket.send(JSON.stringify({ type: 'UNSUBSCRIBE', record, id })); this.rows.delete(`${record}/${id}`) }
  row(record, id) { return this.rows.get(`${record}/${id}`) }
  async until(record, id, holds, ms = 8000) {
    const end = Date.now() + ms
    while (Date.now() < end) {
      const row = this.row(record, id)
      if (row && holds(row)) return row
      await sleep(5)
    }
    return this.row(record, id)
  }
  /// Propose a clearance, and wait for what the check says.
  async propose(sector, p) {
    const id = `clr-${randomUUID().slice(0, 12)}`
    const began = performance.now()
    const said = await this.move('Clearance', id, 'propose', { sector, target_hdg_deg: -1, target_spd_kt: -1, runway: '', ...p })
    if (said.type === 'ERROR') return { id, error: said.error }
    this.follow('Clearance', id)
    const row = await this.until('Clearance', id, r => r.status !== 'Proposed' && r.status !== 'Checking')
    return { id, ...row, ms: Math.round(performance.now() - began) }
  }
}
const why = m => (typeof m.error === 'string' ? m.error : m.error?.why ?? m.error?.reason ?? JSON.stringify(m.error ?? m))

try {
  start('runner', process.execPath, [RUNNER, '--serve', `127.0.0.1:${runnerPort}`, join(here, 'wasm')])
  const store = process.env.ATC_PG_URL ? [] : ['--sql-dir', join(dir, 'sql')]
  start('node', binary, ['serve', '--node', 'atc-e2e', '--port', String(nodePort), ...store, '--module-runner-url', `http://127.0.0.1:${runnerPort}/run`], {
    TEMPER_JWT_ES256_PUBLIC_KEY: pair.getPublicKey('hex'), TEMPER_JWT_AUDIENCE: 'records', ...(process.env.ATC_PG_URL ? { TEMPER_PG_URL: process.env.ATC_PG_URL } : {}),
  })
  await answers(`${node}/healthz`, 'node')
  start('gateway', gatewayBinary, ['serve', '--temper', node, '--issuer', 'atc-e2e', '--app', 'sydney_atc=sydney_atc', '--ui', `sydney_atc=${join(here, 'ui')}`, '--listen', `127.0.0.1:${gatewayPort}`], { TEMPER_GATEWAY_KEY_HEX: keyHex })
  await answers(`${gateway}/`, 'gateway')
  console.log(`temper-blood on ${process.env.ATC_PG_URL ? 'Postgres' : 'SQLite'}, sepcheck.wasm ${wasm.blake3.slice(0, 16)}..., gateway with ES256 guests\n`)

  const owner = bearer({ sub: 'deployer', roles: ['owner'] })
  const deployed = await ask('POST', '/automatons', { source: spec }, owner)
  check('sydney_atc.qnt is admitted by the running node', deployed.status === 200, `bundle ${deployed.body.bundle_hash}, ${deployed.body.admit_ms} ms${deployed.status === 200 ? '' : ` ${JSON.stringify(deployed.body).slice(0, 400)}`}`)
  const nobody = await ask('POST', '/automatons', { source: spec }, { 'content-type': 'application/json' })
  check('nobody deploys it without a token', nobody.status !== 200, `${nobody.status} ${nobody.body.reason ?? nobody.body.why ?? ''}`)

  // ---- Radar
  const env = { ...process.env, TEMPER_GATEWAY_KEY_HEX: keyHex }
  const feed = () => spawnSync(process.execPath, [join(here, 'adsb_feeder.mjs'), '--node', node, '--curfew', 'off', '--once'], { env, encoding: 'utf8' })
  const first = feed()
  check('adsb_feeder.mjs brings a picture of Sydney to Sector(SYD)', first.status === 0, first.stdout.trim() || first.stderr.trim())

  const ann = await Browser.open('ann', 'SYD')
  const bob = await Browser.open('bob', 'SYD')
  const syd = await ann.until('Sector', 'SYD', s => s.plane_count > 0)
  const planes = JSON.parse(syd?.planes_json ?? '{}')
  check('a guest sees the radar picture over WebSocket', Object.keys(planes).length > 0, `${syd?.picture_source}: ${syd?.plane_count} aircraft, ${Object.keys(planes).slice(0, 6).join(', ')}, ...`)
  process.env.TEMPER_GATEWAY_KEY_HEX = keyHex
  await bob.until('Sector', 'SYD', s => s.sweep_seq >= 1)
  const before = bob.row('Sector', 'SYD').sweep_seq
  // The feed counts whole seconds, and the sector takes only a newer picture.
  await sleep(2500)
  const second = feed()
  const swept = await bob.until('Sector', 'SYD', s => s.sweep_seq > before)
  check('(d) the next sweep reaches both browsers by itself', second.status === 0 && swept.sweep_seq === before + 1 && (await ann.until('Sector', 'SYD', s => s.sweep_seq > before)).sweep_seq === before + 1, `sweep ${before} -> ${swept.sweep_seq}: ${second.stdout.trim()}`)

  const forged = await ann.move('Sector', 'SYD', 'sweep', { planes_json: '{}', picture_source: 'x', plane_count: 0, radar_ts: Date.now(), proximity_alerts: 0, curfew_active: false, squawk_callsign: '', squawk: 0 })
  check('a guest can not put aircraft into the live sector', forged.type === 'ERROR', why(forged))

  // ---- (a) A safe clearance takes 34L, and the crossing runway is refused
  const flights = Object.entries(JSON.parse(ann.row('Sector', 'SYD').planes_json)).sort((a, b) => b[1].alt - a[1].alt)
  const tried = []
  async function findSafe(who, runway, skip) {
    for (const [callsign, p] of flights) {
      if (callsign === skip) continue
      for (const alt of [Math.max(3000, Math.round(p.alt / 1000) * 1000), 25_000, 35_000]) {
        const c = await who.propose('SYD', { callsign, controller_role: 'TWR', target_alt_ft: alt, runway })
        tried.push(`${callsign} to ${alt} ft: ${c.status}${c.conflict_source ? ` (${c.conflict_source})` : ''}`)
        if (c.status === 'Verified') return { ...c, callsign, alt }
      }
    }
    return {}
  }
  const safe = await findSafe(ann, '34L', '')
  const crossing = await findSafe(bob, '07/25', safe.callsign)
  check('(a) sepcheck.wasm verifies a clearance against the live traffic', safe.status === 'Verified' && safe.sep_verified === true,
    `${safe.callsign} to ${safe.alt} ft, closest ${safe.closest_with || 'nobody'}: ${safe.min_sep_nm_x100 / 100} nm / ${safe.min_sep_ft} ft, ${safe.ms} ms from proposal to answer (tried: ${tried.join('; ')})`)
  const early = await ann.move('Clearance', safe.id, 'readback')
  check('a read-back before approval is refused', early.type === 'ERROR', why(early))
  const otherRole = await ann.move('Clearance', safe.id, 'approve', { controller_role: 'APP' })
  check('the proposer can not approve it as another controller', otherRole.type === 'ERROR', why(otherRole))
  const began = Date.now()
  await ann.move('Clearance', safe.id, 'approve', { controller_role: 'TWR' })
  const approved = await ann.until('Clearance', safe.id, r => r.status === 'Approved' || r.status === 'ConflictRefused')
  const locked = await bob.until('Sector', 'SYD', s => s.runway_34l_flight !== '')
  check('(a) approval locks runway 34L, and the other browser sees it', approved.status === 'Approved' && locked.runway_34l_flight === safe.callsign,
    `34L: ${locked.runway_34l_flight}, seen by ${bob.name} ${bob.seen.find(s => s.data.runway_34l_flight)?.at - began} ms after the click`)
  await bob.move('Clearance', crossing.id, 'approve', { controller_role: 'TWR' })
  const crossed = await bob.until('Clearance', crossing.id, r => r.status !== 'Verified')
  check('(a) 07/25 is refused while 34L is held', crossing.status === 'Verified' && crossed.status === 'ConflictRefused' && crossed.conflict_source === 'crossing_runway' && bob.row('Sector', 'SYD').runway_0725_flight === '',
    `${crossing.callsign}: ${crossed.conflict_reason}`)
  await ann.move('Clearance', safe.id, 'readback')
  const active = await ann.until('Clearance', safe.id, r => r.status === 'Active')
  check('the pilot reads it back', active.status === 'Active' && active.readback_confirmed)
  await ann.move('Clearance', safe.id, 'complete')
  const freed = await bob.until('Sector', 'SYD', s => s.runway_34l_flight === '')
  check('completing it frees 34L in the same step', freed.runway_34l_flight === '' && Object.keys(freed.active_clearances_json).length === 0)
  const soon = await bob.propose('SYD', { callsign: crossing.callsign, controller_role: 'TWR', target_alt_ft: crossing.alt, runway: '07/25' })
  if (soon.status === 'Verified') {
    await bob.move('Clearance', soon.id, 'approve', { controller_role: 'TWR' })
    const wake = await bob.until('Clearance', soon.id, r => r.status !== 'Verified')
    check('the next runway clearance waits 120 s for wake turbulence', wake.conflict_source === 'wake', wake.conflict_reason)
  }

  // ---- (c) The floor
  const low = await ann.propose('SYD', { callsign: safe.callsign, controller_role: 'APP', target_alt_ft: 2500 })
  check('(c) 2,500 ft is refused by the 3,000 ft floor', low.status === 'ConflictRefused' && low.conflict_source === 'msa_floor', `${safe.callsign}: ${low.conflict_reason}`)

  // ---- (b) The recorded conflicts, each in a drill of its own
  for (const c of CASES) {
    const drill = `drill-${randomUUID().slice(0, 12)}`
    const picture = { [c.first.callsign]: c.first.plane, [c.second.callsign]: c.second.plane }
    await ann.move('Sector', drill, 'open_drill', { planes_json: JSON.stringify(picture), picture_source: 'drill', plane_count: 2, radar_ts: Date.now() })
    const wanted = (p, other) => ({ callsign: p.callsign, controller_role: other ?? p.role, target_alt_ft: p.alt, target_hdg_deg: p.hdg, target_spd_kt: p.spd })
    const alone = await bob.propose(drill, wanted(c.second))
    const one = await ann.propose(drill, wanted(c.first))
    await ann.move('Clearance', one.id, 'approve', { controller_role: c.first.role })
    const inForce = await ann.until('Clearance', one.id, r => r.status === 'Approved' || r.status === 'ConflictRefused')
    const two = await bob.propose(drill, wanted(c.second))
    check(`(b) ${c.second.callsign} x ${c.first.callsign}: refused once the first is approved`,
      alone.status === 'Verified' && inForce.status === 'Approved' && two.status === 'ConflictRefused' && two.conflict_source === 'active_clearance' && two.conflict_with === c.first.callsign && two.min_sep_nm_x100 < 500 && two.min_sep_ft < 1000 && two.closest_at_s === c.closest.at_s,
      `${two.conflict_source}, ${two.min_sep_nm_x100 / 100} nm / ${two.min_sep_ft} ft with ${two.conflict_with}, closest in ${two.closest_at_s} s, first lost at step ${two.conflict_step}. Before that approval the same clearance was ${alone.status}.`)
    for (const [who, id] of [[bob, alone.id], [ann, one.id], [bob, two.id]]) who.leave('Clearance', id)
    if (c === CASES[0]) {
      const stranger = await bob.move('Sector', drill, 'sweep', { planes_json: '{}', picture_source: 'x', plane_count: 0, radar_ts: Date.now(), proximity_alerts: 0, curfew_active: false, squawk_callsign: '', squawk: 0 })
      check("nobody else can change a visitor's drill", stranger.type === 'ERROR', why(stranger))
      const late = await bob.move('Clearance', two.id, 'approve', { controller_role: c.second.role })
      check('a refused clearance can not be approved', late.type === 'ERROR', why(late))
      const lie = await bob.move('Clearance', alone.id, 'sep_passed', { approved: true, why: '', conflict_source: '', conflict_with: '', conflict_step: -1, min_sep_nm_x100: 9999, min_sep_ft: 9999, closest_with: '', closest_at_s: -1, track_json: '' })
      check('a guest can not answer for sepcheck.wasm', lie.type === 'ERROR', why(lie))
    }
  }
  const old = `drill-${randomUUID().slice(0, 12)}`
  await ann.move('Sector', old, 'open_drill', { planes_json: JSON.stringify({ [CASES[0].first.callsign]: CASES[0].first.plane }), picture_source: 'drill', plane_count: 1, radar_ts: Date.now() - 95_000 })
  const stale = await ann.propose(old, { callsign: CASES[0].first.callsign, controller_role: 'APP', target_alt_ft: 12_000 })
  check('a picture 95 s old clears nobody', stale.status === 'ConflictRefused' && stale.conflict_source === 'stale_radar', stale.conflict_reason)

  // ---- An emergency, in a drill with a copy of the live picture
  const prank = await ann.move('Sector', 'SYD', 'declare_emergency', { callsign: safe.callsign, squawk: 7700 })
  check('a guest can not declare an emergency on the live radar', prank.type === 'ERROR', why(prank))
  const drill = `drill-${randomUUID().slice(0, 12)}`
  const now = ann.row('Sector', 'SYD')
  await ann.move('Sector', drill, 'open_drill', { planes_json: now.planes_json, picture_source: 'drill', plane_count: now.plane_count, radar_ts: Date.now() })
  ann.follow('Sector', drill); bob.follow('Sector', drill)
  const bad = await ann.move('Sector', drill, 'declare_emergency', { callsign: safe.callsign, squawk: 1200 })
  check('1200 is no emergency squawk', bad.type === 'ERROR', why(bad))
  await ann.move('Sector', drill, 'declare_emergency', { callsign: safe.callsign, squawk: 7700 })
  const crisis = await bob.until('Sector', drill, s => s.emergency_active)
  const held = await bob.propose(drill, { callsign: crossing.callsign, controller_role: 'TWR', target_alt_ft: crossing.alt, runway: '07/25' })
  check('in a 7700 emergency a routine clearance waits', crisis.triage_level === 'Escalate' && held.conflict_source === 'emergency_hold', held.conflict_reason)
  const mayday = await ann.propose(drill, { callsign: safe.callsign, controller_role: 'EMG', target_alt_ft: safe.alt, runway: '34L' })
  await ann.move('Clearance', mayday.id, 'approve', { controller_role: 'EMG' })
  const given = await bob.until('Sector', drill, s => s.runway_34l_flight !== '')
  check('the emergency flight gets 34L', given.runway_34l_flight === safe.callsign && given.emergency_active, `${mayday.status}, then 34L: ${given.runway_34l_flight}`)
  const routine = await bob.move('Sector', drill, 'clear_emergency', { callsign: safe.callsign, controller_role: 'TWR' })
  check('the tower can not end the emergency', routine.type === 'ERROR', why(routine))
  await ann.move('Clearance', mayday.id, 'cancel')
  await ann.move('Sector', drill, 'clear_emergency', { callsign: safe.callsign, controller_role: 'EMG' })
  const calm = await bob.until('Sector', drill, s => !s.emergency_active)
  check('the emergency controller ends it', !calm.emergency_active && calm.runway_34l_flight === '' && calm.triage_level === 'Quiet')
  // A real 7700 comes with the feed, which declares it by itself.
  const at = Date.now()
  await push({ node, app: 'sydney_atc', sector: 'SYD' }, { source: 'test', at, planes: { [safe.callsign]: { ...JSON.parse(now.planes_json)[safe.callsign], squawk: 7700 } } }, false)
  const real = await bob.until('Sector', 'SYD', s => s.emergency_active)
  check('a 7700 squawk in the radar picture is an emergency at once', real.emergency_squawk === 7700 && real.emergency_callsign === safe.callsign && real.triage_level === 'Escalate')

  // ---- What was kept
  for (const [record, id] of [['Sector', 'SYD'], ['Clearance', safe.id]]) {
    const { body } = await ask('GET', `/apps/sydney_atc/${record}/${id}/events`, undefined, bearer({ sub: ann.subject }))
    check(`the event chain of ${record} ${id} is whole`, body.chain_valid === true, `${body.events?.length} events: ${body.events?.map(e => e.move_name ?? e.move ?? e.name).join(', ')}`)
  }
  const both = ann.seen.concat(bob.seen).filter(s => s.key.startsWith('Sector/') && s.data.runway_34l_flight && s.data.runway_0725_flight)
  check('no snapshot either browser got ever showed both runways held', both.length === 0, `${ann.seen.length + bob.seen.length} snapshots`)
  ann.socket.close(); bob.socket.close()
} catch (e) {
  failed++
  console.log(`FAIL  ${e.stack}`)
} finally {
  if (failed) for (const { name } of children) console.log(`--- ${name}.log\n${readFileSync(join(dir, `${name}.log`), 'utf8').slice(-2500)}`)
  await Promise.all(children.map(({ child }) => new Promise(done => { if (child.exitCode !== null) done(); child.on('exit', done); child.kill('SIGTERM'); setTimeout(() => child.kill('SIGKILL'), 3000).unref() })))
  rmSync(dir, { recursive: true, force: true })
}
console.log(failed ? `\n${failed} FAILED` : '\nALL CHECKS PASSED')
process.exit(failed ? 1 : 0)

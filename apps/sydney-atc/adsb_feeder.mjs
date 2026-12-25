// Brings the aircraft around Sydney Airport to Sector('SYD'), every 15 seconds.
//
//   node adsb_feeder.mjs --node http://127.0.0.1:4100 [--app sydney_atc] [--sector SYD] [--every 15]
//                        [--curfew auto|on|off] [--offline] [--once]
//
// They come from adsb.fi's open data. While that doesn't answer, a real picture of Sydney from 26 December 2026
// (sydney_snapshot.json) is flown on from where it stood, and the Sector is told that it is a recording.
//
// A node that asks for tokens gets one from TEMPER_FEEDER_TOKEN, or one signed here with TEMPER_GATEWAY_KEY_HEX,
// the private key its public half was given for. TEMPER_JWT_AUDIENCE says who it is for ("records" if unset).
import { createECDH, createPrivateKey, sign } from 'node:crypto'
import { readFileSync, realpathSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const FEED = 'https://opendata.adsb.fi/api/v2/lat/-33.9461/lon/151.1772/dist/60'
const AIRPORT = { lat: -33.9461, lon: 151.1772 }
const NM = 3_600_000
/// A position that the feed has not renewed for this long is left out: the check knows one time for all of them.
const POSITION_MAX_S = 15

const sineE4 = deg => Math.round(Math.sin((deg * Math.PI) / 180) * 10_000)
const within = (x, lo, hi) => x >= lo && x <= hi

/// The feed's aircraft as `sepcheck` reads them: those in the air, in whole numbers (see sepcheck/types.blood).
export function planesOf(aircraft) {
  const planes = {}
  for (const a of aircraft) {
    if (typeof a.alt_baro !== 'number' || typeof a.lat !== 'number' || typeof a.lon !== 'number') continue
    if ((a.seen_pos ?? 0) > POSITION_MAX_S) continue
    const name = (a.flight ?? '').trim() || a.hex
    if (!name) continue
    const gs = Math.round((a.gs ?? 0) * 10) * 100
    const trk = Math.round(a.track ?? 0) % 360
    const p = {
      x: Math.trunc((Math.trunc((a.lon - AIRPORT.lon) * 1e6) * 179_172) / 1000),
      y: Math.trunc((a.lat - AIRPORT.lat) * 1e6) * 216,
      alt: Math.trunc(a.alt_baro),
      vx: Math.trunc((gs * sineE4(trk)) / 10_000),
      vy: Math.trunc((gs * sineE4((trk + 90) % 360)) / 10_000),
      rate: Math.trunc(a.baro_rate ?? a.geom_rate ?? 0),
      squawk: Number.parseInt(a.squawk ?? '0', 10) || 0,
      gs, trk,
    }
    // One impossible aircraft would have the check refuse everybody.
    if (within(p.alt, -2000, 99_000) && within(p.rate, -30_000, 30_000) && Math.abs(p.x) <= 4e8 && Math.abs(p.y) <= 4e8 && p.gs <= 1_500_000) planes[name] = p
  }
  return planes
}

/// Pairs that have neither 5 nm nor 1,000 ft between them now.
export function closePairs(planes) {
  const all = Object.values(planes)
  let pairs = 0
  for (let i = 0; i < all.length; i++) {
    for (let j = i + 1; j < all.length; j++) {
      if (Math.abs(all[i].alt - all[j].alt) < 1000 && Math.hypot(all[i].x - all[j].x, all[i].y - all[j].y) < 5 * NM) pairs++
    }
  }
  return pairs
}

/// The same aircraft `seconds` later, if each keeps its speed and height.
export const flownOn = (planes, seconds) =>
  Object.fromEntries(Object.entries(planes).map(([name, p]) => [name, { ...p, x: p.x + p.vx * seconds, y: p.y + p.vy * seconds }]))

/// Sydney's curfew: 23:00 to 06:00 there.
export function isCurfew(at = new Date()) {
  const hour = Number(new Intl.DateTimeFormat('en-AU', { timeZone: 'Australia/Sydney', hour: '2-digit', hourCycle: 'h23' }).format(at))
  return hour >= 23 || hour < 6
}

export async function livePicture() {
  const answer = await fetch(FEED, { headers: { 'user-agent': 'adsb-demo/1.0', accept: 'application/json' }, signal: AbortSignal.timeout(8000) })
  if (!answer.ok) throw new Error(`adsb.fi answered ${answer.status}`)
  const { now, aircraft } = await answer.json()
  if (typeof now !== 'number' || !Array.isArray(aircraft)) throw new Error('adsb.fi answered without a picture')
  // Some of its answers give the time in milliseconds.
  const at = Math.round(now > 1e11 ? now : now * 1000)
  return { source: 'adsb.fi, live', at: Math.min(at, Date.now()), planes: planesOf(aircraft) }
}

const recording = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), 'sydney_snapshot.json'), 'utf8'))
const started = Date.now()
export function recordedPicture() {
  // After 4 minutes it starts again, before the aircraft have all flown away.
  const seconds = Math.floor((Date.now() - started) / 1000) % 240
  return { source: 'recording of 26 Dec 2026', at: Date.now(), planes: flownOn(planesOf(recording.aircraft), seconds) }
}

/// What a `sweep` takes.
export function sweepOf({ source, at, planes }, curfew) {
  const [callsign, p] = Object.entries(planes).sort(([a], [b]) => (a < b ? -1 : 1)).find(([, q]) => [7500, 7600, 7700].includes(q.squawk)) ?? ['', { squawk: 0 }]
  return {
    planes_json: JSON.stringify(planes), picture_source: source, plane_count: Object.keys(planes).length, radar_ts: at,
    proximity_alerts: closePairs(planes), curfew_active: curfew, squawk_callsign: callsign, squawk: p.squawk,
  }
}

const b64 = data => Buffer.from(data).toString('base64url')

/// An ES256 token for `claims`, signed with the P-256 private key of these 64 hex digits.
export function tokenOf(keyHex, claims) {
  const pair = createECDH('prime256v1')
  pair.setPrivateKey(keyHex, 'hex')
  const point = pair.getPublicKey()
  const key = createPrivateKey({ format: 'jwk', key: { kty: 'EC', crv: 'P-256', d: b64(Buffer.from(keyHex, 'hex')), x: b64(point.subarray(1, 33)), y: b64(point.subarray(33)) } })
  const now = Math.floor(Date.now() / 1000)
  const text = `${b64(JSON.stringify({ alg: 'ES256', typ: 'JWT' }))}.${b64(JSON.stringify({ iat: now, exp: now + 3600, aud: process.env.TEMPER_JWT_AUDIENCE ?? 'records', ...claims }))}`
  return `${text}.${b64(sign('sha256', Buffer.from(text), { key, dsaEncoding: 'ieee-p1363' }))}`
}

export function feederHeaders() {
  const token = process.env.TEMPER_FEEDER_TOKEN ?? (process.env.TEMPER_GATEWAY_KEY_HEX && tokenOf(process.env.TEMPER_GATEWAY_KEY_HEX, { sub: 'adsb-feeder', roles: ['feeder'] }))
  return token ? { authorization: `Bearer ${token}` } : { 'x-caller-person': 'adsb-feeder', 'x-caller-role': 'feeder' }
}

/// Push one picture, and open the sector if this is its first.
export async function push({ node, app, sector }, picture, curfew) {
  const at = `${node}/apps/${app}/tdata/Sector('${encodeURIComponent(sector)}')`
  const move = async (name, input) => {
    const answer = await fetch(`${at}/App.${name}`, {
      method: 'POST', headers: { 'content-type': 'application/json', ...feederHeaders() }, body: JSON.stringify(input), signal: AbortSignal.timeout(10_000),
    })
    return { status: answer.status, body: await answer.json().catch(() => ({})) }
  }
  const input = sweepOf(picture, curfew)
  let done = await move('sweep', input)
  if (done.status !== 200 && (await fetch(at, { headers: feederHeaders(), signal: AbortSignal.timeout(10_000) })).status === 404) {
    const { planes_json, picture_source, plane_count, radar_ts } = input
    const opened = await move('open_sector', { planes_json, picture_source, plane_count, radar_ts: radar_ts - 1 })
    if (opened.status !== 200) return opened
    done = await move('sweep', input)
  }
  return done
}

async function main() {
  const flag = (name, otherwise) => { const at = process.argv.indexOf(`--${name}`); return at < 0 ? otherwise : process.argv[at + 1] }
  const to = { node: flag('node', 'http://127.0.0.1:4100').replace(/\/$/, ''), app: flag('app', 'sydney_atc'), sector: flag('sector', 'SYD') }
  const every = Number(flag('every', '15')) * 1000
  const curfew = flag('curfew', 'auto')
  const once = process.argv.includes('--once')
  const offline = process.argv.includes('--offline')
  let stopped = false
  for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => { stopped = true; process.exit(0) })
  while (!stopped) {
    const began = Date.now()
    let why = ''
    const picture = offline ? recordedPicture() : await livePicture().catch(e => { why = ` (${e.message})`; return recordedPicture() })
    const done = await push(to, picture, curfew === 'auto' ? isCurfew() : curfew === 'on').catch(e => ({ status: 0, body: { reason: e.message } }))
    const said = done.status === 200 ? 'taken in' : `refused, ${done.status}: ${done.body.reason ?? done.body.why ?? ''}`
    console.log(`${new Date().toISOString()} ${picture.source}${why}: ${Object.keys(picture.planes).length} in the air, ${closePairs(picture.planes)} close pairs, ${said}`)
    if (once) process.exit(done.status === 200 ? 0 : 1)
    await new Promise(next => setTimeout(next, Math.max(0, every - (Date.now() - began))))
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) await main()

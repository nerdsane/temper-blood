const NM = 3_600_000
const LOOKAHEAD_S = 300
const STALE_S = 90
const WAKE_S = 120
const MODULE_NONE = 99_999
const LIVE = 'SYD'
const FEED_NAME = 'adsb.fi, live'
const APP = location.pathname.split('/')[2] ?? 'sydney_atc'

const $ = id => document.getElementById(id)
const calm = matchMedia('(prefers-reduced-motion: reduce)')
const el = (tag, props = {}, ...kids) => {
  const node = Object.assign(document.createElement(tag), props)
  node.append(...kids.filter(k => k != null))
  return node
}
const say = n => Math.round(n).toLocaleString('en-US')
const newId = kind => `${kind}-${crypto.getRandomValues(new Uint32Array(3)).reduce((text, n) => text + n.toString(36), '')}`
const rad = deg => (deg * Math.PI) / 180

const state = {
  place: 'live', drill: null, sectors: new Map(), clearances: new Map(), followed: new Set(), wants: new Map(),
  trails: new Map(), selected: '', verdict: null, busy: false, range: 60, clock: 0, online: false, ever: false,
}
let socket = null

const sectorId = () => (state.place === 'drill' && state.drill ? state.drill.id : LIVE)
const sector = () => state.sectors.get(sectorId())
const serverNow = () => Date.now() + state.clock
const ageOf = s => (serverNow() - s.radar_ts) / 1000

function planesAt(s, seconds) {
  const out = {}
  for (const [name, p] of Object.entries(s?.planes ?? {})) out[name] = { ...p, x: p.x + p.vx * seconds, y: p.y + p.vy * seconds }
  return out
}
const planesNow = () => { const s = sector(); return s ? planesAt(s, Math.min(Math.max(ageOf(s), 0), STALE_S)) : {} }

async function connect() {
  try {
    const previous = localStorage.getItem('atc-guest')
    const answer = await fetch(`/apps/${APP}/auth/guest`, { method: 'POST', body: JSON.stringify(previous ? { previous } : {}) })
    if (!answer.ok) throw new Error('no guest')
    const { token } = await answer.json()
    localStorage.setItem('atc-guest', token)
    socket = new WebSocket(`${location.origin.replace(/^http/, 'ws')}/apps/${APP}/ws/Sector/${LIVE}?token=${token}`)
  } catch {
    setTimeout(connect, 3000)
    return
  }
  socket.onopen = () => {
    state.online = true
    state.ever = true
    state.followed = new Set([`Sector/${LIVE}`])
    follow()
    drawTop()
  }
  socket.onmessage = ({ data }) => hear(JSON.parse(data))
  socket.onclose = () => {
    state.online = false
    for (const done of state.wants.values()) done({ error: 'The connection was lost.' })
    state.wants.clear()
    drawTop()
    setTimeout(connect, 1500)
  }
}

function hear(m) {
  if (m.serverTime) state.clock = m.serverTime - Date.now()
  if (m.type === 'SNAPSHOT' && m.data?.fields) {
    const row = m.data.fields
    if (m.record === 'Sector') takeSector(m.id, row)
    else state.clearances.set(m.id, row)
    follow()
    drawDesk()
  }
  if (m.type === 'ACK' || m.type === 'ERROR') {
    state.wants.get(m.commandId)?.(m.type === 'ACK' ? {} : { error: typeof m.error === 'string' ? m.error : m.error?.why ?? m.error?.reason ?? 'It was refused.' })
    state.wants.delete(m.commandId)
  }
}

function takeSector(id, row) {
  const before = state.sectors.get(id)
  let planes = before?.planes
  if (!before || before.planes_json !== row.planes_json) {
    try { planes = JSON.parse(row.planes_json) } catch { planes = {} }
  }
  if (before && before.radar_ts !== row.radar_ts) {
    for (const [name, p] of Object.entries(before.planes)) {
      const key = `${id}/${name}`
      const trail = state.trails.get(key) ?? []
      trail.push({ x: p.x, y: p.y })
      if (trail.length > 7) trail.shift()
      state.trails.set(key, trail)
    }
  }
  const tracks = {}
  for (const [clearance, text] of row.active_clearances_json) tracks[clearance] = JSON.parse(text)
  state.sectors.set(id, { ...row, planes, tracks })
}

function follow() {
  if (socket?.readyState !== WebSocket.OPEN) return
  const wanted = new Set([`Sector/${LIVE}`])
  if (state.drill) wanted.add(`Sector/${state.drill.id}`)
  if (state.verdict) wanted.add(`Clearance/${state.verdict.id}`)
  if (state.drill?.waits) wanted.add(`Clearance/${state.drill.waits}`)
  const s = sector()
  for (const id of [s?.runway_34l_clearance, s?.runway_0725_clearance, ...Object.keys(s?.tracks ?? {})]) if (id && wanted.size < 8) wanted.add(`Clearance/${id}`)
  for (const key of state.followed) if (!wanted.has(key)) { tell('UNSUBSCRIBE', key); state.followed.delete(key) }
  for (const key of wanted) if (!state.followed.has(key)) { tell('SUBSCRIBE', key); state.followed.add(key) }
}
function tell(type, key) {
  const [record, id] = key.split('/')
  socket.send(JSON.stringify({ type, record, id }))
}

function move(record, id, name, input = {}) {
  if (socket?.readyState !== WebSocket.OPEN) return Promise.resolve({ error: 'Not connected yet.' })
  const commandId = newId('cmd')
  return new Promise(done => {
    state.wants.set(commandId, done)
    socket.send(JSON.stringify({ type: 'MOVE', commandId, record, id, move: name, input }))
  })
}
async function settled(id, from, ms = 12_000) {
  const end = Date.now() + ms
  while (Date.now() < end) {
    const row = state.clearances.get(id)
    if (row && !from.includes(row.status)) return row
    await new Promise(next => setTimeout(next, 30))
  }
  return state.clearances.get(id)
}

async function propose(where, input) {
  const id = newId('clr')
  const s = state.sectors.get(where)
  const seen = s ? { planes: planesAt(s, Math.max(ageOf(s), 0)), tracks: Object.values(s.tracks), at: serverNow() } : null
  state.verdict = { id, where, input, seen }
  drawDesk()
  const said = await move('Clearance', id, 'propose', { sector: where, target_hdg_deg: -1, target_spd_kt: -1, runway: '', ...input })
  if (said.error) {
    if (state.verdict?.id === id) state.verdict.error = said.error
    drawDesk()
    return { error: said.error }
  }
  follow()
  return { id, ...(await settled(id, ['Proposed', 'Checking'])) }
}
async function approve(id) {
  const row = state.clearances.get(id)
  const said = await move('Clearance', id, 'approve', { controller_role: row.controller_role })
  return said.error ? { error: said.error } : settled(id, ['Verified'])
}

const closePairs = planes => {
  const all = Object.values(planes)
  return all.reduce((n, a, i) => n + all.slice(i + 1).filter(b => Math.abs(a.alt - b.alt) < 1000 && Math.hypot(a.x - b.x, a.y - b.y) < 5 * NM).length, 0)
}

async function openDrill(planes, title, range) {
  clearInterval(state.drill?.timer)
  const drill = { id: newId('drill'), planes: structuredClone(planes), title, steps: [], at: serverNow(), began: serverNow() }
  const said = await move('Sector', drill.id, 'open_drill', { planes_json: JSON.stringify(planes), picture_source: 'drill', plane_count: Object.keys(planes).length, radar_ts: Math.floor(drill.at) - 50 })
  if (said.error) return said
  state.drill = drill
  state.verdict = null
  state.range = range
  drill.timer = setInterval(() => flyDrill(drill), 15_000)
  look('drill')
  return drill
}
async function flyDrill(drill) {
  const now = serverNow()
  if (now - drill.began > LOOKAHEAD_S * 1000) {
    clearInterval(drill.timer)
    step(drill, 'The drill is over: its picture is no longer renewed, so nothing more is cleared in it.')
    return
  }
  const s = state.sectors.get(drill.id)
  const seconds = Math.round((now - drill.at) / 1000)
  drill.at = now
  for (const [name, p] of Object.entries(drill.planes)) {
    const track = Object.values(s?.tracks ?? {}).find(t => t.callsign === name)
    if (track) {
      const most = (1500 * seconds) / 60
      const left = track.target60 / 60 - p.alt
      Object.assign(p, { vx: track.vx, vy: track.vy, alt: Math.round(p.alt + Math.sign(left) * Math.min(Math.abs(left), most)) })
      p.rate = Math.abs(left) > most ? 1500 * Math.sign(left) : 0
      p.gs = Math.round(Math.hypot(p.vx, p.vy))
      p.trk = (Math.round((Math.atan2(p.vx, p.vy) * 180) / Math.PI) + 360) % 360
    }
    p.x = Math.round(p.x + p.vx * seconds)
    p.y = Math.round(p.y + p.vy * seconds)
    if (Math.abs(p.x) > 3.9e8 || Math.abs(p.y) > 3.9e8) delete drill.planes[name]
  }
  await move('Sector', drill.id, 'sweep', {
    planes_json: JSON.stringify(drill.planes), picture_source: 'drill', plane_count: Object.keys(drill.planes).length, radar_ts: Math.floor(now) - 50,
    proximity_alerts: closePairs(drill.planes), curfew_active: false, squawk_callsign: '', squawk: 0,
  })
}
function step(drill, text, bad = false) {
  drill.steps.push({ text, bad })
  drawDesk()
}

let recorded = []
async function simulateConflict() {
  const c = recorded[0]
  const { first, second } = c
  const drill = await openDrill({ [first.callsign]: first.plane, [second.callsign]: second.plane }, `${second.callsign} and ${first.callsign}`, 30)
  if (drill.error) return drill
  step(drill, `They are ${say(Math.abs(first.plane.alt - second.plane.alt))} ft apart now, and by the radar alone they never come close.`)
  const one = await propose(drill.id, { callsign: first.callsign, controller_role: first.role, target_alt_ft: first.alt, target_hdg_deg: first.hdg, target_spd_kt: first.spd })
  if (one.status !== 'Verified') return { error: one.error ?? one.conflict_reason }
  drill.waits = one.id
  const given = await approve(one.id)
  if (given.status !== 'Approved') return { error: given.error ?? given.conflict_reason }
  step(drill, `Approach clears ${first.callsign} to ${say(first.alt)} ft. It is checked, and approved.`)
  choose(second.callsign)
  step(drill, `Departure asks for ${second.callsign} to ${say(second.alt)} ft.`)
  const two = await propose(drill.id, { callsign: second.callsign, controller_role: second.role, target_alt_ft: second.alt, target_hdg_deg: second.hdg, target_spd_kt: second.spd })
  if (two.status !== 'ConflictRefused') return { error: two.error ?? 'It was not refused.' }
  step(drill, `Refused. In ${two.closest_at_s} s they would be ${(two.min_sep_nm_x100 / 100).toFixed(2)} nm and ${say(two.min_sep_ft)} ft apart.`, true)
}

const loneliest = planes => {
  const all = Object.entries(planes)
  const room = (name, p) => Math.min(...all.filter(([other]) => other !== name).map(([, q]) => Math.hypot(p.x - q.x, p.y - q.y)))
  return all.filter(([, p]) => p.alt >= 4000).sort(([m, p], [n, q]) => room(n, q) - room(m, p)).map(([name]) => name)
}
async function simulateEmergency() {
  let planes = planesNow()
  if (Object.keys(planes).length < 2) planes = Object.assign({}, ...recorded.map(c => ({ [c.first.callsign]: c.first.plane, [c.second.callsign]: c.second.plane })))
  planes = Object.fromEntries(Object.entries(planes).map(([name, p]) => [name, { ...p, x: Math.round(p.x), y: Math.round(p.y) }]))
  const order = loneliest(planes).concat(Object.keys(planes))
  const mayday = planes[state.selected] ? state.selected : order[0]
  const other = order.find(name => name !== mayday)
  planes[mayday] = { ...planes[mayday], squawk: 7700 }
  const drill = await openDrill(planes, `${mayday} declares 7700`, Math.hypot(planes[mayday].x, planes[mayday].y) > 26 * NM ? 60 : 30)
  if (drill.error) return drill
  const said = await move('Sector', drill.id, 'declare_emergency', { callsign: mayday, squawk: 7700 })
  if (said.error) return said
  choose(mayday)
  step(drill, `A copy of the traffic you were looking at. ${mayday} squawks 7700, and the sector goes to Escalate.`)
  const high = p => Math.min(41_000, Math.max(4000, Math.round(p.alt / 1000) * 1000))
  const routine = await propose(drill.id, { callsign: other, controller_role: 'TWR', target_alt_ft: high(planes[other]), runway: '07/25' })
  if (routine.status !== 'ConflictRefused') return { error: routine.error ?? 'The routine clearance was not refused.' }
  step(drill, `The tower asks for 07/25 for ${other}. Refused: routine flights wait.`, true)
  let why = ''
  for (const alt of [high(planes[mayday]), high(planes[mayday]) + 3000, high(planes[mayday]) + 6000, 30_000]) {
    const own = await propose(drill.id, { callsign: mayday, controller_role: 'EMG', target_alt_ft: alt, runway: '34L' })
    if (own.status !== 'Verified') { why = own.error ?? own.conflict_reason; continue }
    const given = await approve(own.id)
    if (given.status !== 'Approved') return { error: given.error ?? given.conflict_reason }
    step(drill, `The emergency controller asks for 34L for ${mayday}. It is checked like any other, and approved.`)
    return {}
  }
  step(drill, `The emergency controller asks for 34L for ${mayday}. Refused, since an emergency is checked like any other. ${why}`, true)
}

function look(place) {
  state.place = place
  document.body.dataset.place = place
  $('see-live').setAttribute('aria-pressed', String(place === 'live'))
  $('see-drill').setAttribute('aria-pressed', String(place === 'drill'))
  $('see-drill').disabled = !state.drill
  if (state.verdict && state.verdict.where !== sectorId()) state.verdict = null
  if (place === 'live' && !sector()?.planes[state.selected]) state.selected = ''
  setRange(state.range)
  follow()
  drawTop()
  drawDesk()
}
function setRange(nm) {
  state.range = nm
  for (const b of document.querySelectorAll('[data-range]')) b.setAttribute('aria-pressed', String(Number(b.dataset.range) === nm))
}
function choose(name) {
  state.selected = name
  const p = planesNow()[name]
  if (p) {
    $('alt').value = Math.min(41_000, Math.max(3000, Math.round(p.alt / 1000) * 1000))
    $('hdg').value = ''
    $('spd').value = ''
    sayAltitude()
  }
  drawDesk()
}
function sayAltitude() {
  const alt = Number($('alt').value)
  $('alt-says').value = `${say(alt)} ft`
  document.querySelector('.alt').classList.toggle('low', alt < 3000)
}

function drawTop() {
  const s = sector()
  const p = $('picture')
  p.className = 'picture'
  if (!state.online) p.textContent = state.ever ? 'Connection lost. Trying again.' : 'Connecting'
  else if (!s) p.textContent = 'Waiting for the first radar sweep'
  else {
    const age = Math.max(0, Math.round(ageOf(s)))
    const from = s.picture_source === 'drill' ? 'Drill, not live traffic' : s.picture_source === FEED_NAME ? 'Live ADS-B from adsb.fi' : `Not live: ${s.picture_source}`
    p.textContent = age > STALE_S ? `${from}. The picture is ${age} s old, so nothing is cleared.` : `${from}, ${age} s ago`
    p.classList.toggle('old', age > 45 || (s.picture_source !== FEED_NAME && s.picture_source !== 'drill'))
    p.classList.toggle('stale', age > STALE_S)
    $('count').textContent = s.plane_count
    $('level').textContent = s.triage_level
    $('level').className = s.triage_level
  }
  $('clock').textContent = new Intl.DateTimeFormat('en-AU', { timeZone: 'Australia/Sydney', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(serverNow())
  const banner = $('banner')
  banner.hidden = !s?.emergency_active && !s?.curfew_active
  banner.className = s?.emergency_active ? 'banner' : 'banner drill'
  if (s?.emergency_active) banner.textContent = `${s.picture_source === 'drill' ? 'Drill: ' : ''}${s.emergency_callsign} squawks ${s.emergency_squawk}`
  else if (s?.curfew_active) banner.textContent = 'Curfew until 06:00. No routine runway clearances.'
}

const button = (text, act, main = false) => {
  const b = el('button', { type: 'button', textContent: text, className: main ? 'main' : '' })
  b.onclick = async () => {
    b.disabled = true
    const said = await act()
    if (said?.error) tellError(said.error)
    b.disabled = false
  }
  return b
}
function tellError(text) {
  if (state.verdict) state.verdict.error = text
  else state.verdict = { id: '', where: sectorId(), input: { callsign: '' }, error: text }
  drawDesk()
}
const nextMoves = (id, row) => {
  if (!row) return []
  if (row.status === 'Verified') return [button('Approve', () => approve(id), true), button('Drop it', () => move('Clearance', id, 'cancel'))]
  if (row.status === 'Approved') return [button('Pilot reads back', () => move('Clearance', id, 'readback'), true), button('Cancel', () => move('Clearance', id, 'cancel'))]
  if (row.status === 'Active') return [button(row.runway ? `Done, free ${row.runway}` : 'Done', () => move('Clearance', id, 'complete'), true), button('Cancel', () => move('Clearance', id, 'cancel'))]
  return []
}

let last = { flights: '', runways: '', verdict: '', force: '', story: '' }
const changed = (part, value) => { const text = JSON.stringify(value); const is = last[part] !== text; last[part] = text; return is }

function drawDesk() {
  const s = sector()
  const names = Object.keys(s?.planes ?? {}).sort()
  if (changed('flights', names)) {
    $('flight').replaceChildren(el('option', { value: '', textContent: names.length ? 'Choose one, or click it on the radar' : 'No traffic yet' }), ...names.map(n => el('option', { value: n, textContent: n })))
  }
  if ($('flight').value !== state.selected) $('flight').value = names.includes(state.selected) ? state.selected : ''
  $('mayday-flight').textContent = names.includes(state.selected) ? `for ${state.selected}` : 'for a flight here'
  $('try-conflict').disabled = $('try-emergency').disabled = state.busy || !state.online || recorded.length === 0
  $('go').disabled = !state.online || !s
  drawRunways(s)
  drawVerdict()
  drawForce(s)
  drawStory()
}

function drawRunways(s) {
  const [a, b] = [s?.runway_34l_flight ?? '', s?.runway_0725_flight ?? '']
  const id = s?.runway_34l_clearance || s?.runway_0725_clearance || ''
  const row = state.clearances.get(id)
  const wake = s?.last_wake_ts && !s.emergency_active ? Math.ceil((s.last_wake_ts + WAKE_S * 1000 - serverNow()) / 1000) : 0
  if (!changed('runways', [a, b, id, row?.status, Math.max(0, wake), id === state.verdict?.id])) return
  $('strip-34').setAttribute('class', `strip ${a ? 'held' : b ? 'shut' : ''}`)
  $('strip-07').setAttribute('class', `strip ${b ? 'held' : a ? 'shut' : ''}`)
  $('crossing').setAttribute('class', a || b ? 'held' : '')
  const words = $('runway-words')
  if (a || b) words.replaceChildren(el('b', { textContent: a || b }), ` holds ${a ? '34L' : '07/25'}, so ${a ? '07/25' : '34L'} is shut.`)
  else words.textContent = wake > 0 ? `Both are free. The next can be given in ${wake} s, when the wake turbulence has gone.` : 'Both are free. Only one can be given at a time.'
  $('runway-moves').replaceChildren(...(id === state.verdict?.id ? [] : nextMoves(id, row)))
}

const HEADS = { Proposed: 'Checking', Checking: 'Checking', Verified: 'Verified', ConflictRefused: 'Refused', Approved: 'Approved', Active: 'Active', Completed: 'Done', Cancelled: 'Cancelled' }
const SOURCES = { live_traffic: 'Conflict with live traffic', active_clearance: 'Conflict with a clearance in force', msa_floor: 'Below the safe altitude', stale_radar: 'Radar picture too old', emergency_hold: 'Held for an emergency', crossing_runway: 'Crossing runway is held', curfew: 'Curfew', wake: 'Wake turbulence', changed: 'Traffic changed', request: 'Not a clearance that can be checked', not_checked: 'Not checked', not_granted: 'Not granted' }
const STAGES = ['Proposed', 'Verified', 'Approved', 'Read back', 'Done']

function drawVerdict() {
  const v = state.verdict
  const box = $('verdict')
  const row = v && state.clearances.get(v.id)
  if (!changed('verdict', [v?.id, v?.error, row?.status, row?.approved_by])) return
  box.hidden = !v
  if (!v) return
  const refused = row?.status === 'ConflictRefused' || (!row && v.error)
  const waiting = !refused && (!row || row.status === 'Proposed' || row.status === 'Checking')
  box.className = `verdict${refused ? ' refused' : waiting ? ' waiting' : ''}`
  const kids = [el('h2', { textContent: refused ? 'Refused' : HEADS[row?.status] ?? 'Checking' })]
  const input = v.input
  if (input.callsign) kids.push(el('p', { className: 'who', textContent: `${input.callsign} to ${say(input.target_alt_ft)} ft${input.runway ? `, runway ${input.runway}` : ''}, by ${input.controller_role}` }))
  if (row?.status === 'ConflictRefused') {
    kids.push(el('p', { className: 'why' }, el('strong', { textContent: `${SOURCES[row.conflict_source] ?? 'Refused'}. ` }), row.conflict_reason))
  }
  if (row && row.min_sep_ft < MODULE_NONE && row.closest_with && (row.status !== 'ConflictRefused' || /traffic|active/.test(row.conflict_source))) {
    const bad = row.status === 'ConflictRefused'
    kids.push(el('div', { className: 'gap' },
      el('div', { className: bad ? 'short' : '', textContent: `${(row.min_sep_nm_x100 / 100).toFixed(2)} nm` }, el('small', { textContent: 'sideways' })),
      el('div', { className: bad ? 'short' : '', textContent: `${say(row.min_sep_ft)} ft` }, el('small', { textContent: 'up or down' })),
      el('div', { textContent: row.closest_with }, el('small', { textContent: `closest, in ${row.closest_at_s} s` }))))
  } else if (row?.status === 'Verified') kids.push(el('p', { className: 'why', textContent: 'Nobody else is in the sky.' }))
  if (v.error) kids.push(el('p', { className: 'why', textContent: v.error }))
  if (row) {
    const reached = { Proposed: 1, Checking: 1, Verified: 2, ConflictRefused: row.sep_verified ? 2 : 1, Approved: 3, Active: 4, Completed: 5, Cancelled: 0 }[row.status]
    if (reached) kids.push(el('ol', { className: 'rail' }, ...STAGES.map((name, i) => el('li', { className: i < reached ? 'done' : refused && i === reached ? 'stop' : '', textContent: name }))))
    const moves = nextMoves(v.id, row)
    if (moves.length) kids.push(el('div', { className: 'moves' }, ...moves))
  }
  box.replaceChildren(...kids)
  if (row && !waiting && !state.busy) box.scrollIntoView({ block: 'nearest', behavior: calm.matches ? 'auto' : 'smooth' })
}

function drawForce(s) {
  const others = Object.entries(s?.tracks ?? {}).filter(([id]) => id !== state.verdict?.id && id !== s.runway_34l_clearance && id !== s.runway_0725_clearance)
  if (!changed('force', others.map(([id]) => [id, state.clearances.get(id)?.status]))) return
  $('force').hidden = others.length === 0
  $('force-list').replaceChildren(...others.map(([id, t]) => el('li', {},
    el('b', { textContent: t.callsign }), el('span', { textContent: ` to ${say(t.target60 / 60)} ft, by ${t.role === 'FLOW' ? 'EMG' : t.role}` }),
    el('div', { className: 'moves' }, ...nextMoves(id, state.clearances.get(id))))))
}

function drawStory() {
  const d = state.place === 'drill' ? state.drill : null
  if (!changed('story', d && [d.id, d.steps])) return
  $('story').hidden = !d
  if (!d) return
  $('story-title').textContent = d.title
  $('story-steps').replaceChildren(...d.steps.map(({ text, bad }) => el('li', { className: bad ? 'bad' : '', textContent: text })))
}

const canvas = $('radar')
const ctx = canvas.getContext('2d')
const INK = { green: '73,242,166', amber: '255,181,71', red: '255,77,94', pale: '213,233,224' }
const paint = (name, alpha) => `rgba(${INK[name]},${alpha})`
const MONO = 'ui-monospace, "SF Mono", Menlo, Consolas, monospace'
const COAST = [[-32.93, 151.79], [-33.09, 151.67], [-33.28, 151.58], [-33.45, 151.45], [-33.58, 151.33], [-33.71, 151.31], [-33.82, 151.3], [-33.891, 151.28], [-33.95, 151.262], [-34.0, 151.247], [-34.015, 151.232], [-34.06, 151.16], [-34.17, 151.07], [-34.23, 150.99], [-34.42, 150.91], [-34.48, 150.92], [-34.58, 150.87], [-34.67, 150.86], [-34.9, 150.77], [-35.05, 150.8]]
  .map(([lat, lon]) => ({ x: (lon - 151.1772) * 179_172_000, y: (lat + 33.9461) * 216_000_000 }))
const TOWNS = [['Gosford', -33.425, 151.342], ['Wollongong', -34.424, 150.893], ['Katoomba', -33.714, 150.311], ['Newcastle', -32.927, 151.78]].map(([name, lat, lon]) => ({ name, x: (lon - 151.1772) * 179_172_000, y: (lat + 33.9461) * 216_000_000 }))
const RUNWAYS = [{ key: '34L', ends: ['16R', '34L'], bearing: 167, nm: 2.14, at: { x: -0.05, y: 0.02 } }, { key: '07/25', ends: ['07', '25'], bearing: 74, nm: 1.37, at: { x: 0, y: 0.3 } }]

let view = { w: 0, h: 0, cx: 0, cy: 0, scale: 1 }
let placed = []
const slots = new Map()

function fit() {
  const { width, height } = canvas.getBoundingClientRect()
  const dpr = Math.min(devicePixelRatio || 1, 2)
  if (canvas.width !== Math.round(width * dpr) || canvas.height !== Math.round(height * dpr)) {
    canvas.width = Math.round(width * dpr)
    canvas.height = Math.round(height * dpr)
  }
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
  view = { w: width, h: height, cx: width / 2, cy: height / 2, scale: (Math.min(width, height) / 2 - 16) / (state.range * NM) }
}
const spot = p => ({ x: view.cx + p.x * view.scale, y: view.cy - p.y * view.scale })
const line = (from, to) => { ctx.beginPath(); ctx.moveTo(from.x, from.y); ctx.lineTo(to.x, to.y); ctx.stroke() }

function drawGround(s, beam) {
  ctx.fillStyle = '#070a0a'
  ctx.fillRect(0, 0, view.w, view.h)
  const reach = Math.hypot(view.w, view.h) / 2
  if (!calm.matches) {
    const glow = ctx.createConicGradient(beam - Math.PI / 2, view.cx, view.cy)
    glow.addColorStop(0, paint('green', 0))
    glow.addColorStop(.8, paint('green', 0))
    glow.addColorStop(1, paint('green', .13))
    ctx.fillStyle = glow
    ctx.beginPath()
    ctx.arc(view.cx, view.cy, reach, 0, 7)
    ctx.fill()
    ctx.strokeStyle = paint('green', .4)
    ctx.lineWidth = 1
    line({ x: view.cx, y: view.cy }, { x: view.cx + Math.sin(beam) * reach, y: view.cy - Math.cos(beam) * reach })
  }
  ctx.lineWidth = 1.2
  ctx.strokeStyle = '#2b403b'
  ctx.beginPath()
  COAST.map(spot).forEach((p, i) => (i ? ctx.lineTo(p.x, p.y) : ctx.moveTo(p.x, p.y)))
  ctx.stroke()
  ctx.font = `12px ${MONO}`
  ctx.fillStyle = '#526b63'
  ctx.textAlign = 'left'
  for (const t of TOWNS) { const p = spot(t); ctx.fillRect(p.x - 1.5, p.y - 1.5, 3, 3); ctx.fillText(t.name, p.x + 7, p.y + 4) }
  ctx.lineWidth = 1
  for (const nm of state.range > 40 ? [10, 25, 50] : state.range > 20 ? [5, 10, 25] : [2, 5, 10]) {
    ctx.strokeStyle = paint('green', .17)
    ctx.beginPath()
    ctx.arc(view.cx, view.cy, nm * NM * view.scale, 0, 7)
    ctx.stroke()
    ctx.fillStyle = '#5f8175'
    ctx.textAlign = 'center'
    ctx.fillText(`${nm}`, view.cx, view.cy - nm * NM * view.scale - 5)
  }
  const edge = Math.min(view.w, view.h) / 2 - 8
  ctx.strokeStyle = paint('green', .3)
  for (let d = 0; d < 360; d += 10) {
    const long = d % 30 === 0 ? 9 : 4
    line({ x: view.cx + Math.sin(rad(d)) * edge, y: view.cy - Math.cos(rad(d)) * edge }, { x: view.cx + Math.sin(rad(d)) * (edge - long), y: view.cy - Math.cos(rad(d)) * (edge - long) })
  }
  const held = { '34L': s?.runway_34l_flight, '07/25': s?.runway_0725_flight }
  const busy = held['34L'] || held['07/25']
  const real = 2.14 * NM * view.scale
  const grow = Math.max(1, 44 / real)
  for (const r of RUNWAYS) {
    const half = (r.nm * NM * view.scale * grow) / 2
    const c = { x: view.cx + r.at.x * NM * view.scale * grow, y: view.cy - r.at.y * NM * view.scale * grow }
    const [sx, sy] = [Math.sin(rad(r.bearing)) * half, -Math.cos(rad(r.bearing)) * half]
    ctx.lineWidth = Math.max(4, real * grow * .05)
    ctx.strokeStyle = held[r.key] ? paint('green', 1) : busy ? paint('red', .55) : '#8aa39b'
    if (held[r.key]) { ctx.shadowColor = paint('green', .9); ctx.shadowBlur = 14 }
    line({ x: c.x - sx, y: c.y - sy }, { x: c.x + sx, y: c.y + sy })
    ctx.shadowBlur = 0
    if (state.range <= 30) {
      ctx.fillStyle = held[r.key] ? paint('green', 1) : '#8aa39b'
      ctx.textAlign = 'center'
      const out = (half + 13) / half
      ctx.fillText(r.ends[0], c.x - sx * out, c.y - sy * out + 4)
      ctx.fillText(r.ends[1], c.x + sx * out, c.y + sy * out + 4)
    }
  }
}

function pathOf(p, { hdg, spd } = {}) {
  if (hdg == null && spd == null) return { x: p.x, y: p.y, vx: p.vx, vy: p.vy }
  const speed = spd == null ? p.gs : spd * 1000
  const heading = rad(hdg ?? p.trk)
  return { x: p.x, y: p.y, vx: speed * Math.sin(heading), vy: speed * Math.cos(heading) }
}
const along = (p, seconds) => ({ x: p.x + p.vx * seconds, y: p.y + p.vy * seconds })
const optional = n => (n === -1 || n === '' || n == null ? null : Number(n))

function drawPaths(s, planes) {
  ctx.lineWidth = 1.5
  for (const t of Object.values(s?.tracks ?? {})) {
    const age = serverNow() / 1000 - t.t0
    if (age > LOOKAHEAD_S) continue
    ctx.strokeStyle = paint('green', .55)
    ctx.setLineDash([])
    line(spot(along(t, age)), spot(along(t, LOOKAHEAD_S)))
  }
  const v = state.verdict
  const row = v && state.clearances.get(v.id)
  const isConflict = row?.status === 'ConflictRefused' && /live_traffic|active_clearance/.test(row.conflict_source) && row.closest_at_s >= 0
  if (isConflict && v.seen?.planes[v.input.callsign]) {
    const own = pathOf(v.seen.planes[v.input.callsign], { hdg: optional(row.target_hdg_deg), spd: optional(row.target_spd_kt) })
    const track = v.seen.tracks.find(t => t.callsign === row.closest_with)
    const other = row.conflict_source === 'active_clearance' && track ? { ...track, ...along(track, v.seen.at / 1000 - track.t0) } : v.seen.planes[row.closest_with]
    if (other) {
      const [a, b] = [spot(along(own, row.closest_at_s)), spot(along(other, row.closest_at_s))]
      ctx.setLineDash([6, 5])
      ctx.strokeStyle = paint('red', .8)
      line(spot(own), a)
      line(spot(other), b)
      ctx.setLineDash([])
      ctx.lineWidth = 2.5
      ctx.strokeStyle = paint('red', 1)
      line(a, b)
      for (const p of [a, b]) { ctx.beginPath(); ctx.arc(p.x, p.y, 6, 0, 7); ctx.stroke() }
      const text = `${(row.min_sep_nm_x100 / 100).toFixed(2)} nm, ${say(row.min_sep_ft)} ft`
      const mid = { x: (a.x + b.x) / 2, y: Math.min(a.y, b.y) - 24 }
      ctx.font = `600 14px ${MONO}`
      const width = ctx.measureText(text).width + 16
      ctx.fillStyle = paint('red', 1)
      ctx.fillRect(mid.x - width / 2, mid.y - 13, width, 23)
      ctx.fillStyle = '#1f0206'
      ctx.textAlign = 'center'
      ctx.fillText(text, mid.x, mid.y + 4)
      placed.push({ x: mid.x - width / 2, y: mid.y - 13, w: width, h: 23 })
    }
    return
  }
  const p = planes[state.selected]
  if (p) {
    const path = pathOf(p, { hdg: optional($('hdg').value), spd: optional($('spd').value) })
    ctx.setLineDash([3, 5])
    ctx.strokeStyle = paint('pale', .6)
    line(spot(path), spot(along(path, LOOKAHEAD_S)))
    ctx.setLineDash([])
  }
}

function drawPlanes(s, planes, beam, now) {
  const refused = state.verdict && state.clearances.get(state.verdict.id)
  const bad = refused?.status === 'ConflictRefused' && /live_traffic|active_clearance/.test(refused.conflict_source) ? [state.verdict.input.callsign, refused.closest_with] : []
  const cleared = new Set(Object.values(s?.tracks ?? {}).map(t => t.callsign))
  const rank = name => (name === state.selected ? 0 : bad.includes(name) ? 1 : cleared.has(name) ? 2 : 3)
  const names = Object.keys(planes).sort((a, b) => rank(a) - rank(b) || (a < b ? -1 : 1))
  const small = view.w < 560
  for (const name of names) {
    const p = planes[name]
    const at = spot(p)
    if (at.x < -40 || at.y < -40 || at.x > view.w + 40 || at.y > view.h + 40) continue
    const isMayday = s.emergency_active && s.emergency_callsign === name
    const strong = rank(name) < 3 || isMayday
    const bearing = Math.atan2(p.x, p.y)
    const since = (((beam - bearing) % (2 * Math.PI)) + 2 * Math.PI) % (2 * Math.PI)
    const lit = calm.matches || strong ? 1 : .62 + .38 * Math.exp(-since * .9)
    const ink = isMayday || bad.includes(name) ? 'red' : cleared.has(name) || name === state.selected ? 'green' : 'pale'
    ctx.fillStyle = paint(ink === 'pale' ? 'green' : ink, .3)
    for (const t of state.trails.get(`${sectorId()}/${name}`) ?? []) { const q = spot(t); ctx.fillRect(q.x - 1.2, q.y - 1.2, 2.4, 2.4) }
    if (isMayday) {
      const beat = calm.matches ? .5 : (now / 1400) % 1
      ctx.lineWidth = 2
      ctx.strokeStyle = paint('red', 1 - beat)
      ctx.beginPath()
      ctx.arc(at.x, at.y, 9 + beat * 26, 0, 7)
      ctx.stroke()
    }
    ctx.lineWidth = 1.5
    ctx.strokeStyle = paint(ink === 'pale' ? 'green' : ink, .7 * lit)
    line(at, spot(along(p, 60)))
    ctx.save()
    ctx.translate(at.x, at.y)
    ctx.rotate(Math.atan2(p.vx, p.vy))
    ctx.fillStyle = paint(ink === 'pale' ? 'green' : ink, lit)
    ctx.beginPath()
    ctx.moveTo(0, -9)
    ctx.lineTo(6.5, 7)
    ctx.lineTo(0, 3.5)
    ctx.lineTo(-6.5, 7)
    ctx.fill()
    ctx.restore()
    if (name === state.selected) {
      ctx.strokeStyle = paint('green', 1)
      ctx.lineWidth = 1.5
      ctx.strokeRect(at.x - 12, at.y - 12, 24, 24)
    }
    if (small && !strong && names.length > 14 && state.range > 40) continue
    drawLabel(name, p, at, ink, lit, isMayday)
  }
}

function drawLabel(name, p, at, ink, lit, isMayday) {
  const height = p.alt >= 10_000 ? `FL${Math.round(p.alt / 100)}` : `${say(p.alt)} ft`
  const lines = [isMayday ? `${name} 7700` : name, `${height}${p.rate > 250 ? ' ↑' : p.rate < -250 ? ' ↓' : ''}`, `${Math.round(p.gs / 1000)} kt`]
  ctx.font = `600 13px ${MONO}`
  const w = Math.max(...lines.map(l => ctx.measureText(l).width)) + 4
  const h = 44
  const options = [[14, -h / 2 - 12], [14, 8], [-w - 14, -h / 2 - 12], [-w - 14, 8], [-w / 2, -h - 14], [-w / 2, 16], [34, -h - 20], [-w - 34, -h - 20], [34, 26], [-w - 34, 26]]
  const cost = ([dx, dy]) => {
    const box = { x: at.x + dx, y: at.y + dy, w, h }
    const off = box.x < 4 || box.y < 4 || box.x + w > view.w - 4 || box.y + h > view.h - 4 ? 4000 : 0
    return placed.reduce((sum, o) => sum + Math.max(0, Math.min(box.x + w, o.x + o.w) - Math.max(box.x, o.x)) * Math.max(0, Math.min(box.y + h, o.y + o.h) - Math.max(box.y, o.y)), off)
  }
  let pick = slots.get(name) ?? 0
  if (cost(options[pick]) > 0) pick = options.map(cost).reduce((best, c, i, all) => (c < all[best] ? i : best), 0)
  slots.set(name, pick)
  const [dx, dy] = options[pick]
  const box = { x: at.x + dx, y: at.y + dy, w, h }
  placed.push(box, { x: at.x - 7, y: at.y - 7, w: 14, h: 14 })
  if (pick > 5) { ctx.strokeStyle = paint(ink, .35); ctx.lineWidth = 1; line(at, { x: dx > 0 ? box.x - 3 : box.x + w, y: box.y + h / 2 }) }
  ctx.textAlign = 'left'
  ctx.fillStyle = 'rgba(7,10,10,.72)'
  ctx.fillRect(box.x - 1, box.y, w + 2, h)
  ctx.fillStyle = paint(ink, lit)
  ctx.fillText(lines[0], box.x + 2, box.y + 12)
  ctx.font = `12.5px ${MONO}`
  ctx.fillStyle = paint(ink, .84 * lit)
  ctx.fillText(lines[1], box.x + 2, box.y + 27)
  ctx.fillText(lines[2], box.x + 2, box.y + 41)
}

function frame(now) {
  fit()
  const s = sector()
  const beam = ((now / 6000) % 1) * 2 * Math.PI
  const planes = planesNow()
  placed = [{ x: view.cx - 26, y: view.cy - 26, w: 52, h: 52 }]
  drawGround(s, beam)
  if (s) {
    drawPaths(s, planes)
    drawPlanes(s, planes, beam, now)
  }
  requestAnimationFrame(frame)
}

canvas.addEventListener('click', e => {
  const box = canvas.getBoundingClientRect()
  const here = { x: e.clientX - box.left, y: e.clientY - box.top }
  const near = Object.entries(planesNow()).map(([name, p]) => ({ name, far: Math.hypot(spot(p).x - here.x, spot(p).y - here.y) })).sort((a, b) => a.far - b.far)[0]
  if (near && near.far < 34) choose(near.name)
})
canvas.addEventListener('keydown', e => {
  const way = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key]
  if (!way) return
  e.preventDefault()
  const names = Object.entries(planesNow()).sort(([, a], [, b]) => Math.atan2(a.x, a.y) - Math.atan2(b.x, b.y)).map(([name]) => name)
  if (names.length) choose(names[(names.indexOf(state.selected) + way + names.length) % names.length])
})
canvas.addEventListener('wheel', e => {
  e.preventDefault()
  setRange(Math.min(70, Math.max(6, state.range * Math.exp(e.deltaY * .0015))))
}, { passive: false })
for (const b of document.querySelectorAll('[data-range]')) b.onclick = () => setRange(Number(b.dataset.range))

$('flight').onchange = e => choose(e.target.value)
$('alt').oninput = sayAltitude
$('runway').onchange = () => {
  const role = document.querySelector('[name="role"]:checked').value
  if (document.querySelector('[name="runway"]:checked').value && role !== 'EMG') document.querySelector('[name="role"][value="TWR"]').checked = true
}
$('role').onchange = e => { if (e.target.value === 'APP' || e.target.value === 'DEP') document.querySelector('[name="runway"][value=""]').checked = true }
$('propose').onsubmit = async e => {
  e.preventDefault()
  $('go').disabled = true
  await propose(sectorId(), {
    callsign: state.selected, controller_role: document.querySelector('[name="role"]:checked').value, target_alt_ft: Number($('alt').value),
    target_hdg_deg: optional($('hdg').value) ?? -1, target_spd_kt: optional($('spd').value) ?? -1, runway: document.querySelector('[name="runway"]:checked').value,
  })
  drawDesk()
}
const tryOut = act => async () => {
  if (state.busy) return
  state.busy = true
  drawDesk()
  const said = await act()
  state.busy = false
  if (said?.error) tellError(said.error)
  drawDesk()
}
$('try-conflict').onclick = tryOut(simulateConflict)
$('try-emergency').onclick = tryOut(simulateEmergency)
$('see-live').onclick = $('story-leave').onclick = () => look('live')
$('see-drill').onclick = () => look('drill')

async function showProof() {
  const { wasm, parity, rules, mutations } = await (await fetch('proof.json')).json()
  const both = rules.filter(r => r.smt && r.bfs).length
  $('p-rules').textContent = `${both}/${rules.length} safety rules proved, BFS + Z3`
  $('p-mutations').textContent = `${mutations.filter(m => m.refused).length}/${mutations.length} safety mutations refused`
  $('p-parity').textContent = `${say(parity.cases)} cases, ${parity.mismatches} differ from the Rust checker`
  $('p-wasm').textContent = `sepcheck.wasm ${wasm.blake3.slice(0, 16)}, ${(wasm.bytes / 1024).toFixed(0)} KB, built in ${(wasm.build_ms / 1000).toFixed(2)} s`
  $('proof-all').replaceChildren(
    el('section', {}, el('h2', { textContent: 'What can never happen' }), el('ul', {}, ...rules.map(r => el('li', { textContent: r.says }, el('small', { textContent: `${r.name}: every value, ${r.smt}; ${r.bfs} walked` }))))),
    el('section', {}, el('h2', { textContent: 'Take a check out, and it is not admitted' }), el('ul', {}, ...mutations.map(m => el('li', { textContent: `${m.what[0].toUpperCase()}${m.what.slice(1)}.` }, el('small', { textContent: `${m.name}: ${m.refused ? 'refused' : 'not refused'} by ${m.by === 'SMT' ? 'Z3' : 'BFS'}, ${m.rule}` })))),
      el('h2', { textContent: 'The separation check', style: 'margin-top:22px' }), el('p', { textContent: `Pure Blood, compiled to WebAssembly with no imports. It follows a clearance for 300 seconds and wants 5 nm or 1,000 ft from everyone at each of 21 steps. On ${say(parity.cases)} cases it gave the same answer as the Rust module that it was ported from.` }), el('small', { textContent: `BLAKE3 ${wasm.blake3}` })))
}
$('proof-open').onclick = () => {
  const open = $('proof-all').hidden
  $('proof-all').hidden = !open
  $('proof-open').setAttribute('aria-expanded', String(open))
}

sayAltitude()
setInterval(() => { drawTop(); drawRunways(sector()) }, 1000)
requestAnimationFrame(frame)
showProof()
fetch('cases.json').then(r => r.json()).then(c => { recorded = c; drawDesk() })
connect()

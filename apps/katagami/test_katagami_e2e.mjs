// Katagami's design commons end to end: admission, versions of it that are broken on purpose, and a node that takes a
// dress from its author's draft to what the public reads. Callers prove who they are with signed tokens.
//
//   node test_katagami_e2e.mjs <temper-blood to serve> [<temper-blood to admit>] [--dress <file.css>]
//
// With cvc5 and carcara on the PATH, and a temper-blood to admit that checks proofs, every rule has to be proved.
import { spawn, spawnSync } from 'node:child_process'
import { createHmac, randomBytes } from 'node:crypto'
import { existsSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const args = process.argv.slice(2)
const at = args.indexOf('--dress')
const dressFile = at < 0 ? null : args.splice(at, 2)[1]
if (!args[0]) { console.error('usage: node test_katagami_e2e.mjs <temper-blood to serve> [<temper-blood to admit>] [--dress <file.css>]'); process.exit(2) }
const [server, admitter] = [resolve(args[0]), resolve(args[1] ?? args[0])]
const file = join(dirname(fileURLToPath(import.meta.url)), 'katagami.qnt')
const source = readFileSync(file, 'utf8')
const css = dressFile ? readFileSync(dressFile, 'utf8') : ':root{--k-page:#ECE3CE;--k-ink:#122A47}'
const dir = mkdtempSync(join(tmpdir(), 'katagami-e2e-'))

let failed = 0
function check(what, ok, note = '') {
  if (!ok) failed++
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${what}${note ? `\n        ${note}` : ''}`)
}
const onPath = name => process.env.PATH.split(':').some(d => d && existsSync(join(d, name)))
const admit = (path, ...more) => {
  const run = spawnSync(admitter, ['admit', ...more, path], { encoding: 'utf8', maxBuffer: 1 << 26 })
  return { code: run.status, text: run.stdout + run.stderr }
}
const count = (text, what) => text.split(what).length - 1

// ---- Admission

const rules = [...source.matchAll(/= (?:step_)?rule\(/g)].length
const proving = onPath('cvc5') && onPath('carcara')
const sheet = admit(file, ...(proving ? ['--smt'] : []))
check('it is admitted, and the walk reached every status and every move', sheet.code === 0 && !/UNREACHED|NOT CHECKED|no run (reached|could make)/.test(sheet.text), `exit ${sheet.code}`)
if (proving) {
  const [proved, checked] = [count(sheet.text, 'Unbounded SMT Proved for all values'), count(sheet.text, 'Checked by carcara')]
  check(`all ${rules} rules are proved for all values, and carcara has checked each proof`, proved === rules && checked === rules && !/NOT PROVED|REJECTED|not proved/.test(sheet.text), `${proved} proved, ${checked} checked`)
} else {
  console.log('SKIP  the proofs: no cvc5 and carcara on the PATH')
}

// Each breaks one thing in the Dress alone.
const [before, dress] = source.split(/(?=module dress_record \{)/)
const broken = (what, from, to) => {
  if (dress.split(from).length !== 2) throw new Error(`the Dress no longer has one \`${from}\``)
  return { what, text: before + dress.replace(from, to) }
}
const UNREVIEWED = broken('publishing what nobody approved', 'from: Statuses([Approved, Unpublished])', 'from: Statuses([Submitted, Approved, Unpublished])')
const plants = [
  [UNREVIEWED, 'published_is_what_was_approved'],
  [broken('editing what is published', 'from: Statuses([Draft, Approved, Rejected, Unpublished])', 'from: Statuses([Draft, Approved, Rejected, Unpublished, Published])'), 'published_never_changes'],
  [broken('a refusal with no reason', 'require(i.reason != "", "Tell the author why."),', ''), 'refusal_has_a_reason'],
  [broken('a count that goes down', 'submissions: t.submissions + 1', 'submissions: t.submissions - 1'), 'submissions_are_counted'],
]
for (const [{ what, text }, rule] of plants) {
  const path = join(dir, 'broken.qnt')
  writeFileSync(path, text)
  const run = admit(path)
  const said = run.text.split('\n').filter(l => l.trim())
  const from = said.findIndex(l => l.includes('NOT ADMITTED'))
  check(`${what} is not admitted: ${rule}`, run.code === 1 && from >= 0 && run.text.includes(rule), said.slice(from, from + 9).map(l => l.trim().slice(0, 150)).join('\n        '))
}

// ---- A node

const secret = randomBytes(24).toString('hex')
const port = await new Promise(done => { const s = createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => done(port)) }) })
const log = openSync(join(dir, 'node.log'), 'w')
const child = spawn(server, ['serve', '--node', 'k1', '--port', String(port), '--sql-dir', join(dir, 'sql')], { stdio: ['ignore', log, log], env: { ...process.env, TEMPER_JWT_SECRET: secret } })
process.on('exit', () => { child.kill('SIGKILL'); rmSync(dir, { recursive: true, force: true }) })

function token(claims) {
  const packed = value => Buffer.from(JSON.stringify(value)).toString('base64url')
  const signed = `${packed({ alg: 'HS256', typ: 'JWT' })}.${packed({ exp: Math.floor(Date.now() / 1000) + 600, ...claims })}`
  return `${signed}.${createHmac('sha256', secret).update(signed).digest('base64url')}`
}
const OWNER = token({ sub: 'owen', roles: ['owner'] })
const CURATOR = token({ sub: 'cora', roles: ['curator'] })
const ANA = token({ sub: 'ana' })
const ANAS_AGENT = token({ sub: 'ana', agent: 'claude', agent_kind: 'assistant' })
const BEN = token({ sub: 'ben' })
const PUBLIC = null

const base = `http://127.0.0.1:${port}`
async function ask(method, path, who, body) {
  const answer = await fetch(base + path, { method, headers: { ...(who ? { authorization: `Bearer ${who}` } : {}), 'content-type': 'application/json' }, body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body) })
  const text = await answer.text()
  let json = {}
  try { json = JSON.parse(text) } catch { /* not JSON */ }
  return { status: answer.status, json, text }
}
for (let i = 0; ; i++) {
  try { await fetch(base); break } catch { if (i > 200) throw new Error(`no node: ${readFileSync(join(dir, 'node.log'), 'utf8')}`); await new Promise(n => setTimeout(n, 50)) }
}
const APP = '/automatons/katagami'
const move = (who, record, id, name, input = {}) => ask('POST', `${APP}/${record}/${id}/${name}`, who, input)
const read = (who, record, id) => ask('GET', `${APP}/${record}/${id}`, who)
const list = (who, record, filter = '') => ask('GET', `${APP}/${record}${filter ? `?$filter=${encodeURIComponent(filter)}` : ''}`, who)
const rows = answer => answer.json.rows ?? []
const says = answer => `${answer.status} ${answer.json.code ?? ''} ${answer.json.reason ?? answer.json.status ?? ''}`.trim()
const isRefused = (what, answer, status, code) => check(what, answer.status === status && (!code || answer.json.code === code), says(answer))
const isMade = (what, answer) => check(what, answer.status === 200 || answer.status === 201, says(answer))

const deployed = await ask('POST', '/automatons', OWNER, source)
check('it deploys', deployed.status < 300, deployed.text.slice(0, 120))

const DRESS = { slug: 'bluet', name: 'Bluet', summary: 'A cyanotype field archive', tags: ['cyanotype', 'paper'], parents: [], credit: 'After the first cyanotype herbaria', made_with: '', language: 'bluet', css, kit_version: 1 }
const hidden = async what => {
  const [one, all] = [await read(PUBLIC, 'Dress', 'd1'), await list(PUBLIC, 'Dress')]
  check(`the public can't see it ${what}`, one.status !== 200 && !one.text.includes('Bluet') && !all.text.includes('Bluet'), `read ${says(one)}, list ${all.status} with ${rows(all).length} rows`)
}

isRefused('someone not signed in makes nothing', await move(PUBLIC, 'Dress', 'd0', 'create', DRESS), 403)
isMade("Ana's agent makes a draft for her", await move(ANAS_AGENT, 'Dress', 'd1', 'create', { ...DRESS, css: '' }))
await hidden('as a draft')
check('and can\'t tell it from one that is not there', (await read(PUBLIC, 'Dress', 'd1')).text === (await read(PUBLIC, 'Dress', 'no-such')).text)
isRefused("Ben can't edit it", await move(BEN, 'Dress', 'd1', 'edit', { ...DRESS, name: 'Mine now' }), 403)
isRefused('it is not submitted without its CSS', await move(ANA, 'Dress', 'd1', 'submit', { note: '' }), 400, 'GuardRefused')
isMade('Ana gives it its CSS', await move(ANA, 'Dress', 'd1', 'edit', DRESS))
isMade('Ana submits it', await move(ANA, 'Dress', 'd1', 'submit', { note: 'The first one' }))
await hidden('while it waits')
isRefused("Ana can't approve her own", await move(ANA, 'Dress', 'd1', 'approve'), 403)
isRefused("Ana can't edit what a curator is looking at", await move(ANA, 'Dress', 'd1', 'edit', DRESS), 400, 'PlaceRefused')
isRefused("nobody opens a submission by hand", await move(ANA, 'Submission', 's1', 'open', { item_type: 'Dress', item: 'd1', item_name: 'Bluet', version: 9, note: '' }), 403)

const queue = await list(CURATOR, 'Submission', "status eq 'Pending'")
const first = rows(queue)[0]
check('it is in the curators\' queue', rows(queue).length === 1 && first?.fields.item === 'd1' && first.fields.version === 2 && first.fields.note === 'The first one', JSON.stringify(first?.fields))
check('Ben sees no submissions', rows(await list(BEN, 'Submission')).length === 0)
isRefused('a curator says why', await move(CURATOR, 'Dress', 'd1', 'reject', { reason: '' }), 400, 'GuardRefused')
isMade('a curator declines it', await move(CURATOR, 'Dress', 'd1', 'reject', { reason: 'The ink is too light.' }))
const declined = await read(ANA, 'Submission', first?.id)
check('Ana reads why', declined.json.row?.status === 'Declined' && declined.json.row.curator_note === 'The ink is too light.' && declined.json.row.decided_by === 'cora', JSON.stringify(declined.json.row))

isMade('Ana edits it', await move(ANA, 'Dress', 'd1', 'edit', { ...DRESS, summary: 'With a darker ink' }))
isMade('Ana submits it again', await move(ANA, 'Dress', 'd1', 'submit', { note: '' }))
isMade('a curator approves it', await move(CURATOR, 'Dress', 'd1', 'approve'))
await hidden('before it is published')
isRefused("Ana can't publish it", await move(ANA, 'Dress', 'd1', 'publish'), 403)
isMade('a curator publishes it', await move(CURATOR, 'Dress', 'd1', 'publish'))

const shown = await read(PUBLIC, 'Dress', 'd1')
const fields = shown.json.row ?? {}
check('the public reads it, CSS and all', shown.status === 200 && fields.css === css && fields.status === 'Published', `${css.length} characters of CSS, fields ${Object.keys(fields).join(', ')}`)
check('and not who made or approved it', 'css' in fields && !['author', 'approved_by', 'curator_note', 'submission'].some(f => f in fields) && !/"(ana|cora)"/.test(shown.text))
const worn = await ask('GET', "/apps/katagami/tdata/Dress?$filter=language%20eq%20'bluet'&$select=slug,name,css", PUBLIC)
check('My Look finds it by its language, at the path that UniKon reads', worn.status === 200 && rows(worn).length === 1 && rows(worn)[0].fields.css === css, `GET /apps/katagami/tdata/Dress?$filter=language eq 'bluet'`)
isRefused("someone else's edit of it is refused", await move(BEN, 'Dress', 'd1', 'edit', { ...DRESS, css: '*{display:none}' }), 403)
isRefused("an edit by someone not signed in is refused", await move(PUBLIC, 'Dress', 'd1', 'edit', { ...DRESS, css: '*{display:none}' }), 403)
isRefused("so is its author's while it is published", await move(ANA, 'Dress', 'd1', 'edit', DRESS), 400, 'PlaceRefused')
isRefused("Ben can't take it down", await move(BEN, 'Dress', 'd1', 'unpublish', { reason: 'no' }), 403)

const evolve = who => ask('POST', `${APP}/evolve`, who, { base_version: 1, source: UNREVIEWED.text })
isRefused("a curator can't change the rules", await evolve(CURATOR), 403)
const evolved = await evolve(OWNER)
check('and a version that publishes what nobody approved is refused to the owner too', evolved.status === 422 && evolved.text.includes('published_is_what_was_approved'), evolved.text.slice(0, 260))

isMade('a curator takes it down', await move(CURATOR, 'Dress', 'd1', 'unpublish', { reason: 'A broken font' }))
await hidden('once it is taken down')
isMade('and puts the same version back', await move(CURATOR, 'Dress', 'd1', 'publish'))
isMade('takes it down again', await move(CURATOR, 'Dress', 'd1', 'unpublish', { reason: 'A broken font' }))
isMade('Ana mends it', await move(ANA, 'Dress', 'd1', 'edit', { ...DRESS, css: `${css}\n` }))
isRefused('what she changed needs a new approval', await move(CURATOR, 'Dress', 'd1', 'publish'), 400, 'PlaceRefused')

// The other kinds, from draft to public. Each opens and closes a submission of its own.
const COMMON = { name: 'One', summary: '', tags: [], parents: [], credit: '', made_with: '', picture: 'https://katagami.ai/p.png' }
const kinds = {
  Ingredient: { kind: 'design_language', content: '# Bluet', tokens: '{"color":{}}' },
  Recipe: { dish_url: 'https://katagami.ai/x', ingredients: '[{"type":"Ingredient","slug":"one","role":"look"}]', method: '# RECIPE.md' },
  MotionStyle: { style: '{"pace":{}}', sample: '{"title":"A sample"}' },
  Character: { profile: '{"role":"guide"}', media: '{"sheet":"fl-1"}' },
}
for (const [record, own] of Object.entries(kinds)) {
  const steps = [
    await move(ANA, record, 'one', 'create', { slug: 'one', ...COMMON, ...own }), await move(ANA, record, 'one', 'submit', { note: '' }),
    await move(CURATOR, record, 'one', 'approve'), await move(CURATOR, record, 'one', 'publish'), await read(PUBLIC, record, 'one'),
  ]
  const accepted = rows(await list(CURATOR, 'Submission', `item_type eq '${record}'`))
  check(`${record}: draft, submitted, approved, published, read by the public`, steps.every(s => s.status < 300) && accepted.length === 1 && accepted[0].fields.status === 'Accepted', steps.map(s => s.status).join(' '))
}
const odd = await move(ANA, 'Ingredient', 'two', 'create', { slug: 'two', ...COMMON, ...kinds.Ingredient, kind: 'spell' })
isRefused('an ingredient of a sixth kind is refused', odd, 400, 'GuardRefused')
isMade('a palette may be drafted without tokens', await move(ANA, 'Ingredient', 'three', 'create', { slug: 'three', ...COMMON, kind: 'palette', content: '{}', tokens: '' }))
isRefused('and is not submitted without them', await move(ANA, 'Ingredient', 'three', 'submit', { note: '' }), 400, 'GuardRefused')

const events = await ask('GET', `${APP}/Dress/d1/events`, CURATOR)
const made = (events.json.events ?? events.json.rows ?? []).map(e => e.move ?? e.move_name)
check("the dress's history has every move in order", made.join(' ') === 'create edit submit link reject edit submit link approve publish unpublish publish unpublish edit', made.join(' ') || events.text.slice(0, 200))

console.log(failed ? `\n${failed} FAILED` : '\nall passed')
process.exit(failed ? 1 : 0)

// Has Lean prove every rewrite in pkg/admit/proof_rules.blood, which Carcara takes for true.
//
//   node scripts/prove_rules.mjs [<lean>] [--rules <file.eo>] [--keep <file.lean>]
//
// Each rewrite is turned into a Lean theorem, for all values of its arguments, so the text that is proved is the text
// that Carcara is given. Exits 0 only if Lean proves them all and leans on nothing but its own three axioms.
//
// - SMT-LIB doesn't say what `x div 0` and `x mod 0` are, and Lean says 0 and x. So here they are any function of x,
//   and a rewrite that needs them to be something can't be proved.
// - `:list` stands for any number of arguments of `and`, `or` or `+`. Here it is what those come to, which is any
//   value. That is only so while it stays under one operator, which is checked.
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs'
import { spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const args = process.argv.slice(2)
const flag = name => { const at = args.indexOf(name); return at < 0 ? null : args.splice(at, 2)[1] }
const keep = flag('--keep')
const rulesFile = flag('--rules')
const lean = args[0] ?? 'lean'
const source = rulesFile
  ? readFileSync(rulesFile, 'utf8')
  : readFileSync(join(dirname(fileURLToPath(import.meta.url)), '../pkg/admit/proof_rules.blood'), 'utf8').match(/r#"\n([\s\S]*?)"#/)[1]

/** The text as nested arrays of words. */
function read(text) {
  const stack = [[]]
  for (const [word] of text.replace(/;.*/g, '').matchAll(/[()]|[^\s()]+/g)) {
    if (word === '(') stack.push([])
    else if (word === ')') { const done = stack.pop(); stack.at(-1).push(done) }
    else stack.at(-1).push(word)
  }
  if (stack.length !== 1) throw new Error('unbalanced parentheses')
  return stack[0]
}

const SORTS = { Int: 'Int', Bool: 'Prop', '@T': 'α' }
const INFIX = { '=': '=', and: '∧', or: '∨', '=>': '→', '+': '+', '-': '-', '*': '*', '<': '<', '<=': '≤', '>': '>', '>=': '≥' }

function term(t, lists, under = '') {
  if (typeof t === 'string') {
    if (lists.has(t)) lists.get(t).add(under)
    if (t === 'true') return 'True'
    if (t === 'false') return 'False'
    if (/^\d+$/.test(t)) return `(${t} : Int)`
    if (!/^[A-Za-z]\w*$/.test(t)) throw new Error(`unknown word ${t}`)
    return t
  }
  const [op, ...rest] = t
  const said = rest.map(a => term(a, lists, op))
  if (op === 'not' && said.length === 1) return `(¬ ${said[0]})`
  if (op === '-' && said.length === 1) return `(- ${said[0]})`
  if (op === 'ite' && said.length === 3) return `(if ${said[0]} then ${said[1]} else ${said[2]})`
  if (op === 'div' && said.length === 2) return `(sdiv z ${said[0]} ${said[1]})`
  if (op === 'mod' && said.length === 2) return `(smod w ${said[0]} ${said[1]})`
  const many = op === 'and' || op === 'or' || op === '+'
  if (INFIX[op] && (many ? said.length >= 1 : said.length === 2)) return said.reduceRight((right, left) => `(${left} ${INFIX[op]} ${right})`)
  throw new Error(`no translation for ${JSON.stringify(t)}`)
}

const theorems = []
for (const rule of read(source)) {
  const [head, name, params, ...rest] = rule
  if (head !== 'declare-rare-rule') throw new Error(`not a rule: ${head}`)
  const part = key => { const at = rest.indexOf(key); return at < 0 ? null : rest[at + 1] }
  if (rest.length !== 2 * [':premises', ':args', ':conclusion'].filter(k => rest.includes(k)).length) throw new Error(`${name} says something more`)
  const lists = new Map()
  const binders = []
  for (const [p, sort, ...marks] of params) {
    if (sort === 'Type') { binders.push('{α : Type}'); continue }
    if (!SORTS[sort] || marks.some(m => m !== ':list')) throw new Error(`${name}: what is ${p}?`)
    if (marks.length) lists.set(p, new Set())
    binders.push(`(${p} : ${SORTS[sort]})`)
  }
  const premises = (part(':premises') ?? []).map((p, i) => `(h${i} : ${term(p, lists)})`)
  const goal = term(part(':conclusion'), lists)
  for (const [p, ops] of lists) if (ops.size !== 1 || ![...ops].every(o => ['and', 'or', '+'].includes(o))) throw new Error(`${name}: the list ${p} is under ${[...ops]}`)
  theorems.push({ name, text: `theorem «${name}» (z w : Int → Int) ${[...binders, ...premises].join(' ')} :\n    ${goal} := by smt_rule\n#print axioms «${name}»` })
}
if (theorems.length === 0 || new Set(theorems.map(t => t.name)).size !== theorems.length) throw new Error('no rules, or one twice')

const file = `set_option linter.unusedVariables false
attribute [local instance] Classical.propDecidable

noncomputable section

/-- SMT-LIB's division, where \`z\` is what it makes of a division by zero. -/
def sdiv (z : Int → Int) (a b : Int) : Int := if b = 0 then z a else a / b
def smod (w : Int → Int) (a b : Int) : Int := if b = 0 then w a else a % b

theorem mul_sign_le (p q : Int) : p * q ≤ 0 ↔ (p ≤ 0 ∧ q ≥ 0) ∨ (p ≥ 0 ∧ q ≤ 0) := by
  constructor
  · intro h
    rcases Int.lt_trichotomy p 0 with hp | hp | hp <;> rcases Int.lt_trichotomy q 0 with hq | hq | hq
    · have := Int.mul_pos_of_neg_of_neg hp hq; omega
    all_goals first
      | omega
      | (have := Int.mul_pos hp hq; omega)
  · rintro (⟨hp, hq⟩ | ⟨hp, hq⟩)
    · exact Int.mul_nonpos_of_nonpos_of_nonneg hp hq
    · exact Int.mul_nonpos_of_nonneg_of_nonpos hp hq

theorem tangent (x y a b : Int) : x * y - (b * x + a * y - a * b) = (x - a) * (y - b) := by
  simp only [Int.sub_mul, Int.mul_sub, Int.mul_comm b x]; omega

theorem tangent_lower (x y a b : Int) : x * y ≤ b * x + a * y - a * b ↔ (x ≤ a ∧ y ≥ b) ∨ (x ≥ a ∧ y ≤ b) := by
  have h := mul_sign_le (x - a) (y - b)
  rw [← tangent] at h
  omega

theorem tangent_upper (x y a b : Int) : x * y ≥ b * x + a * y - a * b ↔ (x ≤ a ∧ y ≤ b) ∨ (x ≥ a ∧ y ≥ b) := by
  have h := mul_sign_le (x - a) (-(y - b))
  rw [Int.mul_neg, ← tangent] at h
  omega

theorem mod_inside (c t r s : Int) : (t + (r % c + s)) % c = (t + (r + s)) % c := by
  have h : t + (r + s) = t + (r % c + s) + c * (r / c) := by have := Int.emod_add_mul_ediv r c; omega
  rw [h, Int.add_mul_emod_self_left]

theorem smod_inside (w : Int → Int) (c t r s : Int) (h : (c = 0) = False) :
    smod w (t + (smod w r c + s)) c = smod w (t + (r + s)) c := by
  have h : c ≠ 0 := by simpa using h
  simp only [smod, if_neg h, mod_inside]

macro "smt_rule" : tactic => \`(tactic| first
  | (simp_all [sdiv, smod]; done)
  | (simp only [eq_iff_iff]; omega)
  | (simp only [sdiv, smod, eq_iff_iff] at *; split <;> simp_all <;> omega)
  | (simp only [eq_iff_iff, tangent_lower]; done)
  | (simp only [eq_iff_iff, tangent_upper]; done)
  | exact smod_inside _ _ _ _ _ (by assumption)
  | grind [sdiv, smod])

${theorems.map(t => t.text).join('\n\n')}
`
const dir = mkdtempSync(join(tmpdir(), 'temper-rules-'))
const path = join(dir, 'Rules.lean')
writeFileSync(path, file)
if (keep) writeFileSync(keep, file)
const start = performance.now()
const run = spawnSync(lean, [path], { encoding: 'utf8' })
const ms = Math.round(performance.now() - start)
rmSync(dir, { recursive: true })
if (run.error) { console.error(`${lean} can't be run: ${run.error.message}`); process.exit(2) }

const said = run.stdout + run.stderr
// A theorem with an error or a `sorry` in it still gets its axioms printed, so those are looked at one by one.
const sound = new Set(['propext', 'Classical.choice', 'Quot.sound'])
let proved = 0
for (const { name } of theorems) {
  const at = said.match(new RegExp(`'(?:«)?${name}(?:»)?' (does not depend on any axioms|depends on axioms: \\[([^\\]]*)\\])`))
  const ok = at && (at[2] ?? '').split(',').map(a => a.trim()).filter(Boolean).every(a => sound.has(a))
  if (ok) proved++
  else console.log(`NOT PROVED: ${name}`)
}
if (run.status !== 0) console.log(said.split('\n').filter(l => l.includes('error')).slice(0, 20).join('\n'))
console.log(`${proved} of ${theorems.length} rewrites proved by ${spawnSync(lean, ['--version'], { encoding: 'utf8' }).stdout.trim()} in ${ms} ms`)
process.exit(run.status === 0 && proved === theorems.length ? 0 : 1)

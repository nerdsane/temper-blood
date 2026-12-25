import { addBrokenCredit, addCheers, automatonIn, nameTemplate } from "./quint.js";
import { HOME, Line, api, freshId, me, rename, signIn, wordsOf } from "./net.js";
import { columnsOf, movesFrom, pairsOf, readInput, readSheet, readShape, short } from "./shape.js";

const ROOM = { record: "Workspace", id: "main" };
const FOLLOWED = 7;
const at = (id) => document.getElementById(id);

const state = {
  list: null, backend: "", constructor: false,
  name: "", tab: "live", records: [], sheet: null, record: "", rows: new Map(), refused: "", picked: "", making: false,
  line: null, on: false, room: null, roomFields: null, looking: new Map(),
  shaped: "", draft: null, page: null, bench: "rules", verdict: null, changes: [], busy: false,
};

function h(tag, props = {}, ...kids) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (value === undefined || value === null || value === false) continue;
    if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
    else if (key in node && !key.startsWith("aria") && key !== "list") node[key] = value;
    else node.setAttribute(key, value === true ? "" : value);
  }
  node.append(...kids.flat(Infinity).filter((kid) => kid !== null && kid !== undefined && kid !== false));
  return node;
}

function toast(words, evolved = false) {
  const note = h("div", { className: `toast${evolved ? " evolved" : ""}` }, words);
  at("toasts").replaceChildren(note);
  setTimeout(() => note.remove(), 6000);
}

const selected = () => state.list?.find((a) => a.name === state.name);
const shapeNow = () => state.records.find((r) => r.name === state.record);
const nameOf = (subject) => (subject === me.subject ? me.name : pairsOf(state.roomFields?.p_name)?.find(([who]) => who === subject)?.[1] ?? "Someone");
const told = (value) => (pairsOf(state.roomFields?.p_name)?.find(([who]) => who === value)?.[1] ?? short(value));
const online = () => (pairsOf(state.roomFields?.p_online) ?? []).filter(([, here]) => here).map(([who]) => who);

async function refreshList() {
  const { ok, said } = await api("GET", "");
  if (!ok) { at("line").textContent = "Temper does not answer"; return; }
  const before = state.list;
  state.list = said.automatons;
  state.backend = said.backend;
  state.constructor = said.constructor === true;
  for (const a of said.automatons) if (before && !before.some((b) => b.name === a.name)) toast(`${a.name} is live`);
  drawList(before);
  drawTop();
}

function drawList(before) {
  at("backend").textContent = state.backend.replace(/^postgres(ql)?/i, "PostgreSQL").replace(/^sqlite/i, "SQLite");
  at("spawn").hidden = !state.constructor;
  at("directory").replaceChildren(...state.list.map((a) => {
    const here = [...state.looking].filter(([who, look]) => look.name === a.name && who !== me.subject).map(([who]) => nameOf(who));
    const changed = before && before.find((b) => b.name === a.name)?.version !== a.version;
    const ticks = Array.from({ length: Math.min(a.version, 8) }, () => h("i"));
    return h("button", { className: `entry${changed ? " fresh" : ""}`, "aria-current": a.name === state.name ? "true" : null, onclick: () => select(a.name) },
      h("b", { title: a.name }, a.name), h("small", {}, `v${a.version}`),
      h("span", { className: "generations", title: `${a.version} generation${a.version === 1 ? "" : "s"}` }, ticks), h("span"),
      here.length ? h("span", { className: "here" }, `${here.join(", ")} ${here.length === 1 ? "is" : "are"} here`) : null);
  }));
}

function drawTop() {
  const a = selected();
  at("name").textContent = state.name || "No automaton yet";
  document.title = state.name ? `${state.name} · UniKon` : "UniKon";
  at("version").hidden = !a;
  if (a) { at("version").textContent = `v${a.version}`; at("version").title = `Bundle ${a.bundle_hash}`; }
  at("line").textContent = state.on ? "Live" : "Connecting";
  at("line").classList.toggle("on", state.on);
  const ui = a?.ui && !location.pathname.startsWith(a.ui) ? a.ui : null;
  at("open").hidden = !ui;
  if (ui) at("open").href = ui;
  for (const tab of at("tabs").children) {
    tab.setAttribute("aria-selected", String(tab.dataset.tab === state.tab));
    tab.tabIndex = tab.dataset.tab === state.tab ? 0 : -1;
  }
  at("stage").setAttribute("aria-labelledby", `tab-${state.tab}`);
  const people = online();
  at("people").replaceChildren(...people.slice(0, 7).map((who) => h("span", { className: `person${who === me.subject ? " self" : ""}`, title: nameOf(who) }, initials(nameOf(who)))),
    people.length > 7 ? h("span", { className: "badge" }, `+${people.length - 7}`) : "");
}

const initials = (name) => name.split(/\s+/).map((word) => [...word][0] ?? "").slice(0, 2).join("").toUpperCase();

async function select(name, { tab = state.tab, record = "" } = {}) {
  state.line?.close();
  Object.assign(state, { name, tab, record, records: [], sheet: null, rows: new Map(), refused: "", picked: "", making: false, line: null, on: false, draft: null, page: null, verdict: null, changes: [] });
  history.replaceState(null, "", `#/${name}/${tab}`);
  at("stage").replaceChildren(h("p", { className: "empty" }, "Loading"));
  drawList();
  drawTop();
  look();
  if (!(await loadShape(name))) return;
  state.line = new Line(name, { record: state.record, id: freshId("tab") }, (said) => { if (state.name === name) hearRecord(said); });
  await loadRows();
  draw();
  if (tab === "evolve") loadBench();
}

async function loadShape(name) {
  const [doc, sheet] = await Promise.all([api("GET", `/${name}/openapi`), api("GET", `/${name}/sheet`)]);
  if (state.name !== name) return false;
  if (!doc.ok || !doc.said.components) { at("stage").replaceChildren(h("p", { className: "empty" }, `${name} can't be read now. ${wordsOf(doc.said)}`)); return false; }
  state.shaped = selected()?.bundle_hash ?? "";
  state.records = readShape(doc.said);
  state.sheet = readSheet(sheet.said?.lines ?? []);
  if (!shapeNow()) state.record = state.records[0]?.name ?? "";
  return Boolean(state.record);
}

async function loadRows() {
  const { name, record } = state;
  const { ok, said } = await api("GET", `/${name}/tdata/${record}?$top=50&$orderby=updated%20desc`);
  if (state.name !== name || state.record !== record) return;
  state.refused = ok ? "" : wordsOf(said);
  const rows = new Map();
  for (const row of ok ? said.rows : []) rows.set(row.id, { ...state.rows.get(row.id), id: row.id, fields: row.fields });
  if (state.picked && !rows.has(state.picked) && state.rows.has(state.picked)) rows.set(state.picked, state.rows.get(state.picked));
  state.rows = rows;
  followRows();
}

function followRows() {
  const ids = [...new Set([state.picked, ...state.rows.keys()].filter(Boolean))].slice(0, FOLLOWED);
  state.line?.follow(ids.map((id) => ({ record: state.record, id })));
}

let reading = 0;
function readSoon() {
  clearTimeout(reading);
  reading = setTimeout(async () => { await loadRows(); if (state.tab === "live") drawRows(); }, 120);
}

async function hearRecord(said) {
  if (said.type === "OPEN" || said.type === "LOST") { state.on = said.type === "OPEN"; drawTop(); if (state.on) readSoon(); }
  if (said.type === "SNAPSHOT" && said.record === state.record && said.data?.fields && !said.id.startsWith("tab-")) {
    const old = state.rows.get(said.id);
    const moved = old ? Object.keys(said.data.fields).filter((key) => key !== "updated" && JSON.stringify(pairsOf(old.fields[key]) ?? old.fields[key]) !== JSON.stringify(pairsOf(said.data.fields[key]) ?? said.data.fields[key])) : [];
    state.rows.set(said.id, { id: said.id, fields: said.data.fields, moved });
    if (state.tab === "live") drawRows(said.id);
  }
  if (said.type === "EVOLVED") await hasEvolved(said);
}

async function hasEvolved(said) {
  const isRules = state.shaped !== said.bundle_hash;
  await refreshList();
  toast(isRules ? `${said.automaton} evolved to v${said.version}. Its fields and moves are updated live.` : `${said.automaton} has a new page.`, true);
  if (isRules) {
    await loadShape(state.name);
    await loadRows();
  }
  if (state.tab === "evolve") {
    await loadBench();
    if (at("code")) drawBench();
  } else {
    draw();
  }
}

function draw() {
  drawTop();
  if (!shapeNow()) return;
  if (state.tab === "live") drawLive();
  if (state.tab === "proof") drawProof();
  if (state.tab === "evolve") drawBench();
}

function drawLive() {
  const shape = shapeNow();
  const kinds = state.records.map((r) => h("button", { "aria-pressed": String(r.name === shape.name), onclick: () => choose(r.name) }, r.name));
  const opens = movesFrom(shape, state.sheet?.flows, null);
  at("stage").replaceChildren(
    h("div", { className: "bar" }, h("div", { className: "kinds", role: "group", "aria-label": "Record types" }, kinds),
      opens.length ? h("button", { className: "push", onclick: () => { state.making = true; state.picked = ""; drawDetail(); } }, `New ${shape.name}`) : null),
    h("div", { className: "split", id: "split" }, h("div", { className: "scroll", id: "rows" }), h("div", { className: "detail", id: "detail", hidden: true })));
  drawRows();
  drawDetail();
}

async function choose(record) {
  Object.assign(state, { record, rows: new Map(), picked: "", making: false });
  await loadRows();
  draw();
}

function pick(id) {
  Object.assign(state, { picked: id, making: false });
  followRows();
  drawRows();
  drawDetail();
}

function drawRows(moved) {
  const box = at("rows");
  if (!box) return;
  const shape = shapeNow();
  const columns = columnsOf(shape);
  if (!state.rows.size) {
    box.replaceChildren(h("p", { className: "empty" }, state.refused || `There is no ${shape.name} yet that you may see.`));
    return;
  }
  const rows = [...state.rows.values()].map((row) => h("tr", { className: row.id === moved ? "moved" : "", "aria-selected": String(row.id === state.picked), onclick: () => pick(row.id) },
    h("td", {}, h("button", { className: "id", title: row.id }, row.id)),
    h("td", {}, h("span", { className: "status" }, short(row.fields[shape.statusField]))),
    columns.map((c) => h("td", { title: short(row.fields[c.name]) }, told(row.fields[c.name])))));
  box.replaceChildren(h("table", {}, h("thead", {}, h("tr", {}, ["id", shape.statusField, ...columns.map((c) => c.name)].map((name) => h("th", { scope: "col" }, name.replaceAll("_", " "))))), h("tbody", {}, rows)));
  if (moved && moved === state.picked) drawDetail(true);
}

function drawDetail(live = false) {
  const box = at("detail");
  if (!box) return;
  const row = state.rows.get(state.picked);
  const shape = shapeNow();
  const isOpen = state.making || Boolean(row);
  at("split").classList.toggle("open", isOpen);
  box.hidden = !isOpen;
  if (!isOpen) return;
  const close = h("button", { onclick: () => { state.picked = ""; state.making = false; drawRows(); drawDetail(); } }, "Close");
  if (state.making) {
    const id = h("input", { value: freshId(shape.name.toLowerCase()), name: "record id" });
    box.replaceChildren(h("header", {}, h("h4", {}, `New ${shape.name}`), close), h("label", { className: "input" }, "id", id),
      ...movesFrom(shape, state.sheet?.flows, null).map((move) => moveForm(move, () => id.value.trim(), shape)));
    return;
  }
  const status = row.fields[shape.statusField];
  const fields = h("dl", { className: "fields", id: "fields" }, [{ name: shape.statusField }, ...shape.fields].flatMap(({ name }) => [
    h("dt", {}, name.replaceAll("_", " ")), h("dd", { className: row.moved?.includes(name) ? "moved" : "" }, shown(row.fields[name]))]));
  const same = live && box.dataset.of === `${row.id} ${status} ${selected()?.version}`;
  if (same) { at("fields").replaceWith(fields); return; }
  box.dataset.of = `${row.id} ${status} ${selected()?.version}`;
  const moves = movesFrom(shape, state.sheet?.flows, status);
  box.replaceChildren(h("header", {}, h("h4", { title: row.id }, row.id), close), fields,
    ...(moves.length ? moves.map((move) => moveForm(move, () => row.id, shape)) : [h("p", { className: "note" }, `No move starts from ${status}.`)]));
}

function shown(value) {
  const pairs = pairsOf(value);
  if (pairs) return pairs.length ? h("ul", {}, pairs.map(([key, its]) => h("li", {}, h("code", { title: key }, told(key)), h("span", {}, short(its))))) : "empty";
  if (Array.isArray(value)) return value.length ? value.map(short).join(", ") : "empty";
  return told(value);
}

function moveForm(move, id, shape) {
  const why = h("p", { className: "why", role: "alert", hidden: true });
  const inputs = Object.entries(move.input.properties ?? {}).map(([name, schema]) => field(name, schema, !move.input.required?.includes(name)));
  const button = h("button", {}, move.name.replaceAll("_", " "));
  return h("form", { className: `move${inputs.length ? "" : " plain"}`, onsubmit: async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const refuse = (words) => { why.textContent = words; why.hidden = !words; };
    let input;
    try {
      const values = Object.fromEntries([...form.elements].filter((e) => e.name).map((e) => [e.name, e.type === "checkbox" ? e.checked : e.value]));
      input = readInput(move.input, values);
    } catch (error) { refuse(error.message); return; }
    refuse("");
    button.disabled = true;
    const target = { record: shape.name, id: id() };
    const { ok, said } = await state.line.move(move.name, input, target);
    button.disabled = false;
    if (!ok) { refuse(wordsOf(said)); return; }
    state.room?.tell("TOUCH", { name: state.name, record: target.record });
    if (state.making) { state.making = false; state.picked = target.id; }
    state.rows.set(target.id, { id: target.id, fields: said.fields });
    followRows();
    drawRows(target.id);
    drawDetail();
  } }, inputs, button, why);
}

function field(name, schema, optional) {
  const label = `${name.replaceAll("_", " ")}${optional ? " (optional)" : ""}`;
  if (schema.type === "boolean") return h("label", { className: "input check" }, h("input", { type: "checkbox", name }), label);
  if (schema.enum || schema.oneOf?.every((way) => way.enum)) {
    const options = schema.enum ?? schema.oneOf.flatMap((way) => way.enum);
    return h("label", { className: "input" }, label, h("select", { name }, optional ? h("option", { value: "" }, "none") : null, options.map((o) => h("option", { value: o }, o))));
  }
  if (schema.type === "integer" || schema.type === "number") return h("label", { className: "input" }, label, h("input", { type: "number", name, step: "any" }));
  if (schema.type === "string") return h("label", { className: "input" }, label, h("input", { name, autocomplete: "off" }));
  return h("label", { className: "input" }, `${label}, as JSON`, h("textarea", { name, rows: 2 }));
}

function drawProof() {
  const { sheet } = state;
  if (!sheet?.text) { at("stage").replaceChildren(h("p", { className: "empty" }, "The proof sheet can't be read now.")); return; }
  const now = state.rows.get(state.picked)?.fields[shapeNow().statusField];
  const flows = Object.entries(sheet.flows).map(([record, edges]) => {
    const places = [...new Set(edges.map((e) => e.from))];
    return [h("h4", {}, record), h("div", { className: "flow" }, places.flatMap((place) => [
      h("div", { className: `place${record === state.record && place === now ? " now" : ""}` }, place === "[*]" ? "Start" : place),
      h("div", { className: "moves" }, edges.filter((e) => e.from === place).map((e) => h("span", {}, h("b", {}, e.move), e.to === place ? " stays" : ` → ${e.to}`)))]))];
  });
  const rules = [...new Set(sheet.rules.map((r) => r.record))].map((record) => [h("h4", {}, record), h("ul", { className: "rules" },
    sheet.rules.filter((r) => r.record === record).map((r) => h("li", { className: r.whole ? "" : "bounded" }, h("div", {}, r.says, h("small", {}, `${r.name} · ${r.whole ? "true in every one of" : "true in the first"} ${r.on}${r.whole ? "" : " looked at"}`)))))]);
  at("stage").replaceChildren(h("div", { className: "sheet" },
    h("section", {}, h("h3", {}, "Rules"), rules.length ? rules : h("p", { className: "note" }, "This automaton states no rules.")),
    h("section", {}, h("h3", {}, "How records move"), flows),
    h("section", {}, h("h3", {}, "Who may do what"), sheet.rights.map((one) => [h("h4", {}, one.who), h("ul", { className: "rights" }, one.rights.map((r) => h("li", { className: r.startsWith("cannot") ? "no" : "" }, r)))])),
    h("details", {}, h("summary", {}, "The whole sheet"), h("pre", {}, sheet.text))));
}

async function loadBench() {
  const { name } = state;
  const [entry, changes, page] = await Promise.all([
    api("GET", `/${HOME}/tdata/CatalogEntry('${name}')`),
    api("GET", `/${HOME}/tdata/Proposal?$top=12&$orderby=proposed_at%20desc&$select=status,author_name,kind,rationale,result_note,resulting_version&$filter=${encodeURIComponent(`target_slug eq '${name}'`)}`),
    api("GET", `/${name}/surface`),
  ]);
  if (state.name !== name) return;
  state.changes = changes.ok ? changes.said.rows : [];
  const isDraft = state.draft && state.draft.text !== state.draft.from;
  const isDrawing = state.page && state.page.text !== state.page.from;
  const source = entry.ok ? entry.said.fields?.spec_source ?? "" : "";
  if (!isDraft) state.draft = { from: source, text: source, version: entry.ok ? entry.said.fields?.live_version : 0, base: selected()?.version };
  if (!isDrawing) {
    const html = page.ok && typeof page.said === "string" ? page.said : "";
    state.page = { from: html, text: html };
  }
  if (state.tab !== "evolve") return;
  if (at("changes") && (state.busy || isDraft || isDrawing)) at("changes").replaceWith(changesNow());
  else drawBench();
}

function changesNow() {
  const said = ({ status, resulting_version, result_note }) => (status === "Applied" ? `v${resulting_version} · ${result_note}` : status === "Refused" ? `Refused · ${result_note}` : "Being checked");
  return h("aside", { id: "changes" }, h("h3", {}, "Changes"), state.changes.length
    ? h("ol", { className: "changes" }, state.changes.map(({ fields }) => h("li", {}, h("div", {}, `${fields.author_name}: ${fields.rationale}`), h("small", {}, said(fields)))))
    : h("p", { className: "note" }, "Nobody has changed it yet."));
}

function drawBench() {
  if (!state.draft || !state.page) { at("stage").replaceChildren(h("p", { className: "empty" }, "Loading")); return; }
  const a = selected();
  const rules = state.bench === "rules";
  const draft = rules ? state.draft : state.page;
  const kinds = h("div", { className: "kinds", role: "group", "aria-label": "What to change" },
    h("button", { "aria-pressed": String(rules), onclick: () => { state.bench = "rules"; state.verdict = null; drawBench(); } }, "Rules"),
    h("button", { "aria-pressed": String(!rules), onclick: () => { state.bench = "page"; state.verdict = null; drawBench(); } }, "Page"));
  const code = h("textarea", { className: "code", id: "code", spellcheck: false, value: draft.text, "aria-label": rules ? "Quint source" : "Page HTML",
    placeholder: rules ? `UniKon does not have the source of ${state.name}. Paste it here to evolve it.` : "The page's HTML", oninput: (event) => { draft.text = event.target.value; showEdited(); } });
  const isEdited = draft.text !== draft.from;
  const again = h("button", { onclick: startOver }, "Start over");
  const presets = [
    ...(rules ? [h("button", { onclick: () => preset(addCheers) }, "Add a live field and move"), h("button", { onclick: () => preset(addBrokenCredit) }, "Try a rule that breaks")]
      : [h("button", { onclick: starterPage }, "Start from a page")]),
    again,
  ];
  const go = h("button", { className: "primary push", onclick: rules ? evolve : dress }, state.busy ? "Proving" : rules ? `Evolve to v${a.version + 1}` : "Publish page");
  const showEdited = () => {
    again.hidden = draft.text === draft.from;
    go.disabled = state.busy || again.hidden;
  };
  showEdited();
  const stale = rules && isEdited && draft.base !== a.version ? `v${a.version} is live now, and this draft was made from v${draft.base}. Start over to build on what is live. ` : "";
  const behind = rules && !stale && draft.version && draft.version !== a.version ? `This is the source of v${draft.version}, the last one the catalog was given. ` : "";
  const was = at("code");
  const place = was && document.activeElement === was ? [was.selectionStart, was.selectionEnd, was.scrollTop] : null;
  at("stage").replaceChildren(h("div", { className: "bench" },
    h("div", {}, h("div", { className: "bar" }, kinds, go), h("div", { className: "bar" }, presets), verdict(), stale || behind ? h("p", { className: "note" }, stale + behind) : null, code,
      !rules && a.ui ? h("iframe", { id: "preview", title: `The page of ${state.name}`, src: a.ui }) : null),
    changesNow()));
  if (place) { code.focus(); code.setSelectionRange(place[0], place[1]); code.scrollTop = place[2]; }
}

async function startOver() {
  if (state.bench === "rules") state.draft = null;
  else state.page = null;
  state.verdict = null;
  at("stage").replaceChildren(h("p", { className: "empty" }, "Loading"));
  await loadBench();
  drawBench();
}

function verdict() {
  const v = state.verdict;
  if (!v) return null;
  if (v.ok) return h("div", { className: "verdict" }, h("h3", {}, v.title), h("p", { className: "note" }, v.words));
  const trace = v.said?.counterexample?.trace ?? [];
  return h("div", { className: "verdict no", role: "alert" }, h("h3", {}, v.title), h("p", {}, v.words),
    trace.length ? h("ol", { className: "trace" }, trace.map((s) => h("li", {}, h("span", {}, `${s.move} ${JSON.stringify(s.inputs)}`), h("span", {}, s.status)))) : null,
    (v.said?.issues ?? []).slice(0, 6).map((i) => h("p", {}, i.message)),
    h("p", { className: "note" }, `${state.name} keeps running as it was.`));
}

function preset(change) {
  const made = change(state.draft.text, state.record);
  if (!made) { toast("This source is not laid out so that a move can be put in by itself. Edit it by hand."); return; }
  Object.assign(state.draft, { text: made.source, why: made.says });
  state.verdict = null;
  drawBench();
  const code = at("code");
  const at_ = made.source.indexOf(`pure def ${made.move}_guard`);
  code.focus();
  code.setSelectionRange(at_, made.source.indexOf("\n\n", at_));
  code.scrollTop = Math.max(0, (made.source.slice(0, at_).split("\n").length - 4) * 19.8);
}

const template = async (name) => (await fetch(`templates/${name}`)).text();
const starter = async (name, record) => nameTemplate(await template("page.html"), name).replaceAll("record_name", record);

async function starterPage() {
  state.page.text = await starter(state.name, state.record);
  drawBench();
}

const homeMove = (record, id, move, input) => api("POST", `/${HOME}/tdata/${record}('${id}')/App.${move}`, input);
const pulse = (summary) => state.room?.move("post_pulse", { summary: summary.slice(0, 280) });

async function propose(slug, kind, rationale, code) {
  const id = freshId("change");
  const { ok } = await homeMove("Proposal", id, "propose", { target_slug: slug, author_name: me.name, kind, rationale, proposed_code: code });
  return (move, input) => (ok ? homeMove("Proposal", id, move, input) : null);
}

async function evolve() {
  const { name, draft } = state;
  const why = draft.why ?? "Change its rules";
  Object.assign(state, { busy: true, verdict: null });
  drawBench();
  const settle = await propose(name, "Spec", why, draft.text);
  const { ok, status, said } = await api("POST", `/${name}/evolve`, { base_version: draft.base, source: draft.text });
  state.busy = false;
  const words = ok ? `Proved in ${Math.round(said.admit_ms)} ms` : wordsOf(said);
  if (ok) {
    const saved = { summary: why, spec_source: draft.text, live_version: said.version, bundle_hash: said.bundle_hash };
    const known = await homeMove("CatalogEntry", name, "evolve_entry", saved);
    if (known.status === 404 || known.status === 400) await homeMove("CatalogEntry", name, "register", { ...saved, slug: name, title: name, surface_title: "", owner_label: me.name });
    await settle("mark_applied", { resulting_version: said.version, result_note: words });
    pulse(`evolved ${name} to v${said.version}: ${why}`);
  } else {
    await settle("mark_refused", { result_note: words });
  }
  if (state.name !== name) return;
  if (ok) state.draft = null;
  const title = ok ? `${name} is now v${said.version}` : status === 403 ? `You may not change ${name}` : status === 409 ? "Someone changed it first" : "Refused";
  state.verdict = { ok, said, title, words: status === 409 ? "Start over to build on what is live now." : words };
  await loadBench();
  drawBench();
}

async function dress() {
  const { name, page } = state;
  Object.assign(state, { busy: true, verdict: null });
  drawBench();
  const settle = await propose(name, "Surface", "Change its page", page.text);
  const { ok, said } = await api("POST", `/${name}/surface`, { html: page.text });
  state.busy = false;
  const words = ok ? "Everyone who has it open sees the new page." : wordsOf(said);
  if (ok) {
    await settle("mark_applied", { resulting_version: said.surface_version ?? said.version ?? 1, result_note: words });
    pulse(`gave ${name} a new page`);
    page.from = page.text;
  } else {
    await settle("mark_refused", { result_note: words });
  }
  if (state.name !== name) return;
  state.verdict = { ok, said, title: ok ? "The page is live" : "Refused", words };
  await refreshList();
  await loadBench();
  drawBench();
}

const KINDS = [["counter.qnt", "Shared counter"], ["poll.qnt", "Live poll"], ["", "My own Quint"]];

async function openMaker() {
  const kind = h("select", { name: "kind" }, KINDS.map(([file, words]) => h("option", { value: file }, words)));
  const name = h("input", { name: "name", autocomplete: "off", required: true, maxLength: 48, pattern: "[a-z][a-z0-9_]*", title: "Small letters, digits and _, and a letter first" });
  const code = h("textarea", { className: "code", spellcheck: false, "aria-label": "Quint source" });
  const why = h("div");
  const go = h("button", { className: "primary" }, "Prove and start");
  let source = "";
  const fill = async () => {
    source = kind.value ? await template(kind.value) : "";
    name.value = kind.value ? `${kind.value.split(".")[0]}_${freshId("x").slice(2, 6)}` : "";
    name.readOnly = !kind.value;
    code.value = nameTemplate(source, name.value);
  };
  kind.onchange = fill;
  name.oninput = () => { if (source) code.value = nameTemplate(source, name.value || "automaton_name"); };
  code.oninput = () => { source = ""; name.value = automatonIn(code.value); };
  const form = h("form", { onsubmit: async (event) => {
    event.preventDefault();
    go.disabled = true;
    const made = await spawn(code.value, KINDS.find(([file]) => file === kind.value)[1]);
    go.disabled = false;
    if (made.ok) { at("maker").close(); select(made.said.app, { tab: "live" }); return; }
    state.verdict = { ok: false, said: made.said, title: "Refused", words: wordsOf(made.said) };
    why.replaceChildren(verdict());
    why.querySelector(".note")?.remove();
    state.verdict = null;
  } }, h("div", { className: "pair" }, h("label", { className: "input" }, "Start from", kind), h("label", { className: "input" }, "Name", name)), code, why,
  h("div", { className: "bar" }, h("button", { type: "button", onclick: () => at("maker").close() }, "Cancel"), go));
  at("maker").replaceChildren(h("h2", { id: "maker-title" }, "New automaton"), form);
  await fill();
  at("maker").showModal();
  name.select();
}

async function spawn(source, what) {
  const made = await api("POST", "", { source });
  if (!made.ok) return made;
  const { app, version, bundle_hash } = made.said;
  const [proof] = made.said.proofs ?? [];
  await homeMove("CatalogEntry", app, "register", { slug: app, title: app, summary: what, spec_source: source, surface_title: "", live_version: version, bundle_hash, owner_label: me.name });
  if (proof && what !== KINDS.at(-1)[1]) await api("POST", `/${app}/surface`, { html: await starter(app, proof.record) });
  await refreshList();
  pulse(`started ${app}`);
  return made;
}

function look() {
  state.looking.set(me.subject, { name: state.name, at: Date.now() });
  state.room?.tell("LOOK", { name: state.name });
}

let joining = false;
async function hearRoom(said) {
  if (said.type === "OPEN") look();
  if (said.type === "EPHEMERAL" && said.channel === "LOOK") {
    const known = state.looking.get(said.from);
    state.looking.set(said.from, { name: said.data.name, at: Date.now() });
    if (known?.name !== said.data.name) drawList();
    if (!known) look();
  }
  if (said.type === "EPHEMERAL" && said.channel === "TOUCH" && said.data.name === state.name && said.data.record === state.record) readSoon();
  if (said.type === "EVOLVED" && state.name !== HOME) refreshList();
  if (said.type !== "SNAPSHOT") return;
  const before = state.roomFields;
  state.roomFields = said.data?.fields ?? null;
  const known = pairsOf(state.roomFields?.p_name)?.find(([who]) => who === me.subject)?.[1];
  if (!joining && (known !== me.name || !online().includes(me.subject))) {
    joining = true;
    const input = state.roomFields ? { name: me.name } : { title: "UniKon", name: me.name };
    await state.room.move(state.roomFields ? "join_room" : "open_workspace", input);
    joining = false;
  }
  drawTop();
  if (!before || before.move_count !== state.roomFields?.move_count) {
    drawFeed();
    if (before) refreshList();
    if (before && state.tab === "evolve" && !state.busy) loadBench();
  }
}

async function drawFeed() {
  const { ok, said } = await api("GET", `/${HOME}/tdata/${ROOM.record}('${ROOM.id}')/$history?$top=60`);
  const pulses = ok ? said.moves.filter((m) => m.action === "post_pulse").slice(0, 30).reverse() : [];
  at("feed").replaceChildren(...(pulses.length ? pulses.map((m) => {
    const who = short(m.fields.last_move_by);
    const name = pairsOf(m.fields.p_name)?.find(([one]) => one === who)?.[1] ?? "Someone";
    return h("li", {}, h("b", {}, name), h("time", {}, new Date(m.time).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })), h("p", {}, m.fields.last_move_summary));
  }) : [h("li", {}, h("p", { className: "note" }, "What people do and say here shows up for everyone."))]));
  at("feed").scrollTop = at("feed").scrollHeight;
}

at("tabs").onclick = (event) => { if (event.target.dataset.tab) openTab(event.target.dataset.tab); };
at("tabs").onkeydown = (event) => {
  const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
  if (!step) return;
  const tabs = [...at("tabs").children];
  const next = tabs[(tabs.findIndex((t) => t.dataset.tab === state.tab) + step + tabs.length) % tabs.length];
  openTab(next.dataset.tab);
  next.focus();
};
function openTab(tab) {
  state.tab = tab;
  history.replaceState(null, "", `#/${state.name}/${tab}`);
  draw();
  if (tab === "evolve") loadBench();
}
at("spawn").onclick = openMaker;
at("me").value = me.name;
at("me").onchange = (event) => {
  const name = event.target.value.trim();
  if (!name) { event.target.value = me.name; return; }
  rename(name);
  state.room?.move("join_room", { name });
};
at("say").onsubmit = async (event) => {
  event.preventDefault();
  const words = at("words").value.trim();
  if (!words) return;
  const { ok, said } = await pulse(words);
  if (ok) at("words").value = "";
  else toast(wordsOf(said));
};
addEventListener("pagehide", () => state.room?.move("leave_room", {}));

async function start() {
  rename(me.name);
  while (!(await signIn())) {
    at("stage").replaceChildren(h("p", { className: "empty" }, `Temper does not run ${HOME} yet, so nobody can sign in. Trying again.`));
    await new Promise((done) => setTimeout(done, 2000));
  }
  state.room = new Line(HOME, ROOM, hearRoom);
  await refreshList();
  const [, name, tab] = decodeURIComponent(location.hash).split("/");
  const first = state.list?.find((a) => a.name === name) ?? state.list?.find((a) => a.name === HOME) ?? state.list?.[0];
  if (first) await select(first.name, { tab: ["live", "proof", "evolve"].includes(tab) ? tab : "live" });
  setInterval(() => {
    if (document.hidden) return;
    refreshList();
    look();
    for (const [who, seen] of state.looking) if (Date.now() - seen.at > 25000) state.looking.delete(who);
    if (state.tab === "live" && state.name) readSoon();
  }, 5000);
}
start();

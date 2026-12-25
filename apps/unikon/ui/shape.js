const PLAIN = new Set(["integer", "number", "boolean", "string"]);
const OWN = new Set(["id", "created", "updated"]);

export function readShape(doc) {
  const records = Object.entries(doc.components.schemas).map(([name, schema]) => {
    const statusField = schema["x-temper-status"];
    const fields = Object.entries(schema.properties).filter(([key]) => !OWN.has(key) && key !== statusField);
    return { name, statusField, statuses: schema.properties[statusField]?.enum ?? [], fields: fields.map(([key, its]) => ({ name: key, schema: its })), moves: [] };
  });
  for (const [path, item] of Object.entries(doc.paths)) {
    const found = /^\/tdata\/(\w+)\('\{id\}'\)\/App\.(.+)$/.exec(path);
    const record = found && records.find((r) => r.name === found[1]);
    if (record) record.moves.push({ name: found[2], input: item.post.requestBody.content["application/json"].schema });
  }
  return records;
}

export function readSheet(lines) {
  const sheet = { flows: {}, rules: [], rights: [], text: lines.join("\n") };
  let part = "";
  let record = "";
  let who = null;
  for (const line of lines) {
    const flow = /^## State diagram of (\w+)/.exec(line);
    if (flow) { part = "flow"; record = flow[1]; sheet.flows[record] = []; continue; }
    if (/^\S/.test(line)) { part = line.startsWith("Who can do what") ? "rights" : line.startsWith("Proofs") ? "proofs" : line.startsWith("Each record type") ? part : ""; continue; }
    if (part === "flow") {
      const edge = /^\s+(\S+) --> (\S+): (.+)$/.exec(line);
      if (edge) sheet.flows[record].push({ from: edge[1], to: edge[2], move: edge[3].trim() });
    } else if (part === "rights") {
      if (/^ {2}\S/.test(line)) { who = { who: line.trim(), rights: [] }; sheet.rights.push(who); }
      else if (who && line.trim()) who.rights.push(line.trim());
    } else if (part === "proofs") {
      if (/^ {2}\S/.test(line)) { record = line.trim(); continue; }
      const rule = /^\s+(Proved|Held) on (.+?): (\w+)\. (.+)$/.exec(line);
      if (rule) sheet.rules.push({ record, whole: rule[1] === "Proved", on: rule[2], name: rule[3], says: rule[4] });
    }
  }
  return sheet;
}

export function movesFrom(shape, flows, status) {
  const edges = flows?.[shape.name] ?? [];
  const drawn = new Set(edges.map((e) => e.move));
  const now = new Set(edges.filter((e) => e.from === (status ?? "[*]")).map((e) => e.move));
  return shape.moves.filter((m) => now.has(m.name) || (!drawn.has(m.name) && status !== null));
}

export function columnsOf(shape) {
  return shape.fields.filter((f) => PLAIN.has(f.schema.type)).slice(0, 4);
}

export function pairsOf(value) {
  if (Array.isArray(value) && value.length && value.every((v) => Array.isArray(v) && v.length === 2 && typeof v[0] === "string")) return value;
  if (value && typeof value === "object" && !Array.isArray(value)) return Object.entries(value);
  return null;
}

export function short(value) {
  if (value === null || value === undefined) return "none";
  if (typeof value === "boolean") return value ? "yes" : "no";
  if (typeof value === "object") return JSON.stringify(value);
  return String(value);
}

export function readInput(schema, values) {
  const input = {};
  for (const [name, its] of Object.entries(schema.properties ?? {})) {
    const raw = values[name];
    const required = schema.required?.includes(name);
    if (its.type === "boolean") { input[name] = Boolean(raw); continue; }
    if ((raw === "" || raw === undefined) && !required) continue;
    if (its.type === "integer" || its.type === "number") {
      if (raw === "" || !Number.isFinite(Number(raw))) throw new Error(`${name} needs a number.`);
      input[name] = Number(raw);
    } else if (its.type === "string") {
      input[name] = raw;
    } else {
      try { input[name] = JSON.parse(raw); } catch { throw new Error(`${name} should be JSON.`); }
    }
  }
  return input;
}

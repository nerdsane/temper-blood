export function nameTemplate(source, name) {
  return source.replaceAll("automaton_name", name);
}

export function automatonIn(source) {
  const names = [...source.matchAll(/^module\s+(\w+)\s*\{/gm)].map((m) => m[1]);
  return names.at(-1) ?? "";
}

function insertAfter(text, pattern, added) {
  const found = pattern.exec(text);
  if (!found) return null;
  const at = found.index + found[0].length;
  return text.slice(0, at) + added + text.slice(at);
}

function recordModules(source) {
  const starts = [...source.matchAll(/^module\s+(\w+)\s*\{/gm)];
  return starts
    .map((m, i) => ({ name: m[1], from: m.index, to: starts[i + 1]?.index ?? source.length }))
    .map((m) => ({ ...m, text: source.slice(m.from, m.to) }))
    .map((m) => ({ ...m, record: /RecordDecl\s*=\s*\{\s*name:\s*"(\w+)"/.exec(m.text)?.[1] }))
    .filter((m) => m.record);
}

function freeName(source, base) {
  for (let n = 1; ; n += 1) {
    const name = n === 1 ? base : `${base}_${n}`;
    if (!new RegExp(`\\b${name}\\b`).test(source)) return name;
  }
}

function withCount(source, record, { field, move, change, initial, says, rule }) {
  const home = recordModules(source).find((m) => !record || m.record === record);
  if (!home) return null;
  const statusType = /MoveDecl\[(\w+)\]/.exec(home.text)?.[1];
  const statuses = new RegExp(`type\\s+${statusType}\\s*=([\\w\\s|]+?)\\n\\s*(?:type|pure|//)`).exec(home.text)?.[1];
  if (!statuses) return null;
  const from = statuses.split("|").map((s) => s.trim()).filter(Boolean).join(", ");

  let text = home.text;
  const steps = [
    [/type\s+Row\s*=\s*\{/, `\n    ${field}: int,`],
    [/pure val initial\s*:\s*Row\s*=\s*\{/, `\n    ${field}: ${initial},`],
    [/pure val moves[^=]*=\s*\[/, `\n    { name: "${move}", from: Statuses([${from}]) },`],
  ];
  for (const [pattern, added] of steps) {
    text = insertAfter(text, pattern, added);
    if (text === null) return null;
  }
  text = text.replace(/next:\s*\{(?=\s*(?!\.\.\.)\w+\s*:)/g, (opening) => `${opening}\n      ${field}: ${initial},`);
  const end = text.lastIndexOf("}");
  text = `${text.slice(0, end)}
  pure def ${move}_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def ${move}_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, ${field}: t.${field} ${change} },
    follow: [],
  }

  val ${field}_never_negative: bool = rule(
    every(${home.name}_rows, x => x.${field} >= 0),
    "${rule}",
  )
${text.slice(end)}`;
  const permits = new RegExp(`(MovesOf\\(\\{\\s*record:\\s*"${home.record}",\\s*moves:\\s*\\[)`, "g");
  const whole = source.slice(0, home.from) + text + source.slice(home.to);
  if (!permits.test(whole)) return null;
  return { source: whole.replace(permits, `$1"${move}", `), record: home.record, field, move, says };
}

export function addCheers(source, record) {
  const field = freeName(source, "cheers");
  const move = field.replace("cheers", "cheer");
  return withCount(source, record, {
    field, move, change: "+ 1", initial: 0,
    says: `Add a count of ${field} and the move ${move}`,
    rule: "The cheers never drop below zero.",
  });
}

export function addBrokenCredit(source, record) {
  const field = freeName(source, "credit");
  const move = field.replace("credit", "spend_credit");
  return withCount(source, record, {
    field, move, change: "- 1", initial: 1,
    says: `Spend ${field} with no check that any is left`,
    rule: "Nobody spends more credit than there is.",
  });
}

export const HOME = location.pathname.split("/")[2] || "unikon";

const memory = new Map();
const keep = {
  get(key) { try { return localStorage.getItem(`unikon.${key}`); } catch { return memory.get(key) ?? null; } },
  set(key, value) { try { localStorage.setItem(`unikon.${key}`, value); } catch { memory.set(key, value); } },
};

export function freshId(prefix) {
  const bytes = crypto.getRandomValues(new Uint8Array(5));
  return `${prefix}-${[...bytes].map((b) => b.toString(16).padStart(2, "0")).join("")}`;
}

export const me = {
  token: keep.get("token") ?? "",
  subject: "",
  name: keep.get("name") ?? `Guest ${Math.floor(100 + Math.random() * 900)}`,
};

export function rename(name) {
  me.name = name;
  keep.set("name", name);
}

let signing = null;
export function signIn() {
  signing ??= (async () => {
    try {
      const answer = await fetch(`/automatons/${HOME}/auth/guest`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ previous: me.token || null }),
      });
      if (!answer.ok) return false;
      const { token, subject } = await answer.json();
      Object.assign(me, { token, subject });
      keep.set("token", token);
      return true;
    } catch {
      return false;
    } finally {
      signing = null;
    }
  })();
  return signing;
}

export function wordsOf(error) {
  if (typeof error === "string") return error;
  return error?.words ?? error?.why ?? error?.reason ?? (typeof error?.error === "string" ? error.error : "That did not work.");
}

export async function api(method, path, body, again = true) {
  try {
    const answer = await fetch(`/api/automatons${path}`, {
      method,
      headers: {
        Accept: "application/json",
        ...(me.token ? { Authorization: `Bearer ${me.token}` } : {}),
        ...(method === "POST" ? { "Content-Type": typeof body === "string" ? "text/html; charset=utf-8" : "application/json", "Idempotency-Key": freshId("ui") } : {}),
      },
      body: body === undefined || typeof body === "string" ? body : JSON.stringify(body),
    });
    if (answer.status === 401 && again && (await signIn())) return api(method, path, body, false);
    const text = await answer.text();
    let said = text;
    try { said = JSON.parse(text); } catch { said = text; }
    return { ok: answer.ok, status: answer.status, said };
  } catch {
    return { ok: false, status: 0, said: "The gateway does not answer." };
  }
}

export class Line {
  constructor(app, own, hear) {
    Object.assign(this, { app, own, hear, followed: new Map(), waiting: new Map(), closed: false, misses: 0 });
    this.open();
  }

  open() {
    const url = `${location.origin.replace(/^http/, "ws")}/automatons/${this.app}/ws/${this.own.record}/${this.own.id}?token=${encodeURIComponent(me.token)}`;
    const socket = new WebSocket(url);
    this.socket = socket;
    let opened = false;
    socket.onopen = () => {
      opened = true;
      this.misses = 0;
      for (const target of this.followed.values()) this.send({ type: "SUBSCRIBE", ...target });
      this.hear({ type: "OPEN" });
    };
    socket.onmessage = (event) => {
      const said = JSON.parse(event.data);
      const answer = this.waiting.get(said.commandId);
      if (answer && (said.type === "ACK" || said.type === "ERROR")) {
        this.waiting.delete(said.commandId);
        answer(said.type === "ACK" ? { ok: true, said: said.result } : { ok: false, said: said.error });
        return;
      }
      this.hear(said);
    };
    socket.onclose = async () => {
      for (const answer of this.waiting.values()) answer({ ok: false, said: "The connection broke. Look whether the move was made before you try again." });
      this.waiting.clear();
      if (this.closed) return;
      this.hear({ type: "LOST" });
      this.misses += 1;
      if (!opened) await signIn();
      setTimeout(() => { if (!this.closed) this.open(); }, Math.min(500 * 2 ** this.misses, 8000));
    };
  }

  send(message) {
    if (this.socket.readyState !== WebSocket.OPEN) return false;
    this.socket.send(JSON.stringify(message));
    return true;
  }

  follow(targets) {
    const wanted = new Map(targets.map((t) => [`${t.record}/${t.id}`, t]));
    for (const [key, target] of this.followed) if (!wanted.has(key)) this.send({ type: "UNSUBSCRIBE", ...target });
    for (const [key, target] of wanted) if (!this.followed.has(key)) this.send({ type: "SUBSCRIBE", ...target });
    this.followed = wanted;
  }

  move(name, input, target = this.own) {
    return new Promise((done) => {
      const commandId = freshId("move");
      this.waiting.set(commandId, done);
      if (this.send({ type: "MOVE", commandId, move: name, input, ...target })) return;
      this.waiting.delete(commandId);
      done({ ok: false, said: "Not connected yet. Try again in a moment." });
    });
  }

  tell(channel, data) {
    this.send({ type: "EPHEMERAL", channel, data });
  }

  close() {
    this.closed = true;
    this.socket.close();
  }
}

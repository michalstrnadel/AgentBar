// Fixture capture, for contributors: what a harness really sends its hooks, kept so
// it can become a test fixture (`agentbar fixtures record <agent>`, docs/adding-an-agent.md).
//
// Off unless `<root>/capture` exists, and that file is written only by `agentbar
// fixtures record`, which removes it when its window ends. It also carries its own
// end time, so a record that was killed cannot leave capture on: past `until` the
// file means nothing. Nothing in any agent's own configuration changes.
//
// While it is on, each hook that calls `capture()` appends one line to
// `<root>/capture.d/<agent>.jsonl`: the agent, the event, and the payload with every
// string passed through the tape's redaction (snapshot.js `redact`), any value whose
// key says it is a secret masked whole, the home folder written as `~`, and long
// strings cut. Raw secrets never reach the disk.
//
// CLAUDE.md rule 4: the fast path is one failed open; with capture on it is one
// bounded append. It writes nothing to stdout, and any error is swallowed: a capture
// that fails must never take the hook, or the agent, down with it.
"use strict";
const fs = require("fs");
const os = require("os");
const path = require("path");

const { stateRoot } = require("./brand.js");

const FLAG = "capture";
const DIR = "capture.d";
const MAX_STRING = 4000;
const MAX_LINE = 256 * 1024;
const MAX_FILE = 8 * 1024 * 1024;
const SECRET_KEY = /^(?:.*[_-])?(?:password|passwd|secret|token|api[_-]?key|access[_-]?key|authorization|cookie|credentials?)$/i;

// The flag, if it is on for this agent; null otherwise (and on every error).
function armed(agent) {
  let text;
  try { text = fs.readFileSync(path.join(stateRoot(), FLAG), "utf8"); } catch { return null; }
  try {
    const f = JSON.parse(text);
    if (!f || typeof f !== "object" || !(Number(f.until) > Date.now())) return null;
    if (f.agent && f.agent !== agent) return null;
    return f;
  } catch { return null; }
}

let redactor;
function redact(s) {
  if (redactor === undefined) {
    try { redactor = require(path.join(__dirname, "snapshot.js")).redact; } catch { redactor = null; }
  }
  // No engine, no capture: an unredacted line is worse than a missing one.
  if (!redactor) throw new Error("no redaction");
  return redactor(s);
}

function clean(v, key, depth, home) {
  if (depth > 12) return "[deep]";
  if (typeof v === "string") {
    if (key && SECRET_KEY.test(key) && v) return "[secret]";
    let s = home && home.length > 1 ? v.split(home).join("~") : v;
    if (s.length > MAX_STRING) s = s.slice(0, MAX_STRING) + `…[+${s.length - MAX_STRING} chars]`;
    return redact(s);
  }
  if (Array.isArray(v)) return v.slice(0, 200).map((x) => clean(x, key, depth + 1, home));
  if (v && typeof v === "object") {
    const out = {};
    for (const k of Object.keys(v).slice(0, 200)) out[k] = clean(v[k], k, depth + 1, home);
    return out;
  }
  return v;
}

// `payload` is the hook's raw stdin text, or an object (in-process plugins).
// `event` is what the hook knows the event as when the payload does not say.
// In-process plugins pass `{ argv: false }`: their argv is the host's, not a hook's.
function capture(agent, event, payload, opts = {}) {
  try {
    if (!armed(agent)) return;
    let p = payload;
    if (typeof p === "string") { try { p = JSON.parse(p); } catch { p = { _raw: p }; } }
    const line = JSON.stringify({
      ts: Date.now(), agent, event: String(event || ""),
      argv: opts.argv === false ? [] : process.argv.slice(2).map((a) => clean(a, "", 0, os.homedir())),
      payload: clean(p, "", 0, os.homedir()),
    });
    if (line.length > MAX_LINE) return;
    const dir = path.join(stateRoot(), DIR);
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const file = path.join(dir, String(agent).replace(/[^a-z0-9-]/gi, "") + ".jsonl");
    try { if (fs.statSync(file).size > MAX_FILE) return; } catch {}
    fs.appendFileSync(file, line + "\n", { mode: 0o600 });
  } catch {}
}

module.exports = { capture, armed, clean, FLAG, DIR };

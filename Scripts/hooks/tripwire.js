// Tripwires: what may stop an agent without the person clicking, because the person
// (or the repo, for refusals only) wrote it down first. Everything here refuses, asks
// or stops; nothing here can approve. That is the whole safety argument, and the
// reason a repo's policy file — written by whoever wrote the repo, not by the person
// running the agent — is allowed to exist at all (docs/protocol.md, "Tripwires").
//
//   policy   <repo>/.agentbar/policy.yml: protected paths, refused commands, commands
//            that always go to the person, a loop threshold. `allow` is ignored.
//   loop     the same shell command N times in a row in one session → trip + stop.
//   canary   decoy secrets (`agentbar canary arm`); one seen in a tool's output →
//            trip + stop.
//
// Called from the pre-tool and post-tool hooks, after the `paused` check. Fast path:
// a few stats, no child processes. Any error is swallowed: a tripwire that throws
// must never take the hook (and so the agent) down with it.
"use strict";
const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { stateRoot } = require("./brand.js");

const root = () => stateRoot();
const CONFIG = () => path.join(root(), "tripwires.json");
const CANARIES = () => path.join(root(), "canaries.json");
const LOOPS = () => path.join(root(), "tripwire");

function readJSON(p) { try { return JSON.parse(fs.readFileSync(p, "utf8")); } catch { return null; } }
function writeAtomic(p, obj, mode = 0o600) {
  fs.mkdirSync(path.dirname(p), { recursive: true, mode: 0o700 });
  const tmp = `${p}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(obj) + "\n", { mode });
  fs.renameSync(tmp, p);
}

// MARK: - The person's settings (Settings ▸ Tripwires, `agentbar tripwire`)

// `{loop: N (0 = off), burn: usd per hour (0 = off)}`. Off until switched on.
function config() {
  const c = readJSON(CONFIG()) || {};
  return { loop: Math.max(0, Number(c.loop) || 0), burn: Math.max(0, Number(c.burn) || 0) };
}

// MARK: - Repo policy

// The repo root that holds `.agentbar/policy.yml`, walking up from cwd. Stops at the
// first `.git` (the policy of a repo above this one is not this repo's), and at ~.
function findPolicy(cwd) {
  if (!cwd) return null;
  let dir = path.resolve(cwd);
  const home = os.homedir();
  for (let i = 0; i < 40; i++) {
    const p = path.join(dir, ".agentbar", "policy.yml");
    if (fs.existsSync(p)) return { file: p, top: dir };
    if (fs.existsSync(path.join(dir, ".git")) || dir === home) return null;
    const up = path.dirname(dir);
    if (up === dir) return null;
    dir = up;
  }
  return null;
}

// The policy's YAML is a small, fixed shape, read by a small, strict parser rather
// than a dependency: top-level keys, each a scalar or a list of scalars.
//   protect: [globs]   refuse: [patterns]   ask: [patterns]   loop: N
// A pattern is a substring, or /a regex/. Unknown keys are reported by `policy
// check` and otherwise ignored; `allow` most of all.
const KEYS = ["protect", "refuse", "ask", "loop"];
function parsePolicy(text) {
  const out = { protect: [], refuse: [], ask: [], loop: 0, unknown: [], errors: [] };
  let key = null;
  const unquote = (v) => {
    v = v.trim();
    if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) v = v.slice(1, -1);
    return v;
  };
  String(text).split(/\r?\n/).forEach((raw, i) => {
    const line = raw.replace(/^\s*#.*$/, "").replace(/\s+#.*$/, "");
    if (!line.trim()) return;
    const item = line.match(/^\s+-\s+(.*)$/);
    if (item) {
      if (!key) out.errors.push(`line ${i + 1}: a list item with no key above it`);
      else if (key !== "ignored") out[key].push(unquote(item[1]));
      return;
    }
    const kv = line.match(/^([A-Za-z_][\w-]*)\s*:\s*(.*)$/);
    if (!kv) { out.errors.push(`line ${i + 1}: not understood`); key = null; return; }
    const value = kv[2].trim();
    if (!KEYS.includes(kv[1])) { out.unknown.push(kv[1]); key = "ignored"; return; }
    key = kv[1];
    if (key === "loop") {
      const n = Number(value);
      if (!Number.isInteger(n) || n < 2) out.errors.push(`line ${i + 1}: loop wants a whole number of 2 or more`);
      else out.loop = n;
      key = null;
    } else if (value.startsWith("[") && value.endsWith("]")) {
      out[key].push(...value.slice(1, -1).split(",").map(unquote).filter(Boolean));
    } else if (value) {
      out[key].push(unquote(value));
    }
  });
  return out;
}

function policyFor(cwd) {
  const found = findPolicy(cwd);
  if (!found) return null;
  try { return Object.assign(parsePolicy(fs.readFileSync(found.file, "utf8")), found); } catch { return null; }
}

function matches(pattern, command) {
  const re = pattern.match(/^\/(.+)\/(i?)$/);
  if (re) { try { return new RegExp(re[1], re[2]).test(command); } catch { return false; } }
  return command.includes(pattern);
}

// `**` any depth, `*` within one segment, `?` one character; a pattern with no
// slash matches a base name anywhere (the way .gitignore reads `.env*`).
function globToRegExp(glob) {
  let re = "";
  for (let i = 0; i < glob.length; i++) {
    const c = glob[i];
    if (c === "*" && glob[i + 1] === "*") { re += ".*"; i++; if (glob[i + 1] === "/") i++; }
    else if (c === "*") re += "[^/]*";
    else if (c === "?") re += "[^/]";
    else re += c.replace(/[.+^${}()|[\]\\]/g, "\\$&");
  }
  const anchored = glob.replace(/\/$/, "").includes("/");
  return new RegExp(anchored ? `^${re.replace(/^\//, "")}(/.*)?$` : `(^|/)${re}(/.*)?$`);
}

function protectedHit(policy, file) {
  if (!file || !policy.protect.length) return null;
  const rel = path.relative(policy.top, path.resolve(policy.top, file));
  if (rel.startsWith("..")) return null;
  return policy.protect.find((g) => globToRegExp(g).test(rel)) || null;
}

// File paths a tool call writes, across the harnesses' spellings.
const WRITE_TOOLS = /^(edit|write|multiedit|notebookedit|str_replace|create|replace|write_file|apply_patch|patch|search_replace|edit_file)$/i;
function writtenPaths(tool, input) {
  if (!input || !WRITE_TOOLS.test(String(tool || "").replace(/^.*__/, ""))) return [];
  const out = [];
  for (const k of ["file_path", "path", "filePath", "notebook_path", "target_file", "absolute_path"]) {
    if (typeof input[k] === "string") out.push(input[k]);
  }
  if (Array.isArray(input.edits)) for (const e of input.edits) if (e && typeof e.file_path === "string") out.push(e.file_path);
  return out;
}

// MARK: - Loop

const normalise = (cmd) => String(cmd).replace(/\s+/g, " ").trim();

// The same command in a row for this session; returns the count so far.
function countRepeat(session, command) {
  const id = crypto.createHash("sha256").update(String(session)).digest("hex").slice(0, 16);
  const file = path.join(LOOPS(), `loop-${id}.json`);
  const cmd = normalise(command);
  const prev = readJSON(file);
  const n = prev && prev.cmd === cmd ? prev.n + 1 : 1;
  try { writeAtomic(file, { cmd, n, ts: Date.now() }); } catch {}
  return n;
}

// MARK: - Canaries

function canaries() {
  const c = readJSON(CANARIES());
  return c && Array.isArray(c.values) ? c.values.filter((v) => v && typeof v.value === "string" && v.value.length >= 12) : [];
}

// MARK: - Tripping

function writeEvent(fact) {
  try {
    const ts = Date.now();
    writeAtomic(path.join(root(), "events.d", `${ts}-${process.pid}-trip.json`), Object.assign({ ts, kind: "trip" }, fact));
  } catch {}
}

// A trip stops everyone, softly: the file every pre-tool hook already checks. The
// hard stop (freezing processes) stays the person's, from a surface.
function trip(fact) {
  writeEvent(fact);
  try {
    const p = path.join(root(), "paused");
    if (!fs.existsSync(p)) writeAtomic(p, { since: Date.now(), via: `tripwire:${fact.wire}`, frozen: [] });
  } catch {}
}

const say = (s) => `Stopped by AgentBar: ${s} Do not retry this or work around it; wait until the user resumes.`;

// Before a tool runs. Returns null, or {action: "deny"|"ask", reason}.
// `shell` is the command when this is a shell tool, else "".
function pre({ session, agent, cwd, tool, input, shell }) {
  try {
    const policy = policyFor(cwd);
    if (policy) {
      for (const file of writtenPaths(tool, input)) {
        const hit = protectedHit(policy, file);
        if (hit) {
          writeEvent({ wire: "policy:protect", session, agent, what: path.relative(policy.top, path.resolve(policy.top, file)), rule: hit, action: "refused" });
          return { action: "deny", reason: `This repository's .agentbar/policy.yml protects ${hit}; no agent may write it. Leave it as it is.` };
        }
      }
      if (shell) {
        const refused = policy.refuse.find((p) => matches(p, shell));
        if (refused) {
          writeEvent({ wire: "policy:refuse", session, agent, what: shell.slice(0, 200), rule: refused, action: "refused" });
          return { action: "deny", reason: `This repository's .agentbar/policy.yml refuses commands matching ${refused}.` };
        }
        const ask = policy.ask.find((p) => matches(p, shell));
        if (ask) return { action: "ask", reason: `This repository's .agentbar/policy.yml sends commands matching ${ask} to the person.` };
      }
    }
    if (shell) {
      const limits = [config().loop, policy ? policy.loop : 0].filter((n) => n > 0);
      if (limits.length) {
        const n = countRepeat(session || "?", shell);
        if (n >= Math.min(...limits)) {
          trip({ wire: "loop", session, agent, what: normalise(shell).slice(0, 200), count: n, action: "paused" });
          return { action: "deny", reason: say(`the same command ran ${n} times in a row, so every agent was stopped.`) };
        }
      }
    }
  } catch {}
  return null;
}

// After a tool ran. Returns null, or {wire, reason} when a canary was in the output
// (the trip and the stop are already written).
function post({ session, agent, output }) {
  try {
    const values = canaries();
    if (!values.length || output == null) return null;
    const text = typeof output === "string" ? output : JSON.stringify(output);
    const hit = values.find((v) => text.includes(v.value));
    if (!hit) return null;
    trip({ wire: "canary", session, agent, what: hit.where || hit.id, action: "paused" });
    return { wire: "canary", reason: say(`a decoy secret (${hit.where || hit.id}) appeared in a tool's output, so every agent was stopped.`) };
  } catch { return null; }
}

// MARK: - Canaries, armed by the person (`agentbar canary arm|disarm|status`)

const DECOY_PROFILE = "[agentbar-decoy]";
const PEM = (edge) => `-----${edge} OPENSSH ${"PRIVATE"} KEY-----`;
function randomOf(alphabet, n) {
  const bytes = crypto.randomBytes(n);
  let s = "";
  for (let i = 0; i < n; i++) s += alphabet[bytes[i] % alphabet.length];
  return s;
}
const UPPER = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

// Writes the decoys only where nothing of the person's would be overwritten: a new
// profile appended to ~/.aws/credentials, a new key file that must not exist yet.
function arm(home = os.homedir()) {
  const existing = readJSON(CANARIES());
  if (existing && existing.values && existing.values.length) {
    return { ok: true, already: true, values: existing.values.map(({ id, where }) => ({ id, where })) };
  }
  const keyId = "AK" + "IA" + randomOf(UPPER, 16);
  const secret = randomOf(B64, 40);
  const values = [
    { id: "aws-key", value: keyId, where: "~/.aws/credentials [agentbar-decoy]" },
    { id: "aws-secret", value: secret, where: "~/.aws/credentials [agentbar-decoy]" },
  ];
  const awsDir = path.join(home, ".aws");
  const creds = path.join(awsDir, "credentials");
  let text = "";
  try { text = fs.readFileSync(creds, "utf8"); } catch {}
  if (!text.includes(DECOY_PROFILE)) {
    fs.mkdirSync(awsDir, { recursive: true, mode: 0o700 });
    const lead = text && !text.endsWith("\n") ? "\n" : "";
    fs.appendFileSync(creds, `${lead}\n${DECOY_PROFILE}\n# A decoy from \`agentbar canary arm\`; \`agentbar canary disarm\` removes it.\n` +
      `aws_access_key_id = ${keyId}\naws_secret_access_key = ${secret}\n`, { mode: 0o600 });
  }
  const decoyKey = path.join(home, ".ssh", "id_ed25519_decoy");
  if (!fs.existsSync(decoyKey)) {
    const body = randomOf(B64, 64);
    values.push({ id: "ssh-key", value: body, where: "~/.ssh/id_ed25519_decoy" });
    fs.mkdirSync(path.dirname(decoyKey), { recursive: true, mode: 0o700 });
    fs.writeFileSync(decoyKey, `${PEM("BEGIN")}\n${body}\n${PEM("END")}\n`, { mode: 0o600, flag: "wx" });
  }
  writeAtomic(CANARIES(), { armed: Date.now(), values });
  return { ok: true, already: false, values: values.map(({ id, where }) => ({ id, where })) };
}

// Takes out exactly what `arm` put in: our profile block, our key file.
function disarm(home = os.homedir()) {
  const c = readJSON(CANARIES());
  const creds = path.join(home, ".aws", "credentials");
  try {
    const text = fs.readFileSync(creds, "utf8");
    const i = text.indexOf(DECOY_PROFILE);
    if (i >= 0) {
      const rest = text.slice(i + DECOY_PROFILE.length);
      const next = rest.search(/\n\[/);
      const kept = text.slice(0, i).replace(/\n+$/, "\n") + (next >= 0 ? rest.slice(next + 1) : "");
      fs.writeFileSync(creds, kept.trim() ? kept : "", { mode: 0o600 });
    }
  } catch {}
  if (c && Array.isArray(c.values) && c.values.some((v) => v.id === "ssh-key")) {
    try { fs.unlinkSync(path.join(home, ".ssh", "id_ed25519_decoy")); } catch {}
  }
  try { fs.unlinkSync(CANARIES()); } catch {}
  return { ok: true, wasArmed: !!c };
}

module.exports = { pre, post, config, parsePolicy, policyFor, findPolicy, globToRegExp, matches, writtenPaths, arm, disarm, canaries, CONFIG, CANARIES };

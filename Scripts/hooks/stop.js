#!/usr/bin/env node
// The big red button's engine: one implementation for the CLI (`agentbar stop`,
// `agentbar resume`) and the app, which shells out here the way it does for rewind.
//
// Two layers (docs/protocol.md, "paused"):
//   soft  `<root>/paused` exists. Every pre-tool hook checks it first and refuses
//         the call with a reason the agent reads. Nothing new starts.
//   hard  The shell commands already running under a local agent are frozen
//         (SIGSTOP), so a `rm -rf` or a runaway loop halts mid-way. Only shell
//         subtrees under a command-line agent's own process: never the agent itself
//         (it would drop its connection), never an editor or a terminal app (those
//         shells are the person's), never this process or its parents.
// Resume thaws exactly what was frozen (SIGCONT) and removes `paused`. A link can
// never resume (docs/url-scheme.md); only a person, through a frontend.
"use strict";
const fs = require("fs");
const path = require("path");
const cp = require("child_process");
const { stateRoot } = require("./brand.js");

const ROOT = stateRoot();
const PAUSED = path.join(ROOT, "paused");
const STATE_DIR = path.join(ROOT, "state.d");

// Processes whose shell children are an agent's commands. Anything else (an editor,
// a terminal app, a desktop agent) runs shells that belong to the person.
const AGENT_BINARIES = new Set(["claude", "codex", "gemini", "qwen", "copilot", "opencode", "cursor-agent",
  "node", "bun", "deno", "amp", "goose", "aider", "python", "python3", "grok"]);
const SHELLS = new Set(["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "nu"]);

function readJSON(p) { try { return JSON.parse(fs.readFileSync(p, "utf8")); } catch { return null; } }

function writeAtomic(p, obj) {
  fs.mkdirSync(path.dirname(p), { recursive: true });
  const tmp = `${p}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(obj) + "\n", { mode: 0o600 });
  fs.renameSync(tmp, p);
}

function writeEvent(fact) {
  try {
    const ts = Date.now();
    writeAtomic(path.join(ROOT, "events.d", `${ts}-${process.pid}.json`), Object.assign({ ts }, fact));
  } catch {}
}

function sessions() {
  let names = [];
  try { names = fs.readdirSync(STATE_DIR); } catch { return []; }
  const out = [];
  for (const n of names) {
    if (!n.endsWith(".json")) continue;
    const row = readJSON(path.join(STATE_DIR, n));
    if (row) out.push(Object.assign({ id: n.slice(0, -5) }, row));
  }
  return out;
}

// pid → {ppid, comm}, from one `ps`. Empty when ps is unavailable.
function processTable() {
  const r = cp.spawnSync("ps", ["-A", "-o", "pid=,ppid=,comm="], { encoding: "utf8", timeout: 3000 });
  const table = new Map();
  if (r.status !== 0) return table;
  for (const line of r.stdout.split("\n")) {
    const m = line.match(/^\s*(\d+)\s+(\d+)\s+(.+)$/);
    if (m) table.set(Number(m[1]), { ppid: Number(m[2]), comm: path.basename(m[3].trim()).replace(/^-/, "") });
  }
  return table;
}

function children(table, pid) {
  const out = [];
  for (const [p, v] of table) if (v.ppid === pid) out.push(p);
  return out;
}

function ancestors(table, pid) {
  const out = new Set();
  let p = pid;
  for (let i = 0; i < 64 && p > 1; i++) { out.add(p); p = (table.get(p) || {}).ppid || 0; }
  return out;
}

// What a hard stop would freeze, and what it cannot stop, with why.
function plan(table = processTable()) {
  const mine = ancestors(table, process.pid);
  const freeze = [];
  const unstoppable = [];
  const seenAgents = new Set();
  for (const s of sessions()) {
    const who = s.agent_name || s.agent || "agent";
    if (s.entrypoint === "cloud") { unstoppable.push({ session: s.id, agent: who, why: "runs in the cloud, not on this Mac" }); continue; }
    const pid = Number(s.pid) || 0;
    if (!pid || !table.has(pid)) { unstoppable.push({ session: s.id, agent: who, why: "no live process to find" }); continue; }
    if (seenAgents.has(pid)) continue;
    seenAgents.add(pid);
    const comm = table.get(pid).comm;
    if (!AGENT_BINARIES.has(comm)) { unstoppable.push({ session: s.id, agent: who, why: `runs inside ${comm}; its shells are yours, so only new tool calls are refused` }); continue; }
    for (const child of children(table, pid)) {
      const c = table.get(child);
      if (!c || !SHELLS.has(c.comm) || mine.has(child)) continue;
      // The shell and everything under it, depth first.
      const stack = [child];
      while (stack.length) {
        const p = stack.pop();
        if (mine.has(p)) continue;
        freeze.push({ pid: p, comm: (table.get(p) || {}).comm || "", agentPid: pid, session: s.id });
        stack.push(...children(table, p));
      }
    }
  }
  return { freeze, unstoppable };
}

function status() {
  const p = readJSON(PAUSED);
  return p ? Object.assign({ paused: true }, p) : { paused: false };
}

// Stop everything. `hard` freezes running shell commands as well.
function stop({ via = "cli", hard = true } = {}) {
  const before = status();
  const live = sessions().filter((s) => s.entrypoint !== "cloud");
  const { freeze, unstoppable } = hard ? plan() : { freeze: [], unstoppable: [] };
  const frozen = (before.frozen || []).slice();
  for (const f of freeze) {
    try { process.kill(f.pid, "SIGSTOP"); frozen.push(f); } catch {}
  }
  const record = { since: before.since || Date.now(), via, frozen };
  writeAtomic(PAUSED, record);
  // `fresh`: the app wrote the file a moment ago and leaves the fact to us.
  if (!before.paused || before.fresh || freeze.length) {
    writeEvent({ kind: "stop", via, soft: live.length, hard: freeze.length, unstoppable: unstoppable.length });
  }
  return Object.assign({ ok: true, alreadyPaused: before.paused, sessions: live.length, unstoppable }, record);
}

// Thaw exactly what was frozen, then let tool calls through again.
function resume({ via = "cli" } = {}) {
  const before = status();
  if (!before.paused) return { ok: true, wasPaused: false, thawed: 0 };
  let thawed = 0;
  for (const f of before.frozen || []) {
    try { process.kill(f.pid, "SIGCONT"); thawed++; } catch {}
  }
  try { fs.unlinkSync(PAUSED); } catch {}
  writeEvent({ kind: "resume", via, thawed, pausedFor: Date.now() - (before.since || Date.now()) });
  return { ok: true, wasPaused: true, thawed };
}

module.exports = { PAUSED, status, stop, resume, plan, AGENT_BINARIES, SHELLS };

if (require.main === module) {
  const [verb, ...args] = process.argv.slice(2);
  const via = (args.find((a) => a.startsWith("--via=")) || "--via=app").slice(6);
  const say = (o) => process.stdout.write(JSON.stringify(o) + "\n");
  try {
    if (verb === "stop") say(stop({ via, hard: !args.includes("--soft") }));
    else if (verb === "resume") say(resume({ via }));
    else if (verb === "status") say(status());
    else if (verb === "plan") say(plan());
    else { process.stderr.write("usage: stop.js stop [--soft] | resume | status | plan [--via=app]\n"); process.exit(2); }
  } catch (e) { say({ ok: false, error: String(e && e.message || e) }); process.exit(1); }
}

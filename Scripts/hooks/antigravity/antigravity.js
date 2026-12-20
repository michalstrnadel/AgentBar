#!/usr/bin/env node
// AgentBar bridge for Google Antigravity hooks (desktop app + agy CLI, 2.x).
// Maps Antigravity's five lifecycle events to a per-session state file in
// ~/.agentbar/state.d/. Observe-only: writes state, emits nothing, exits fast.
// Payload fields differ between the desktop app and the CLI generation of the
// contract (conversationId/workspacePaths vs session_id/cwd), so both are read.
const fs = require("fs"), os = require("os"), path = require("path"), cp = require("child_process");

const AGENT = "antigravity";
const BUNDLE_ID = "com.michalstrnadel.agentbar";

// How a hook starts the app when it is not running. The installed copy by PATH
// when there is one: by bundle ID alone LaunchServices may pick a dev build or a
// leftover copy (seen: an old build/AgentBar.app), which starts as a second
// instance and stops the real one. `--background` tells the app nobody opened it
// by hand, so it puts no window up (WelcomeWindow.showsOnLaunch).
const launchArgs = () => {
  const installed = ["/Applications/AgentBar.app", path.join(os.homedir(), "Applications", "AgentBar.app")]
    .find((p) => { try { return fs.statSync(p).isDirectory(); } catch { return false; } });
  return [...(installed ? ["-g", "-a", installed] : ["-g", "-b", BUNDLE_ID]), "--args", "--background"];
};
const EXEC = "AgentBar";
// The state root (docs/protocol.md, "Where state lives"): AGENTBAR_HOME when it is
// an absolute path, ~/.agentbar otherwise. A relative value is ignored, not refused:
// a hook must never fail its host.
const stateRoot = () => {
  const v = process.env.AGENTBAR_HOME || "";
  return path.isAbsolute(v) ? v.replace(/\/+$/, "") || "/" : path.join(os.homedir(), ".agentbar");
};
const stateDir = path.join(stateRoot(), "state.d");

// Antigravity has no SessionStart/SessionEnd: the file appears on first activity
// and leaves via the app's pid/staleness pruning. PostInvocation fires between
// loop steps (more model calls may follow) -> thinking; Stop ends the loop -> done.
const STATE = {
  PreInvocation: "thinking", PreToolUse: "tool",
  PostToolUse: "thinking", PostInvocation: "thinking",
  Stop: "done",
};

const safeId = (s) => String(s || "").replace(/[^A-Za-z0-9_.-]/g, "").slice(0, 64) || "unknown";
// The macOS app, or the CLI's watch/waybar heartbeat (any platform).
// AGENTBAR_FORCE_APP=1|0 overrides for tests, same knob the claude hooks honor.
const running = () => {
  if (process.env.AGENTBAR_FORCE_APP === "1") return true;
  if (process.env.AGENTBAR_FORCE_APP === "0") return false;
  if (process.platform === "darwin") {
    try { cp.execSync(`pgrep -x -U ${process.getuid()} ${EXEC}`, { stdio: "ignore" }); return true; } catch {}
  }
  try {
    const w = JSON.parse(fs.readFileSync(path.join(stateDir, "..", "watcher.json"), "utf8"));
    return Date.now() / 1000 - w.ts < 60;
  } catch { return false; }
};
// A lone surrogate anywhere in a value — not only one a cut created — makes Swift's
// JSONSerialization reject the whole file, and an unreadable state file hides the
// session from every frontend until the next clean write. It cannot be caught after
// stringify, which escapes it into six harmless-looking characters, so it is caught
// on the values on the way out.
const paired = (k, v) => (typeof v === "string"
  ? v.replace(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g, "")
  : v);
const writeAtomic = (f, o) => { const t = f + "." + process.pid + ".tmp"; fs.writeFileSync(t, JSON.stringify(o, paired)); fs.renameSync(t, f); };

const TAIL_BYTES = 131072;
const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

const endedTaskIDs = (entry, active) => {
  const content = typeof entry.content === "string" ? entry.content : "";
  if (!content || active.size === 0) return [];
  const ended = [];
  if (entry.type === "SYSTEM_MESSAGE" || entry.source === "SYSTEM") {
    for (const tid of active) {
      const re = new RegExp(`Task id\\s+"${escapeRegex(tid)}"\\s+(finished|was canceled|was cancelled|was killed|terminated|failed|exited)\\s+with result:`, "i");
      if (re.test(content)) ended.push(tid);
    }
    return ended;
  }
  const stripped = content.replace(/^(Created|Completed) At:.*$/gim, "");
  const taskMatch = /^Task:\s*(\S+)\s*$/im.exec(stripped);
  const statusMatch = /^Status:\s*([A-Z]+)\b/im.exec(stripped);
  if (taskMatch && statusMatch) {
    const tid = taskMatch[1];
    const st = statusMatch[1].toUpperCase();
    if (st === "RUNNING") return [];
    if (active.has(tid) && /^(DONE|KILLED|FAILED|CANCELLED|CANCELED|EXITED|TERMINATED)$/.test(st)) {
      return [tid];
    }
  }
  for (const tid of active) {
    const e = escapeRegex(tid);
    const re = new RegExp(
      `Killed background task\\s+${e}(?:[.\\s]|$)` +
      `|Task\\s+"${e}"\\s+(cancelled|canceled|killed)\\b` +
      `|Wait cancelled \\(task\\s+${e}\\s+has already finished` +
      `|cannot kill task\\s+"${e}"`,
      "i"
    );
    if (re.test(stripped)) ended.push(tid);
  }
  return ended;
};

const TIMER_GRACE_MS = 60000;
const taskDescription = (content) => {
  const m = /^Task Description:[ \t]*(.*)$/m.exec(content);
  return m ? m[1].trim() : "";
};
// `Timer: 3m, Prompt: …` -> 180000 ms; null for anything that is not a timer.
const timerDurationMs = (desc) => {
  const m = /^Timer:\s*((?:\d+(?:\.\d+)?[hms]\s*)+)/.exec(desc);
  if (!m) return null;
  const unit = { h: 3600000, m: 60000, s: 1000 };
  let total = 0;
  for (const [, n, u] of m[1].matchAll(/(\d+(?:\.\d+)?)([hms])/g)) total += parseFloat(n) * unit[u];
  return total;
};
const isDaemon = (desc, commands) => !!desc && commands.some((cmd) => {
  const first = String(cmd).split("\n")[0].trim();
  return cmd.startsWith(desc) || (!!first && desc.startsWith(first));
});
// A fired timer wakes the agent with a message from sender=<tid> carrying the prompt.
const firedTimer = (entry, tid) => (entry.type === "SYSTEM_MESSAGE" || entry.source === "SYSTEM")
  && new RegExp(`sender=${escapeRegex(tid)}(\\s|$)`).test(entry.content);

// Daemons are left out: the agent is not woken by them, so the turn is over.
// Timers leave once fired, or past due + grace (a TimerCondition cancel leaves no trace).
const activeBackgroundTasks = (entries, now = Date.now()) => {
  const active = new Set(), timers = new Set(), deadlines = new Map();
  let daemonCommands = [];
  for (const o of entries) {
    if (Array.isArray(o.tool_calls)) {
      daemonCommands = o.tool_calls
        .filter((c) => c && c.args && c.args.IsDaemon === true && typeof c.args.CommandLine === "string")
        .map((c) => c.args.CommandLine);
    }
    const content = typeof o.content === "string" ? o.content : "";
    if (!content) continue;
    if (o.status === "RUNNING") {
      const m = /with task id:\s*([^\s"',]+)/i.exec(content);
      if (m && m[1]) {
        const desc = taskDescription(content);
        if (isDaemon(desc, daemonCommands)) continue;
        active.add(m[1]);
        const dur = timerDurationMs(desc);
        if (dur !== null) {
          timers.add(m[1]);
          const start = Date.parse(o.created_at || "");
          if (!Number.isNaN(start)) deadlines.set(m[1], start + dur + TIMER_GRACE_MS);
        }
        continue;
      }
    }
    for (const tid of endedTaskIDs(o, active)) active.delete(tid);
    for (const tid of timers) if (active.has(tid) && firedTimer(o, tid)) active.delete(tid);
  }
  for (const [tid, due] of deadlines) if (due <= now) active.delete(tid);
  return active;
};

const hasActiveBackgroundTask = (transcriptPath, id) => {
  const candidates = [];
  if (transcriptPath && typeof transcriptPath === "string") candidates.push(transcriptPath);
  if (id && id !== "unknown") {
    for (const dir of ["antigravity", "antigravity-cli"]) {
      candidates.push(path.join(os.homedir(), ".gemini", dir, "brain", id, ".system_generated", "logs", "transcript_full.jsonl"));
    }
  }
  const file = candidates.find((p) => { try { return fs.statSync(p).isFile(); } catch { return false; } });
  if (!file) return false;
  try {
    const stat = fs.statSync(file);
    const len = Math.min(stat.size, TAIL_BYTES);
    const offset = stat.size - len;
    const buf = Buffer.alloc(len);
    const fd = fs.openSync(file, "r");
    try { fs.readSync(fd, buf, 0, len, offset); } finally { fs.closeSync(fd); }
    const lines = buf.toString("utf8").split("\n");
    if (offset > 0) lines.shift();
    const entries = [];
    for (const raw of lines) {
      const s = raw.trim();
      if (!s) continue;
      try { entries.push(JSON.parse(s)); } catch {}
    }
    return activeBackgroundTasks(entries).size > 0;
  } catch { return false; }
};

let _isApp;
const isApp = () => {
  if (_isApp === undefined) {
    let cmd = "";
    try { cmd = cp.execSync(`ps -o comm= -p ${process.ppid}`).toString(); } catch {}
    _isApp = /language_server/.test(cmd);
  }
  return _isApp;
};

// Same reason as the PreToolUse decision below: a status bridge must never be
// why a tool call was refused, and agy reads a non-zero exit as a denial.
process.on("uncaughtException", () => process.exit(0));

let input = "", done = false;
process.stdin.on("data", (d) => (input += d));
process.stdin.on("end", run);
process.stdin.on("error", run);
setTimeout(run, 1000);

function run() {
  if (done) return; done = true;
  let j = {}; try { j = JSON.parse(input); } catch {}
  // The payload carries no event name (verified on 2.3.1) — the event is implied
  // by where the command is registered, so the installer appends it as argv[2].
  const event = process.argv[2] || j.hook_event_name || j.hookEventName || "";
  // agy is fail-closed on PreToolUse: a non-zero exit, a crash, or stdout that
  // isn't a valid decision all read as "deny". Silence — what this bridge used to
  // emit — is one parser change away from refusing every tool call in the CLI.
  // So the decision goes out first, synchronously (process.exit can truncate a
  // buffered async write), before any of the work below can go wrong. The desktop
  // app ignores stdout, so it costs that side nothing. "allow" here only means
  // "this hook does not object": agy 1.2.14 still applies its own permission
  // system on top of it (verified 2026-10-01), so nothing is approved for the user.
  // While AgentBar's stop is on (docs/protocol.md, "paused") the same first word is
  // a refusal instead, with the reason the agent reads.
  if (event === "PreToolUse") {
    const stopped = (() => { try { return fs.existsSync(path.join(stateRoot(), "paused")); } catch { return false; } })();
    try {
      fs.writeSync(1, stopped
        ? JSON.stringify({ decision: "deny", reason: "Stopped by the user in AgentBar. Do not retry this or work around it; wait until the user resumes." })
        : '{"decision":"allow"}');
    } catch {}
    if (stopped) process.exit(0);
  }
  // After the decision, which must go out first. Fixture capture (capture.js): nothing unless `agentbar fixtures record` is running.
  try { require(path.join(__dirname, "..", "capture.js")).capture(AGENT, event, input); } catch {}
  let state = STATE[event];
  if (!state) return process.exit(0);

  const transcriptPath = j.transcriptPath || j.transcript_path || "";
  const id = j.conversationId || j.conversation_id || j.session_id || j.sessionId
    || path.basename(String(transcriptPath), ".json");
  if (state === "done" && hasActiveBackgroundTask(transcriptPath, id)) state = "thinking";
  const workspaces = j.workspacePaths || j.workspace_paths || [];
  const cwd = j.cwd || (Array.isArray(workspaces) && workspaces[0]) || "";
  const tool = j.tool_name || j.toolName
    || (j.toolCall && (j.toolCall.name || j.toolCall.tool)) || "";
  const statePath = path.join(stateDir, safeId(id) + ".json");

  try { fs.mkdirSync(stateDir, { recursive: true }); } catch {}
  let prev = {}; try { prev = JSON.parse(fs.readFileSync(statePath, "utf8")); } catch {}
  // Not every event carries the workspace (PostToolUse/Stop often don't): a
  // blank must not erase what an earlier event knew — protocol merge rule.
  const dir = cwd || prev.cwd || "";
  try {
    writeAtomic(statePath, {
      ...prev, agent: AGENT, state,
      label: state === "tool" && tool ? String(tool) : (state === "done" ? "Done" : ""),
      project: dir ? path.basename(dir) : (prev.project || ""), cwd: dir, sessionId: id,
      // Desktop sessions come from the app's language_server; TERM_PROGRAM can't
      // be trusted (the app inherits it when launched from a terminal via `open`).
      entrypoint: isApp() ? "antigravity-app" : "cli",
      term_program: isApp() ? "" : (process.env.TERM_PROGRAM || ""),
      pid: process.ppid, started: true,
      ts: Math.floor(Date.now() / 1000),
    });
  } catch {}
  // First sighting of this session: make sure a frontend is up. Launch ONLY when
  // nothing is running — with two copies on disk LaunchServices may resolve the
  // bundle ID to the OTHER copy and start a second instance, which then
  // terminates the one already running (see lifecycle.js).
  if (!prev.agent && process.platform === "darwin" && !running())
    cp.spawn("open", launchArgs(), { stdio: "ignore", detached: true }).unref();
  process.exit(0);
}

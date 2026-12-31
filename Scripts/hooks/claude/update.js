#!/usr/bin/env node
// Claude Code hook -> ~/.agentbar/state.d/<session_id>.json
// Usage: node update.js <prompt|pre|post|stop|compact|fail|denied|elicit|elicited|substart|substop>
//        (hook JSON on stdin)
// Permission state is owned solely by permission.js: it writes richer labels and,
// unlike Notification events, can never land late and overwrite a newer state.
// Event-to-state mapping ported from AI Status Notifier (proven in daily use).

const fs = require("fs");
const os = require("os");
const path = require("path");

// Claude by default; agents with Claude-compatible hooks (Qwen Code) register
// this same script with AGENTBAR_AGENT set to their id.
const AGENT = String(process.env.AGENTBAR_AGENT || "claude").replace(/[^a-z]/g, "") || "claude";
// The state root (docs/protocol.md, "Where state lives"): AGENTBAR_HOME when it is
// an absolute path, ~/.agentbar otherwise. A relative value is ignored, not refused:
// a hook must never fail its host.
const stateRoot = () => {
  const v = process.env.AGENTBAR_HOME || "";
  return path.isAbsolute(v) ? v.replace(/\/+$/, "") || "/" : path.join(os.homedir(), ".agentbar");
};
const stateDir = path.join(stateRoot(), "state.d");
const event = process.argv[2] || "";

// What a refused tool call tells the agent while AgentBar's stop is on. The same
// sentence in every bridge (Scripts/test/stop-test.sh checks them).
const STOPPED = "Stopped by the user in AgentBar. Do not retry this or work around it; wait until the user resumes.";
// The same for a stop of this one session (docs/protocol.md, "stops.d").
const STOPPED_ONE = "The user stopped this session in AgentBar. Do not retry this or work around it; end your turn and wait until the user writes to you.";
// The agents a stop of one session was seen to work for (Scripts/test/stop-one-test.sh).
const STOPS = new Set(["claude", "codex", "copilot"]);

// Written by the compact event, read by lifecycle.js and by the frontends
// (Session.compactingLabel) — the three must agree on the exact string.
const COMPACTING = "Compacting…";

// Why a turn ended badly, in a few words (Claude Code's StopFailure `error`). An
// id this table does not know gives no label rather than a guessed one.
const FAILURE_LABELS = {
  rate_limit: "Rate limited", authentication_failed: "Sign-in failed",
  billing_error: "Billing problem", server_error: "API error",
  overloaded: "API overloaded", invalid_request: "Invalid request",
  max_output_tokens: "Output limit hit",
};
// A used-up plan limit is not a breakage, and Claude Code says which one and until when:
// "You've hit your weekly limit · resets Jan 2, 2027 at 6am (Europe/Prague) · …". The words
// for the row, or "" for any other failure (a passing 429 stays "Rate limited").
const limitWords = (p) => {
  if (p.error !== "rate_limit" || typeof p.last_assistant_message !== "string") return "";
  const m = /\bhit your ([\w-]+(?: [\w-]+){0,2}) limit\b(?:[^\n]*?\bresets ([^·\n(]{1,40}))?/i.exec(p.last_assistant_message.slice(0, 500));
  if (!m) return "";
  const until = m[2] ? oneLine(m[2].replace(/, \d{4}\b/, "")).trim() : "";
  return m[1][0].toUpperCase() + m[1].slice(1) + " limit" + (until ? ", resets " + until : "");
};
// How long a subagent stays listed with no news of it. One Claude Code announced
// (SubagentStart) is known to be running until its SubagentStop, so it may think
// quietly for a long while; one only seen through its tool events is not, except while
// one of its tools runs (`busy`): a build of ten minutes is work, not silence.
const RUN_TTL = 120, OPEN_RUN_TTL = 1800;

const TOOL_LABELS = {
  Bash: "Running command", Edit: "Editing", Write: "Writing", MultiEdit: "Editing",
  NotebookEdit: "Editing", Read: "Reading", Grep: "Searching", Glob: "Searching",
  WebFetch: "Browsing web", WebSearch: "Searching web", Task: "Delegating",
  Agent: "Delegating", // Task's name since Claude Code 2.1.63
  TodoWrite: "Planning", TaskCreate: "Planning", TaskUpdate: "Planning",
  // Qwen Code tool ids (Gemini CLI heritage: lowercase snake_case).
  run_shell_command: "Running command", write_file: "Writing", edit: "Editing",
  replace: "Editing", read_file: "Reading", read_many_files: "Reading",
  grep: "Searching", glob: "Searching", web_fetch: "Browsing web",
  google_web_search: "Searching web", save_memory: "Noting",
};

// A shell command that runs tests (shared with the app through a fixture). Its own
// file; a copy of the hooks that lacks it must still write rows, so a miss is "no".
let isTestRun = () => false;
try { ({ isTestRun } = require("./testrun.js")); } catch {}
const SHELL_TOOLS = new Set(["Bash", "run_shell_command"]);
const EDIT_TOOLS = new Set(["Edit", "Write", "MultiEdit", "NotebookEdit"]);

const safeId = (s) => String(s || "").replace(/[^A-Za-z0-9_.-]/g, "").slice(0, 64) || "unknown";

// A prefix on the row's name, for an agent whose rows another writer already
// names. Codex's notify bridge has always written `codex-<thread-id>`, and
// `Weight.codex` finds the rollout by stripping that prefix straight back off —
// so the hooks have to agree with it, or the token weight quietly disappears and
// one session turns into two rows. Empty for every other agent, which is why
// nothing else changes shape.
const idPrefix = String(process.env.AGENTBAR_ID_PREFIX || "").replace(/[^A-Za-z0-9_.-]/g, "");
const rowId = (s) => (idPrefix ? safeId(idPrefix + safeId(s)) : safeId(s));
// A lone surrogate anywhere in a value — not only one a cut created — makes Swift's
// JSONSerialization reject the whole file, and an unreadable state file hides the
// session from every frontend until the next clean write. It cannot be caught after
// stringify, which escapes it into six harmless-looking characters, so it is caught
// on the values on the way out.
const paired = (k, v) => (typeof v === "string"
  ? v.replace(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g, "")
  : v);
// Never end a cut on a lone high surrogate: JSON.stringify escapes one happily,
// but Swift's JSONSerialization rejects the whole file — and an unreadable state
// file hides the session from every frontend for the rest of the turn.
const sliceSafe = (s, n) => {
  const cut = s.slice(0, n);
  const last = cut.charCodeAt(cut.length - 1);
  return last >= 0xd800 && last <= 0xdbff ? cut.slice(0, -1) : cut;
};
// One display line: the prompt names the task in a row, not a transcript.
const oneLine = (s) => sliceSafe(String(s).replace(/\s+/g, " ").trim(), 120);

// One line of what the agent last said, for done rows. The Stop payload's
// last_assistant_message is the primary source (verified on 2.1.234 — the
// transcript flushes the final text only at session end, far too late to read
// back). The transcript tail below stays as the fallback for versions that
// don't carry the field. Best-effort by design: any miss returns "" and the
// recap is simply omitted.
const RECAP_TAIL = 64 * 1024;
const RECAP_MAX = 160;
const cleanRecapText = (text) => {
  const cleaned = String(text || "")
    .replace(/```[^]*?```/g, " ")    // fenced code blocks ([^] spans newlines)
    .replace(/^#{1,6}\s+/gm, "")     // heading markers
    .replace(/^\s*[-*+]\s+/gm, "")   // bullet markers
    .replace(/^\s*\d+[.)]\s+/gm, "") // numbered-list markers
    .replace(/[`*_]/g, "")           // inline backticks / bold / italics
    .replace(/\s+/g, " ")
    .trim();
  return sliceSafe(cleaned, RECAP_MAX);
};
const recapFromTranscript = (file) => {
  try {
    if (typeof file !== "string" || !file) return "";
    const fd = fs.openSync(file, "r");
    let chunk = "";
    try {
      const size = fs.fstatSync(fd).size;
      const len = Math.min(size, RECAP_TAIL);
      const buf = Buffer.alloc(len);
      fs.readSync(fd, buf, 0, len, size - len);
      chunk = buf.toString("utf8");
    } finally { fs.closeSync(fd); }
    const lines = chunk.split("\n");
    // Newest first. The first line of the window may be torn mid-JSON by the
    // 64 KB cut — its parse fails and the loop just skips it.
    for (let i = lines.length - 1, scanned = 0; i >= 0 && scanned < 200; i--, scanned++) {
      let e;
      try { e = JSON.parse(lines[i]); } catch { continue; }
      if (!e) continue;
      // A real user prompt is the turn boundary: past it, any assistant text
      // belongs to the PREVIOUS turn and must not pose as this one's result.
      // (tool_result entries are also type "user" — those ride inside the turn,
      // and sidechain user entries belong to subagents, not the turn structure.)
      if (e.type === "user") {
        if (e.isSidechain) continue;
        const c = e.message && e.message.content;
        const isPrompt = typeof c === "string" ||
          (Array.isArray(c) && c.some((b) => b && b.type === "text"));
        if (isPrompt) break;
        continue;
      }
      if (e.type !== "assistant" || e.isSidechain || e.isApiErrorMessage) continue;
      const content = e.message && e.message.content;
      if (!Array.isArray(content)) continue;
      const text = content
        .filter((c) => c && c.type === "text" && typeof c.text === "string")
        .map((c) => c.text).join(" ");
      const cleaned = cleanRecapText(text);
      if (cleaned) return cleaned;
      // tool_use- or thinking-only assistant entry — keep walking back.
    }
  } catch {}
  return "";
};

// The rewind engine, one directory up (copied with the hooks). Loaded lazily and
// only on the events that use it; a copy without it, or one that throws while
// loading, means no snapshot — never a failed hook.
const tripwire = () => {
  try { return require(path.join(__dirname, "..", "tripwire.js")); } catch { return null; }
};
const rewind = () => {
  try { return require(path.join(__dirname, "..", "snapshot.js")); } catch { return null; }
};

// A prompt a person wrote. What the harness starts a turn with (a finished background
// task, a reminder) begins with a tag.
const isTyped = (s) => {
  const t = typeof s === "string" ? s.trim() : "";
  return t !== "" && (!t.startsWith("<") || t.startsWith("<pasted_content"));
};

// One diagnostic per process, never more: this hook fires on every event, so an
// unconditional log would flood the host agent's stderr. Self-swallowing and
// stderr-only — it can neither throw nor delay the exit.
let warned = false;
const warn = (what, err) => {
  if (warned) return;
  warned = true;
  try { console.error("[agentbar] " + what + " failed: " + ((err && err.message) || err)); } catch {}
};

// Same three guards its sibling hooks carry: EOF is the normal path, but a
// stdin that errors or never closes must not park this process until Claude
// Code's 60s hook timeout kills it — that would freeze a tool call for a
// minute, which is precisely what "hooks never block the host" forbids.
let raw = "", started = false;
process.stdin.on("data", (d) => (raw += d));
process.stdin.on("end", run);
process.stdin.on("error", run);
setTimeout(run, 1000);

function run() {
  if (started) return; started = true;
  // Fixture capture (capture.js): nothing unless `agentbar fixtures record` is running.
  try { require(path.join(__dirname, "..", "capture.js")).capture(AGENT, event, raw); } catch {}
  let p = {};
  try { p = JSON.parse(raw || "{}"); } catch {}
  // No session id, no row: junk, an empty stdin, or one still arriving when the
  // fallback timer fired would otherwise write `unknown.json`, a row pinned to
  // the agent's pid that stays for the agent's whole life. The sibling hooks
  // (permission, cursor, gemini) already leave in this case.
  if (!p || typeof p.session_id !== "string" || !p.session_id) process.exit(0);

  // The session's own file is both the unit of state and the liveness marker; writing it on
  // any event also picks up sessions that predate the hook install (no SessionStart fired).
  const sid = rowId(p.session_id);
  const statePath = path.join(stateDir, sid + ".json");

  let prev = {};
  try { prev = JSON.parse(fs.readFileSync(statePath, "utf8")); } catch {}

  // SubagentStart / SubagentStop (Claude Code 2.0.43+): they change who is working
  // for the session, never the session's own state, so they merge into the row
  // instead of rebuilding it — a permission card, a recap or a compaction's
  // `resume` must survive a subagent coming or going. No row yet, or a stop for a
  // subagent the row does not list (the turn's end already cleared it): nothing to say.
  if (event === "substart" || event === "substop") {
    const now = Math.floor(Date.now() / 1000);
    const id = typeof p.agent_id === "string" ? p.agent_id.slice(0, 100) : "";
    const live = liveRuns(prev, now);
    let next = null;
    if (id && event === "substart" && prev.state && !["done", "error", "idle"].includes(prev.state)) {
      const type = typeof p.agent_type === "string" && p.agent_type ? oneLine(p.agent_type).slice(0, 60) : "subagent";
      next = [...live.filter((r) => r.id !== id), { id, type, ts: now, open: true }].slice(-8);
    } else if (id && event === "substop" && live.some((r) => r.id === id)) {
      next = live.filter((r) => r.id !== id);
    }
    if (!next) process.exit(0);
    const out = { ...prev, ts: now };
    if (next.length) out.subagentRuns = next; else delete out.subagentRuns;
    write(statePath, out);
  }

  // A subagent's tool events carry the subagent's own cwd — a worktree under
  // .claude/worktrees/agent-…, when it was given one — and the row is the
  // session's, not the subagent's: its directory stays the session's own.
  const fromSubagent = typeof p.agent_id === "string" && p.agent_id !== "";
  const cwd = (fromSubagent && prev.cwd) || p.cwd || prev.cwd || "";
  const project = cwd ? path.basename(cwd) : prev.project || "";
  const ts = Math.floor(Date.now() / 1000);
  let state = "idle", label = "", limit = "";
  const input = p.tool_input && typeof p.tool_input === "object" ? p.tool_input : {};
  const testRun = SHELL_TOOLS.has(p.tool_name) && isTestRun(input.command);

  // The big red button (docs/protocol.md, "paused"): while `paused` exists every
  // tool call is refused, with a reason the agent can read. A refusal and never an
  // allow, so rule 3 holds; the row is left as it was. One stat, nothing else read.
  if (event === "pre" && fs.existsSync(path.join(stateRoot(), "paused"))) {
    try {
      fs.writeSync(1, JSON.stringify({ hookSpecificOutput: {
        hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: STOPPED } }));
    } catch {}
    process.exit(0);
  }

  // Only this session was stopped (docs/protocol.md, "stops.d"): nothing more of its turn
  // runs. It holds until the person writes to the session, and that is where it ends; a
  // turn the harness began by itself (a finished background task: it starts with "<")
  // lifts nothing. Claude Code ends the turn on `continue: false` and says no Stop after
  // it, so the row is written here. Codex runs the tool when it finds that word beside a
  // refusal (measured, 0.157.0), so everyone else gets the refusal alone.
  const halt = path.join(stateRoot(), "stops.d", sid + ".json");
  if (event === "prompt" && isTyped(p.prompt)) { try { fs.unlinkSync(halt); } catch {} }
  const halted = event !== "prompt" && fs.existsSync(halt);
  if (halted && (event === "pre" || (event === "post" && AGENT === "claude"))) {
    try {
      fs.writeSync(1, JSON.stringify({
        ...(AGENT === "claude" ? { continue: false, stopReason: "Stopped from AgentBar" } : {}),
        ...(event === "pre" ? { hookSpecificOutput: {
          hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: STOPPED_ONE } } : {}) }));
    } catch {}
    // A subagent's end is not the session's: its parent hears of the stop at its own next step.
    if (AGENT === "claude" && !fromSubagent && prev.agent) write(statePath, { ...prev, state: "idle", label: "Stopped", ts });
    process.exit(0);
  }

  // Tripwires (Scripts/hooks/tripwire.js): a repo policy, the loop wire, canaries.
  // They may refuse, send to the person ("ask"), or stop everyone; never allow.
  if (event === "pre" || event === "post") {
    const wires = tripwire();
    if (wires && event === "pre") {
      const shell = SHELL_TOOLS.has(p.tool_name) && typeof input.command === "string" ? input.command : "";
      const v = wires.pre({ session: sid, agent: AGENT, cwd: p.cwd || cwd, tool: p.tool_name, input, shell });
      if (v) {
        try {
          fs.writeSync(1, JSON.stringify({ hookSpecificOutput: {
            hookEventName: "PreToolUse", permissionDecision: v.action, permissionDecisionReason: v.reason } }));
        } catch {}
        if (v.action === "deny") process.exit(0);
      }
    } else if (wires) {
      const hit = wires.post({ session: sid, agent: AGENT, output: p.tool_response });
      if (hit) {
        // The output already reached the agent; what it reads next is why it stopped.
        try { fs.writeSync(1, JSON.stringify({ decision: "block", reason: hit.reason })); } catch {}
      }
    }
  }

  // Rewind: a point at each turn's start (detached), and the tape plus a bounded
  // point before a shell command that changes files in place. The tool's own cwd,
  // not the row's: a subagent in a worktree changes the worktree.
  if (event === "prompt" || (event === "pre" && typeof input.command === "string")) {
    const snap = rewind();
    const where = p.cwd || cwd;
    if (snap && event === "prompt") snap.onPrompt({ cwd: where, session: sid, agent: AGENT });
    else if (snap && snap.isShellTool(p.tool_name)) {
      try { snap.onShell({ cwd: where, session: sid, agent: AGENT, command: input.command }); }
      catch (e) { warn("rewind snapshot", e); }
    }
  }

  switch (event) {
    case "prompt": state = "thinking"; label = "Thinking…"; break;
    case "pre":
      state = "tool";
      label = testRun ? "Running tests" : TOOL_LABELS[p.tool_name] || "Using tool";
      break;
    case "post":   state = "thinking"; label = "Thinking…"; break;
    // A turn that ends because it was stopped is not one that finished.
    case "stop":    state = halted ? "idle" : "done"; label = halted ? "Stopped" : ""; break;
    // PreCompact: the session is busy summarising its own context. It is not a
    // state of its own (docs/protocol.md stays as it is) — a label on "thinking",
    // the channel permission and question already use for their detail. What it
    // was doing before is kept in `resume`, so the SessionStart that ends the
    // compaction can put it back: a manual /compact between turns must return to
    // "done", not leave the row saying "Compacting…" until the next prompt.
    case "compact": state = "thinking"; label = COMPACTING; break;
    // Agents that report a failed turn separately (Qwen's StopFailure, Copilot's
    // ErrorOccurred). The turn is over, but it is not a success — a green tick
    // and a celebration cue over an error would be a lie.
    // Copilot alone says whether it intends to retry; a recoverable error is
    // mid-turn noise, and painting the row red for it would end the turn twice.
    // Qwen never carries the field, so the check leaves it exactly as it was.
    // Claude Code's StopFailure (2.1.78+) says why in `error`: a rate limit, a
    // failed sign-in, an overloaded API.
    // A failure that arrives with no turn running ends nothing: Claude Code fired
    // StopFailure (server_error) an hour after a turn had ended cleanly, from a
    // request outside any turn, and the finished row turned "failed" for good.
    case "fail":
      if (prev.state === "done" || prev.state === "idle") return;
      if (p.recoverable === true) { state = "thinking"; label = "Thinking…"; }
      else { state = "error"; limit = limitWords(p); label = limit || FAILURE_LABELS[p.error] || ""; }
      break;
    // Elicitation (2.1.76+): an MCP server asks the person for input — a form, or a
    // URL to sign in at — and the session waits on them until it is answered. It is
    // a question, not a permission: no hook here answers it (this one prints
    // nothing), so the row hands over to the terminal. What it was doing before is
    // kept in `resume`, so ElicitationResult puts the call back where it was.
    case "elicit": {
      const msg = typeof p.message === "string" ? oneLine(p.message).slice(0, 80) : "";
      const server = typeof p.mcp_server_name === "string" ? oneLine(p.mcp_server_name).slice(0, 40) : "";
      state = "question";
      label = msg || (server ? server + " asks for input" : "Asks for input");
      break;
    }
    case "elicited": {
      const r = prev.state === "question" && prev.resume && typeof prev.resume === "object" ? prev.resume : null;
      if (r && typeof r.state === "string" && !["question", "permission"].includes(r.state)) {
        state = r.state; label = typeof r.label === "string" ? r.label : "";
      } else { state = "thinking"; label = "Thinking…"; }
      break;
    }
    // PermissionDenied: auto mode's classifier refused a tool call. The model is
    // told and carries on, so the turn goes on; what was refused is kept below.
    // Nothing is printed: `{retry: true}` would be an answer, and this hook gives none.
    case "denied": state = "thinking"; label = "Thinking…"; break;
    default: return;
  }

  const out = {
    agent: AGENT,
    state, label,
    project, cwd,
    // The same value the file is named, prefix and sanitising included. The file
    // name is the identity and this field is informative — but a row whose two
    // spellings of one id disagree is a trap waiting for the next reader.
    sessionId: sid,
    // "cli" | "claude-desktop" | … — which surface runs the session; used for row clicks.
    entrypoint: process.env.CLAUDE_CODE_ENTRYPOINT || prev.entrypoint || "",
    // Terminal app for CLI sessions (Apple_Terminal, iTerm.app, WarpTerminal, …).
    term_program: process.env.TERM_PROGRAM || prev.term_program || "",
    // Hooks are spawned directly by the session's `claude` process, so ppid is that process;
    // the app probes it with kill(pid, 0) to prune dead sessions.
    pid: process.ppid,
    started: true,
    // Why it failed, when that is a used-up limit: frontends keep such a row quiet.
    ...(limit ? { failure: "limit" } : {}),
    // This hook reads `stops.d`, so a stop of this one session reaches it.
    ...(STOPS.has(AGENT) ? { stops: true } : {}),
    // Set once and preserved from then on — elapsed time depends on it never moving.
    // First-write fallback covers sessions that predate the field (or the hook).
    started_at: prev.started_at || ts,
    ts,
  };
  // The latest prompt names the task the session is on; older fields ride along.
  // Not everything arriving as a "prompt" is the user's task: the harness injects
  // system turns (task notifications, local-command wrappers — they start with
  // "<"), and slash commands are commands, not tasks. Those must never rename
  // the row, so the previous task survives them.
  // Text the person pasted rides inside <pasted_content> tags; the task is what
  // they typed around it, and a prompt that is only a paste is named as one.
  const cand = event === "prompt" && typeof p.prompt === "string" ? p.prompt.trim() : "";
  const pasted = cand.startsWith("<pasted_content");
  const own = cand
    .replace(/<pasted_content\b[^>]*>[\s\S]*?<\/pasted_content\b[^>]*>/g, " ")
    .replace(/<pasted_content\b[^>]*>[\s\S]*$/, " ")
    .trim();
  if (cand && (pasted || !cand.startsWith("<")) && !cand.startsWith("/"))
    out.prompt = own ? oneLine(own) : "(pasted text)";
  else if (prev.prompt) out.prompt = prev.prompt;
  const model = typeof p.model === "string" ? p.model : (p.model && p.model.display_name) || "";
  if (model) out.model = String(model);
  else if (prev.model) out.model = prev.model;
  // A short ring of the turn's tool steps, oldest → newest, consecutive
  // duplicates collapsed — the island renders it as a quiet breadcrumb.
  // Optional and additive (docs/protocol.md). Like recap, a new prompt starts
  // it clean: the feed describes the task the session is on NOW.
  const ring = Array.isArray(prev.activity)
    ? prev.activity.filter((x) => typeof x === "string") : [];
  if (event === "pre") {
    out.activity = (ring[ring.length - 1] === label ? ring : [...ring, label]).slice(-5);
  } else if (event !== "prompt" && ring.length) {
    out.activity = ring;
  }
  // The agent's own task list, counted: Claude Code rewrites it whole with
  // TodoWrite, so each call is the truth. Carried on every other event, dropped
  // by a new prompt (a new task starts without the old list).
  const todos = event === "pre" && p.tool_name === "TodoWrite" && p.tool_input
    && Array.isArray(p.tool_input.todos) ? p.tool_input.todos.filter((t) => t && typeof t === "object") : null;
  if (todos && todos.length) {
    const active = todos.find((t) => t.status === "in_progress");
    const said = active && (typeof active.activeForm === "string" ? active.activeForm : active.content);
    out.todo = { done: todos.filter((t) => t.status === "completed").length, total: Math.min(todos.length, 200),
                 ...(typeof said === "string" && said.trim() ? { now: oneLine(said).slice(0, 60) } : {}) };
  } else if (event !== "prompt" && prev.todo && typeof prev.todo === "object" && !prev.tasks) {
    out.todo = prev.todo;
  }
  // Since 2.1.233 Claude Code keeps the list with TaskCreate / TaskUpdate instead
  // (TodoWrite is off by default), one task per call, so the list is rebuilt here
  // from what each call did. Read after the call: a create's id is only in its
  // result, and an update that failed changed nothing. The list outlives a turn,
  // like Claude Code's own; a new prompt drops it only once every task is done.
  let tasks = Array.isArray(prev.tasks)
    ? prev.tasks.filter((t) => t && typeof t.id === "string").slice(-50) : null;
  if (event === "post" && p.tool_input && typeof p.tool_input === "object") {
    const i = p.tool_input, r = p.tool_response && typeof p.tool_response === "object" ? p.tool_response : {};
    const words = (t) => oneLine(String(t || "")).slice(0, 60);
    if (p.tool_name === "TaskCreate" && r.task && typeof r.task.id === "string") {
      tasks = [...(tasks || []).filter((t) => t.id !== r.task.id),
               { id: r.task.id.slice(0, 40), s: "pending", a: words(i.activeForm || i.subject) }].slice(-50);
    } else if (p.tool_name === "TaskUpdate" && typeof i.taskId === "string" && tasks && r.success !== false) {
      tasks = i.status === "deleted" ? tasks.filter((t) => t.id !== i.taskId)
        : tasks.map((t) => t.id !== i.taskId ? t : {
            ...t,
            s: ["pending", "in_progress", "completed"].includes(i.status) ? i.status : t.s,
            a: i.activeForm || i.subject ? words(i.activeForm || i.subject) : t.a,
          });
    }
  }
  if (tasks && event === "prompt" && tasks.every((t) => t.s === "completed")) tasks = null;
  if (tasks && tasks.length) {
    out.tasks = tasks;
    const active = tasks.find((t) => t.s === "in_progress");
    out.todo = { done: tasks.filter((t) => t.s === "completed").length, total: tasks.length,
                 ...(active && active.a ? { now: active.a } : {}) };
  }
  // Subagents working for this session, newest last: Claude Code puts agent_id
  // and agent_type on every tool event fired from inside one. There is no
  // SubagentStart here on purpose (an event an older Claude Code does not know
  // is a settings file it may refuse), so a subagent counts as running while its
  // tools keep arriving, and the main turn's prompt or stop clears the list.
  // Since 1.65.0 SubagentStart and SubagentStop are wired as well (above): they
  // announce one before its first tool and take it off the moment it is done.
  const runs = liveRuns(prev, ts);
  if ((event === "pre" || event === "post") && typeof p.agent_id === "string" && p.agent_id) {
    const type = typeof p.agent_type === "string" && p.agent_type ? oneLine(p.agent_type).slice(0, 60) : "subagent";
    const was = runs.find((r) => r.id === p.agent_id.slice(0, 100));
    const next = runs.filter((r) => r.id !== p.agent_id.slice(0, 100));
    next.push({ id: p.agent_id.slice(0, 100), type, ts, ...(was && was.open ? { open: true } : {}),
      ...(event === "pre" ? { busy: true } : {}) });
    out.subagentRuns = next.slice(-8);
  } else if (event !== "prompt" && event !== "stop" && event !== "fail" && runs.length) {
    out.subagentRuns = runs;
  }
  // What auto mode refused this turn, newest only, with how many: a session that
  // keeps getting refused is one the person wants to look at. Carried until the
  // next prompt, which starts a task that has not been refused anything yet.
  if (event === "denied") {
    const i = p.tool_input && typeof p.tool_input === "object" ? p.tool_input : {};
    const what = typeof i.command === "string" ? i.command.split("\n")[0]
      : typeof i.file_path === "string" ? path.basename(i.file_path)
      : typeof i.url === "string" ? i.url : typeof i.pattern === "string" ? i.pattern : "";
    const before = prev.blocked && typeof prev.blocked === "object" ? Number(prev.blocked.n) || 0 : 0;
    out.blocked = {
      tool: oneLine(String(p.tool_name || "")).slice(0, 40),
      what: oneLine(what).slice(0, 80),
      reason: oneLine(String(p.reason || "")).slice(0, 200),
      n: Math.min(before + 1, 99),
      ts,
    };
  } else if (event !== "prompt" && prev.blocked && typeof prev.blocked === "object") {
    out.blocked = prev.blocked;
  }
  // Every refusal, not only the newest, for the decision history: a frontend turns
  // each one into a decisions.jsonl row keyed by its tool_use_id (the hook writes no
  // journal — docs/protocol.md). Kept across prompts, newest last, at most 20, so a
  // frontend that was not looking during the turn still finds it. A refusal with no
  // id cannot be counted once, so it is not offered to be counted at all.
  const refused = Array.isArray(prev.refused)
    ? prev.refused.filter((r) => r && typeof r === "object" && typeof r.id === "string" && r.id)
    : [];
  const useId = typeof p.tool_use_id === "string" && /^[^\s\u0000-\u001f\u007f]{1,128}$/.test(p.tool_use_id)
    ? p.tool_use_id : "";
  if (event === "denied" && useId && !refused.some((r) => r.id === useId)) {
    const i = p.tool_input && typeof p.tool_input === "object" ? p.tool_input : {};
    const input = {};
    // The same fields, under the same names and caps, the mod keeps for a call
    // (mods.d `input`): the frontend shapes both through one function.
    for (const k of ["command", "file_path", "url"]) {
      if (typeof i[k] === "string") input[k] = sliceSafe(i[k], 2048);
    }
    if (!input.file_path) {
      const alt = ["notebook_path", "path", "filePath"].find((k) => typeof i[k] === "string" && i[k]);
      if (alt) input.file_path = sliceSafe(i[alt], 2048);
    }
    refused.push({
      id: useId,
      tool: sliceSafe(String(p.tool_name || "").replace(/\s+/g, " ").trim(), 128),
      input,
      reason: sliceSafe(String(p.reason || "").replace(/\s+/g, " ").trim(), 300),
      ts,
    });
  }
  if (refused.length) out.refused = refused.slice(-20);
  // How the session's tools have been going, for the mascot (docs/protocol.md).
  // A failed call arrives as "post" too — Claude Code's PostToolUseFailure, wired
  // to the same verb as Qwen's and Copilot's — and only its event name tells it
  // apart. An interrupt is the person stopping the call, not the call failing, so
  // it counts neither way. All four fields outlive a prompt: a streak of failures
  // or a red test run is still true of the session when the next task starts.
  const failure = /^posttoolusefailure$/i.test(String(p.hook_event_name || ""));
  const settled = event === "post" && p.is_interrupt !== true;
  const prevFails = prev.fails && typeof prev.fails === "object" ? Number(prev.fails.streak) || 0 : 0;
  if (settled && failure) out.fails = { streak: Math.min(prevFails + 1, 99), at: ts };
  else if (!(settled && !failure) && prevFails > 0) out.fails = prev.fails;
  // The newest test run's verdict, and the moment one went green after a red one:
  // an earned celebration rather than another finished turn. A pull request opened
  // is the other one.
  const prevTests = prev.tests && typeof prev.tests === "object" && ["red", "green"].includes(prev.tests.last)
    ? prev.tests : null;
  if (settled && testRun) out.tests = { last: failure ? "red" : "green", ts };
  else if (prevTests) out.tests = prevTests;
  const greenAgain = settled && testRun && !failure && prevTests && prevTests.last === "red";
  const prOpened = settled && !failure && SHELL_TOOLS.has(p.tool_name)
    && /(^|[\s;&|(])gh\s+pr\s+create(\s|$)/.test(String(input.command || ""));
  if (greenAgain || prOpened) out.comeback = ts;
  else if (Number.isFinite(prev.comeback) && prev.comeback > 0) out.comeback = prev.comeback;
  // How many the session has had: what Your Day's Comeback Kid counts.
  const prevComebacks = Number.isInteger(prev.comebacks) && prev.comebacks > 0 ? prev.comebacks : 0;
  if (greenAgain || prOpened) out.comebacks = Math.min(prevComebacks + 1, 999);
  else if (prevComebacks > 0) out.comebacks = prevComebacks;
  // The files the session changed lately, newest last, at most 20, one entry per
  // path: what lets a frontend see two sessions editing the same file. Only after
  // the call, and only one that went through.
  const edits = Array.isArray(prev.edits)
    ? prev.edits.filter((e) => e && typeof e.path === "string" && e.path && Number.isFinite(e.ts)) : [];
  const edited = typeof input.file_path === "string" && input.file_path ? input.file_path
    : typeof input.notebook_path === "string" ? input.notebook_path : "";
  if (settled && !failure && EDIT_TOOLS.has(p.tool_name) && path.isAbsolute(edited)) {
    const where = sliceSafe(edited, 1024);
    out.edits = [...edits.filter((e) => e.path !== where), { path: where, ts }].slice(-20);
  } else if (edits.length) {
    out.edits = edits.slice(-20);
  }
  // What the agent last said, for done rows. Only "stop" carries it — every other
  // event omits the field (out is built fresh, not {...prev}), so the next prompt
  // naturally clears the previous turn's recap and a working session never shows
  // a stale result.
  // The state to return to once compaction ends. A second PreCompact before that
  // end keeps the first one's record, or it would remember "Compacting…".
  if (event === "elicit") {
    // A second elicitation before the first is answered keeps the first record.
    out.resume = prev.state === "question" && prev.resume && typeof prev.resume === "object"
      ? prev.resume : { state: prev.state || "thinking", label: prev.label || "" };
  }
  if (event === "compact") {
    const r = prev.resume && typeof prev.resume === "object" && prev.label === COMPACTING
      ? prev.resume
      : { state: prev.state || "idle", label: prev.label || "",
          ...(typeof prev.recap === "string" ? { recap: prev.recap } : {}) };
    out.resume = r;
  }
  if (event === "stop") {
    const recap = (typeof p.last_assistant_message === "string"
                   ? cleanRecapText(p.last_assistant_message) : "")
                  || recapFromTranscript(p.transcript_path);
    if (recap) out.recap = recap;
    // A turn can end with work still going on in the background — a shell left
    // running, a subagent, a monitor — that will wake the session again. Claude
    // Code lists it on Stop so "done" can say it is not quite.
    const bg = Array.isArray(p.background_tasks)
      ? p.background_tasks.filter((t) => t && typeof t === "object" && typeof t.type === "string") : [];
    if (bg.length) {
      out.background = bg.slice(0, 5).map((t) => ({
        type: oneLine(t.type).slice(0, 20),
        what: oneLine(String(t.description || t.command || t.agent_type || t.name || "")).slice(0, 60),
      }));
    }
    const crons = Array.isArray(p.session_crons) ? p.session_crons.length : 0;
    if (crons) out.wakeups = Math.min(crons, 99);
  }
  write(statePath, out);
}

// The subagents a row still lists: well-formed, and heard from recently enough.
function liveRuns(prev, now) {
  return Array.isArray(prev.subagentRuns)
    ? prev.subagentRuns.filter((r) => r && typeof r.id === "string"
        && now - (Number(r.ts) || 0) < (r.open === true || r.busy === true ? OPEN_RUN_TTL : RUN_TTL))
    : [];
}

// Atomic: a temp file renamed over the row, so no reader ever sees half of one.
function write(statePath, out) {
  try {
    fs.mkdirSync(stateDir, { recursive: true });
    const tmp = statePath + "." + process.pid + ".tmp";
    fs.writeFileSync(tmp, JSON.stringify(out, paired));
    fs.renameSync(tmp, statePath);
  } catch (e) { warn("state write " + statePath, e); }
  process.exit(0);
}

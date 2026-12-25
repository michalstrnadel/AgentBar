#!/usr/bin/env node
// AgentBar bridge for Gemini CLI hooks. Maps Gemini's hook events (read from the
// stdin payload's hook_event_name) to a per-session state file in
// ~/.agentbar/state.d/. Observe-only: writes state, emits nothing, exits fast.
const fs = require("fs"), os = require("os"), path = require("path"), cp = require("child_process");

const AGENT = "gemini";
const STOPPED = "Stopped by the user in AgentBar. Do not retry this or work around it; wait until the user resumes.";
const STOPPED_ONE = "The user stopped this session in AgentBar. Do not retry this or work around it; end your turn and wait until the user writes to you.";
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

// Gemini event name -> AgentBar state. Exactly the events HookInstaller registers.
const STATE = {
  SessionStart: "idle", SessionEnd: "end",
  BeforeTool: "tool", AfterTool: "thinking",
  BeforeAgent: "thinking", AfterAgent: "done",
};

const safeId = (s) => String(s || "").replace(/[^A-Za-z0-9_.-]/g, "").slice(0, 64) || "unknown";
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
// file hides the session from every frontend until the next clean write.
const sliceSafe = (s, n) => {
  const cut = s.slice(0, n);
  const last = cut.charCodeAt(cut.length - 1);
  return last >= 0xd800 && last <= 0xdbff ? cut.slice(0, -1) : cut;
};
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
const writeAtomic = (f, o) => { const t = f + "." + process.pid + ".tmp"; fs.writeFileSync(t, JSON.stringify(o, paired)); fs.renameSync(t, f); };

// One diagnostic per process, never more: this bridge fires on every event, so an
// unconditional log would flood the host agent's stderr. Self-swallowing and
// stderr-only — it can neither throw nor delay the exit.
let warned = false;
const warn = (what, err) => {
  if (warned) return;
  warned = true;
  try { console.error("[agentbar] " + what + " failed: " + ((err && err.message) || err)); } catch {}
};

let input = "", done = false;
process.stdin.on("data", (d) => (input += d));
process.stdin.on("end", run);
process.stdin.on("error", run);
setTimeout(run, 1000);

function run() {
  if (done) return; done = true;
  let j = {}; try { j = JSON.parse(input); } catch {}
  // Fixture capture (capture.js): nothing unless `agentbar fixtures record` is running.
  try { require(path.join(__dirname, "..", "capture.js")).capture(AGENT, j.hook_event_name || "", input); } catch {}
  const event = j.hook_event_name || "";
  const state = STATE[event];
  if (!state) return process.exit(0);

  // AgentBar's stop (docs/protocol.md, "paused"): BeforeTool may veto, and does.
  if (event === "BeforeTool" && fs.existsSync(path.join(stateRoot(), "paused"))) {
    try { fs.writeSync(1, JSON.stringify({ decision: "deny", reason: STOPPED })); } catch {}
    return process.exit(0);
  }

  const id = j.session_id || j.sessionId || "";
  const cwd = j.cwd || "";
  const statePath = path.join(stateDir, safeId(id) + ".json");

  try { fs.mkdirSync(stateDir, { recursive: true }); } catch (e) { warn("mkdir " + stateDir, e); }
  if (state === "end") {
    try { fs.rmSync(statePath, { force: true }); } catch (e) { warn("state remove " + statePath, e); }
    try { fs.rmSync(path.join(stateRoot(), "stops.d", safeId(id) + ".json"), { force: true }); } catch {}
    return process.exit(0);
  }
  const appUp = state === "idle" ? running() : true;
  if (state === "idle" && !appUp) {
    // Only files whose agent process is gone: other agents' sessions outlive an
    // AgentBar restart, and wiping the folder made live work disappear.
    try {
      let cleared = 0;
      for (const f of fs.readdirSync(stateDir)) {
        // Rows only: another hook's `x.json.<pid>.tmp` is a write in flight, and
        // deleting it costs that hook its rename. A row naming no pid is not ours
        // to judge either — the app ages those out after a day (protocol.md).
        if (!f.endsWith(".json")) continue;
        const p = path.join(stateDir, f);
        let owner = 0;
        try { owner = Number(JSON.parse(fs.readFileSync(p, "utf8")).pid) || 0; } catch {}
        if (owner <= 0) continue;
        try { process.kill(owner, 0); continue; } catch (e) {
          if (e.code === "EPERM") continue; // exists, just not ours to signal
        }
        fs.rmSync(p, { force: true });
        cleared++;
      }
      // Leave a trail: "my sessions vanished" must be explainable after the fact.
      if (cleared)
        console.error("[agentbar] AgentBar not running: cleared " + cleared +
                      " dead state file(s) from " + stateDir);
    } catch (e) { warn("stale state cleanup", e); }
  }

  let prev = {}; try { prev = JSON.parse(fs.readFileSync(statePath, "utf8")); } catch {}

  // Only this session was stopped (docs/protocol.md, "stops.d"): the turn ends here, and
  // the stop holds until the person writes to it, which is when a BeforeAgent comes.
  const halt = path.join(stateRoot(), "stops.d", safeId(id) + ".json");
  if (event === "BeforeAgent") { try { fs.unlinkSync(halt); } catch {} }
  const halted = event !== "BeforeAgent" && fs.existsSync(halt);
  if (halted && (event === "BeforeTool" || event === "AfterTool")) {
    try {
      fs.writeSync(1, JSON.stringify({ continue: false, stopReason: "Stopped from AgentBar",
        ...(event === "BeforeTool" ? { decision: "deny", reason: STOPPED_ONE } : {}) }));
      if (prev.agent) writeAtomic(statePath, { ...prev, state: "idle", label: "Stopped", ts: Math.floor(Date.now() / 1000) });
    } catch (e) { warn("stop", e); }
    return process.exit(0);
  }

  // Tripwires (Scripts/hooks/tripwire.js): refuse, ask or stop; never allow.
  // AfterTool may withhold a result, so a canary in one is kept from the model.
  if (event === "BeforeTool" || event === "AfterTool") {
    try {
      const wires = require(path.join(__dirname, "..", "tripwire.js"));
      const where = cwd || prev.cwd || "";
      const input = j.tool_input && typeof j.tool_input === "object" ? j.tool_input : {};
      if (event === "BeforeTool") {
        const shell = typeof input.command === "string" && /shell|command|bash/i.test(j.tool_name || "") ? input.command : "";
        const v = wires.pre({ session: safeId(id), agent: AGENT, cwd: where, tool: j.tool_name, input, shell });
        if (v) {
          fs.writeSync(1, JSON.stringify({ decision: v.action, reason: v.reason }));
          if (v.action === "deny") return process.exit(0);
        }
      } else {
        const hit = wires.post({ session: safeId(id), agent: AGENT, output: j.tool_response });
        if (hit) fs.writeSync(1, JSON.stringify({ decision: "deny", reason: hit.reason }));
      }
    } catch (e) { warn("tripwire", e); }
  }

  // Rewind (Scripts/hooks/snapshot.js): a point when a turn begins, and the tape
  // plus a bounded point before a shell command that changes files in place.
  // A missing or broken engine means no snapshot, never a failed hook.
  if (event === "BeforeAgent" || event === "BeforeTool") {
    try {
      const snap = require(path.join(__dirname, "..", "snapshot.js"));
      const where = cwd || prev.cwd || "";
      const command = j.tool_input && typeof j.tool_input.command === "string" ? j.tool_input.command : "";
      if (event === "BeforeAgent") snap.onPrompt({ cwd: where, session: safeId(id), agent: AGENT });
      else if (command && snap.isShellTool(j.tool_name)) snap.onShell({ cwd: where, session: safeId(id), agent: AGENT, command });
    } catch (e) { warn("rewind snapshot", e); }
  }

  const ts = Math.floor(Date.now() / 1000);
  const oneLine = (s) => sliceSafe(String(s).replace(/\s+/g, " ").trim(), 120);
  try {
    writeAtomic(statePath, {
      // A turn that ends because it was stopped is not one that finished.
      ...prev, agent: AGENT, state: halted && state === "done" ? "idle" : state,
      label: j.tool_name ? String(j.tool_name) : (state !== "done" ? "" : halted ? "Stopped" : "Done"),
      // An event without cwd must not erase the project an earlier one knew.
      project: (cwd || prev.cwd) ? path.basename(cwd || prev.cwd) : (prev.project || ""),
      cwd: cwd || prev.cwd || "", sessionId: id,
      entrypoint: "cli", term_program: process.env.TERM_PROGRAM || "",
      // The shell running Gemini's command string execs the single command, so ppid
      // is the gemini process itself, not a dead intermediate sh (verified on macOS).
      pid: process.ppid, started: state !== "idle" ? true : (prev.started || false),
      started_at: prev.started_at || ts, // set once; elapsed depends on it never moving
      ...(typeof j.prompt === "string" && j.prompt.trim() ? { prompt: oneLine(j.prompt) } : {}),
      stops: true, // this hook reads `stops.d`
      ts,
    });
  } catch (e) { warn("state write " + statePath, e); }
  // Launch ONLY when nothing is running: with two copies on disk LaunchServices
  // may resolve the bundle ID to the OTHER copy and start a second instance —
  // which then terminates the one already running (see lifecycle.js).
  if (state === "idle" && process.platform === "darwin" && !appUp)
    cp.spawn("open", launchArgs(), { stdio: "ignore", detached: true }).unref();
  process.exit(0);
}

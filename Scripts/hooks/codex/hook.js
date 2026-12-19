#!/usr/bin/env node
// Codex CLI -> the shared claude/ hook scripts.
//
// Codex speaks Claude's hook dialect: the same event names, the same snake_case
// stdin payload, the same `hookSpecificOutput` envelope. So the scripts in
// ../claude serve it unchanged, the way they already serve Qwen Code and Copilot
// CLI. What Codex does NOT have is a way to set environment variables on a hook
// — its handler carries `command`, `timeout`, `async`, `statusMessage` and
// nothing else — and two variables are what tell those scripts who is asking.
//
// Hence this shim. It sets them and loads the real script **in this same
// process**, rather than spawning one, because `process.ppid` is the liveness
// handle the whole protocol prunes sessions by: a wrapper that spawned a child
// would make the child's parent this shim, which exits immediately, and every
// Codex row would vanish on the next refresh. Codex execs the command directly
// with no shell in between, so `process.ppid` here is the codex process itself.
//
// Wired as:  "<node>" "<hooks>/codex/hook.js" <script.js> [verb]
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { PassThrough } = require("stream");

const ROLLOUT_TAIL_BYTES = 512 * 1024;
const ROLLOUT_HEAD_BYTES = 64 * 1024;

const isAutoReviewer = (v) => v === "guardian_subagent" || v === "auto_review";

function reviewerFromLines(lines) {
  for (let i = lines.length - 1; i >= 0; i--) {
    const s = lines[i].trim();
    if (!s || !s.includes("approvals_reviewer")) continue;
    let o;
    try { o = JSON.parse(s); } catch { continue; }
    if (o.type === "turn_context" && o.payload && typeof o.payload.approvals_reviewer === "string") {
      return o.payload.approvals_reviewer;
    }
    if (o.type === "event_msg" && o.payload && o.payload.type === "thread_settings_applied"
        && o.payload.thread_settings && typeof o.payload.thread_settings.approvals_reviewer === "string") {
      return o.payload.thread_settings.approvals_reviewer;
    }
  }
  return null;
}

function readSlice(fd, offset, len) {
  const buf = Buffer.alloc(len);
  const n = fs.readSync(fd, buf, 0, len, offset);
  return buf.subarray(0, n).toString("utf8");
}

function reviewerFromRollout(transcriptPath) {
  if (!transcriptPath || typeof transcriptPath !== "string") return null;
  let fd;
  try {
    const stat = fs.statSync(transcriptPath);
    if (!stat.isFile() || stat.size === 0) return null;
    fd = fs.openSync(transcriptPath, "r");
    const tailLen = Math.min(stat.size, ROLLOUT_TAIL_BYTES);
    const tailOffset = stat.size - tailLen;
    const tailLines = readSlice(fd, tailOffset, tailLen).split("\n");
    if (tailOffset > 0) tailLines.shift();
    const fromTail = reviewerFromLines(tailLines);
    if (fromTail) return fromTail;
    if (tailOffset > 0) {
      const headLen = Math.min(tailOffset, ROLLOUT_HEAD_BYTES);
      const headLines = readSlice(fd, 0, headLen).split("\n");
      if (headLen < stat.size) headLines.pop();
      return reviewerFromLines(headLines);
    }
  } catch {} finally {
    if (fd !== undefined) { try { fs.closeSync(fd); } catch {} }
  }
  return null;
}

function reviewerFromConfig() {
  const codexHome = process.env.CODEX_HOME || path.join(os.homedir(), ".codex");
  const configPath = path.join(codexHome, "config.toml");
  try {
    const raw = fs.readFileSync(configPath, "utf8");
    for (const rawLine of raw.split(/\r?\n/)) {
      const line = rawLine.replace(/#.*$/, "").trim();
      if (!line) continue;
      if (line.startsWith("[")) break; // top-level keys only
      const m = line.match(/^approvals_reviewer\s*=\s*["']([^"']+)["']$/);
      if (m) return m[1];
    }
  } catch {}
  return null;
}

process.env.AGENTBAR_AGENT = "codex";
// Codex's own notify bridge has named these rows `codex-<thread-id>` since the
// integration existed, and `Weight.codex` finds the session's rollout by
// stripping that prefix back off. Agreeing with it is what keeps one session one
// row, and what keeps the token count from quietly disappearing.
process.env.AGENTBAR_ID_PREFIX = "codex-";

const [script, ...rest] = process.argv.slice(2);
if (!script || script.includes("/") || script.includes("\\") || !script.endsWith(".js")) {
  // A hook that cannot tell what to run must do nothing at all: for
  // PermissionRequest, silence is what falls through to Codex's own prompt.
  process.exit(0);
}

const target = path.join(__dirname, "..", "claude", script);
// The scripts read their verb from argv[2], the way their host passes it.
process.argv = [process.argv[0], target, ...rest];

function loadTarget() {
  try {
    require(target);
  } catch (e) {
    try { process.stderr.write("[agentbar] codex hook " + script + ": " + e.message + "\n"); } catch {}
    process.exit(0);
  }
}

if (script !== "permission.js") {
  loadTarget();
} else {
  // Codex fires PermissionRequest hooks before its own automated reviewer
  // (guardian_subagent / auto_review). Read the effective reviewer from the
  // session rollout's latest turn_context (falling back to config.toml) so
  // --profile and -c overrides are honoured, and yield silently when auto
  // review is active.
  const chunks = [];
  let finished = false;
  const finish = () => {
    if (finished) return;
    finished = true;
    clearTimeout(timer);
    const buf = Buffer.concat(chunks);
    let transcriptPath = "";
    try {
      const payload = JSON.parse(buf.toString("utf8"));
      transcriptPath = payload.transcript_path || payload.transcriptPath || "";
    } catch {}
    const reviewer = reviewerFromRollout(transcriptPath) || reviewerFromConfig();
    if (isAutoReviewer(reviewer)) process.exit(0);
    const replay = new PassThrough();
    replay.end(buf);
    Object.defineProperty(process, "stdin", { value: replay, configurable: true });
    loadTarget();
  };
  process.stdin.on("data", (d) => chunks.push(Buffer.isBuffer(d) ? d : Buffer.from(d)));
  process.stdin.on("end", finish);
  process.stdin.on("error", finish);
  const timer = setTimeout(finish, 1000);
}

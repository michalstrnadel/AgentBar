#!/usr/bin/env node
// Rewind's engine: snapshots of a project's work tree, the tape of shell commands
// run in it, and the restore. One implementation for every caller — the hooks call
// `onPrompt` / `onShell`, the CLI and the app call the verbs at the bottom
// (`node snapshot.js <verb> --json`), so what the island shows and what
// `agentbar rewind` does cannot drift apart.
//
// Where it keeps things (docs/protocol.md, "Rewind"):
//   <root>/snapshots/<repo-id>.git    a shadow git repository; GIT_WORK_TREE is the
//                                     project. Points are commits on refs/heads/timeline.
//   <root>/snapshots/<repo-id>.tape   JSONL, one line per shell command seen, redacted.
//   <root>/snapshots/<repo-id>.json   {top, lastPoint, lastTs, lastReason}, for the app.
//
// The rules it keeps:
//   - The project's own .git is never written. The one call into it is
//     `git rev-parse --show-toplevel`, read-only, with every GIT_* variable removed.
//   - A hook never waits on it except before a risky shell command, and then for at
//     most the budget it is given (CLAUDE.md rule 4). Over budget, the snapshot is
//     abandoned and the tape says the command ran unprotected.
//   - Restore only ever writes inside the work tree, follows no symlink out of it,
//     and snapshots the present first, so every rewind can itself be rewound.
"use strict";
const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const cp = require("child_process");
const { BRAND, stateRoot } = require("./brand.js");

const ROOT = stateRoot();
const SNAP_DIR = path.join(ROOT, "snapshots");
const OFF_FILE = path.join(ROOT, "rewind-off");
const DEFAULT_BUDGET_MS = 300;
const STALE_LOCK_MS = 60 * 1000;
const RETENTION_DAYS = 14;
const CAP_BYTES = 2 * 1024 * 1024 * 1024;

// Heavy, regenerable trees. The project's own .gitignore files apply as well,
// because they live in the work tree; these are for projects that forgot.
const EXCLUDES = [
  "node_modules/", ".venv/", "venv/", "__pycache__/", "target/", ".build/",
  "DerivedData/", ".next/", ".nuxt/", ".turbo/", ".gradle/", "Pods/", ".cache/",
  ".DS_Store", "*.pyc",
];

// ---------------------------------------------------------------- git plumbing

// The environment every shadow-repo call runs in. Every inherited GIT_* goes: an
// agent's shell may export GIT_DIR or GIT_INDEX_FILE for its own work, and with
// either still set a snapshot would write into the project's repository.
function cleanEnv(extra = {}) {
  const env = {};
  for (const [k, v] of Object.entries(process.env)) if (!k.startsWith("GIT_")) env[k] = v;
  env.LC_ALL = "C";
  env.GIT_TERMINAL_PROMPT = "0";
  env.GIT_AUTHOR_NAME = env.GIT_COMMITTER_NAME = BRAND.name;
  env.GIT_AUTHOR_EMAIL = env.GIT_COMMITTER_EMAIL = "rewind@localhost";
  return Object.assign(env, extra);
}

function git(args, { env, cwd, deadline, input } = {}) {
  const timeout = deadline ? Math.max(1, deadline - Date.now()) : 120000;
  const r = cp.spawnSync("git", [
    "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
    "-c", "core.quotepath=off", "-c", "advice.addEmbeddedRepo=false",
    "-c", "core.autocrlf=false", "-c", "core.safecrlf=false", ...args,
  ], { env, cwd, input, timeout, killSignal: "SIGKILL", maxBuffer: 256 * 1024 * 1024, encoding: "utf8" });
  const timedOut = !!(r.error && r.error.code === "ETIMEDOUT");
  return { ok: r.status === 0 && !r.error, out: r.stdout || "", err: r.stderr || "", timedOut };
}

// ---------------------------------------------------------------- repositories

const repoId = (top) => crypto.createHash("sha256").update(top).digest("hex").slice(0, 16);

// The project a cwd belongs to, or null. Only a git work tree counts, and never the
// home directory or / themselves: a shadow of a home is a disk-filler, not a net.
function repoFor(cwd, deadline) {
  if (!cwd || !path.isAbsolute(cwd)) return null;
  let real;
  try { real = fs.realpathSync(cwd); } catch { return null; }
  if (real === ROOT || real.startsWith(ROOT + path.sep)) return null;
  const r = git(["-C", real, "rev-parse", "--show-toplevel"], { env: cleanEnv(), deadline });
  if (!r.ok) return null;
  let top = r.out.trim();
  try { top = fs.realpathSync(top); } catch { return null; }
  if (!top || top === "/" || top === fs.realpathSync(os.homedir())) return null;
  const id = repoId(top);
  return {
    top, id,
    shadow: path.join(SNAP_DIR, id + ".git"),
    tape: path.join(SNAP_DIR, id + ".tape"),
    meta: path.join(SNAP_DIR, id + ".json"),
  };
}

// A repo from its id, for callers that have no cwd (the app's report, --purge).
function repoById(id) {
  if (!/^[0-9a-f]{16}$/.test(id || "")) return null;
  const meta = readJSON(path.join(SNAP_DIR, id + ".json"));
  if (!meta || !meta.top) return null;
  return { top: meta.top, id, shadow: path.join(SNAP_DIR, id + ".git"),
           tape: path.join(SNAP_DIR, id + ".tape"), meta: path.join(SNAP_DIR, id + ".json") };
}

function shadowEnv(repo) {
  return cleanEnv({ GIT_DIR: repo.shadow, GIT_WORK_TREE: repo.top, GIT_LITERAL_PATHSPECS: "1" });
}

function ensureSnapDir() {
  if (fs.existsSync(SNAP_DIR)) return;
  fs.mkdirSync(SNAP_DIR, { recursive: true, mode: 0o700 });
  // Copies of people's code do not belong in their backups twice. Detached: tmutil
  // can take a moment, and nothing waits on it.
  if (process.platform === "darwin") {
    try {
      cp.spawn("/usr/bin/tmutil", ["addexclusion", SNAP_DIR], { detached: true, stdio: "ignore" }).unref();
    } catch {}
  }
}

function ensureShadow(repo, deadline) {
  ensureSnapDir();
  if (fs.existsSync(path.join(repo.shadow, "HEAD"))) return true;
  const env = cleanEnv();
  if (!git(["init", "--bare", "-q", repo.shadow], { env, deadline }).ok) return false;
  const cfg = (k, v) => git(["--git-dir", repo.shadow, "config", k, v], { env, deadline });
  cfg("core.bare", "false");
  cfg("gc.auto", "0");
  cfg("core.logAllRefUpdates", "false");
  fs.mkdirSync(path.join(repo.shadow, "info"), { recursive: true });
  fs.writeFileSync(path.join(repo.shadow, "info", "exclude"), EXCLUDES.join("\n") + "\n");
  writeMeta(repo, {});
  return true;
}

// ---------------------------------------------------------------- small files

function readJSON(p) {
  try { return JSON.parse(fs.readFileSync(p, "utf8")); } catch { return null; }
}

function writeAtomic(p, text, mode = 0o600) {
  const tmp = `${p}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, text, { mode });
  fs.renameSync(tmp, p);
}

function writeMeta(repo, fields) {
  const prev = readJSON(repo.meta) || {};
  try { writeAtomic(repo.meta, JSON.stringify(Object.assign(prev, { top: repo.top }, fields)) + "\n"); } catch {}
}

// One snapshot per repository at a time. A lock left by a process that was killed
// (a timed-out snapshot) is stale after a minute, and so is git's own index.lock.
function lock(repo) {
  const file = path.join(repo.shadow, "agentbar.lock");
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      fs.writeFileSync(file, String(process.pid), { flag: "wx" });
      return () => { try { fs.unlinkSync(file); } catch {} };
    } catch (e) {
      if (e.code !== "EEXIST") return null;
      try {
        if (Date.now() - fs.statSync(file).mtimeMs < STALE_LOCK_MS) return null;
        fs.unlinkSync(file);
        const idx = path.join(repo.shadow, "index.lock");
        if (fs.existsSync(idx)) fs.unlinkSync(idx);
      } catch { return null; }
    }
  }
  return null;
}

// ---------------------------------------------------------------- snapshot

const parseBody = (body) => { try { return JSON.parse(body.trim()); } catch { return {}; } };

// Takes a point of the work tree as it is now. Returns {point, unchanged} or
// {skipped: "not-git" | "busy" | "timeout" | "error"}.
function snapshot({ cwd, repo, session = "", agent = "", reason = "turn", cmd, budgetMs } = {}) {
  const deadline = budgetMs ? Date.now() + budgetMs : 0;
  repo = repo || repoFor(cwd, deadline);
  if (!repo) return { skipped: "not-git" };
  if (!ensureShadow(repo, deadline)) return { skipped: "error" };
  const release = lock(repo);
  if (!release) return { skipped: "busy" };
  const env = shadowEnv(repo);
  try {
    const o = { env, cwd: repo.top, deadline };
    const add = git(["add", "-A", "--ignore-errors", "--", "."], o);
    if (add.timedOut) return abandon(repo);
    const tree = git(["write-tree"], o);
    if (!tree.ok) return tree.timedOut ? abandon(repo) : { skipped: "error", error: tree.err.trim() };
    const treeId = tree.out.trim();
    const head = git(["rev-parse", "-q", "--verify", "refs/heads/timeline^{commit}"], o);
    const headId = head.ok ? head.out.trim() : "";
    if (headId) {
      const headTree = git(["rev-parse", headId + "^{tree}"], o).out.trim();
      if (headTree === treeId) return { point: headId, tree: treeId, unchanged: true, repo: repo.id };
    }
    const ts = Date.now();
    const body = { session, agent, reason, ts };
    if (cmd) body.cmd = redact(cmd);
    const title = [reason, agent || "?", (session || "").slice(0, 8)].filter(Boolean).join(" · ");
    const commit = git(["commit-tree", treeId, ...(headId ? ["-p", headId] : []), "-F", "-"],
      Object.assign({}, o, { input: `${title}\n\n${JSON.stringify(body)}\n` }));
    if (!commit.ok) return commit.timedOut ? abandon(repo) : { skipped: "error", error: commit.err.trim() };
    const point = commit.out.trim();
    const upd = git(["update-ref", "refs/heads/timeline", point, ...(headId ? [headId] : [])], o);
    if (!upd.ok) return upd.timedOut ? abandon(repo) : { skipped: "error", error: upd.err.trim() };
    writeMeta(repo, { lastPoint: point, lastTs: ts, lastReason: reason });
    return { point, tree: treeId, repo: repo.id };
  } finally {
    release();
  }
}

// A killed git may leave its index.lock; this process held our lock, so it is ours.
function abandon(repo) {
  try { fs.unlinkSync(path.join(repo.shadow, "index.lock")); } catch {}
  return { skipped: "timeout" };
}

// ---------------------------------------------------------------- tape

let tapeKey = null;
function key() {
  if (tapeKey) return tapeKey;
  const file = path.join(SNAP_DIR, ".key");
  try { tapeKey = fs.readFileSync(file); } catch {}
  if (!tapeKey || tapeKey.length < 32) {
    ensureSnapDir();
    tapeKey = crypto.randomBytes(32);
    try { fs.writeFileSync(file, tapeKey, { mode: 0o600, flag: "wx" }); }
    catch { try { tapeKey = fs.readFileSync(file); } catch {} }
  }
  return tapeKey;
}

// The same secret always becomes the same marker on this Mac, so two tape lines can
// be seen to use one token without the token itself being kept.
const mark = (s) => `[secret:${crypto.createHmac("sha256", key()).update(s).digest("hex").slice(0, 8)}]`;

const SECRET_PATTERNS = [
  /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/g,
  /\bgh[pousr]_[A-Za-z0-9]{20,}\b/g,
  /\bgithub_pat_[A-Za-z0-9_]{20,}\b/g,
  /\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}\b/g,
  /\bxox[abprs]-[A-Za-z0-9-]{10,}\b/g,
  /\bAIza[0-9A-Za-z_-]{30,}\b/g,
  /\bnpm_[A-Za-z0-9]{30,}\b/g,
  /\b[rs]k_(?:live|test)_[A-Za-z0-9]{16,}\b/g, // Stripe
  /\bglpat-[A-Za-z0-9_-]{20,}\b/g, // GitLab
  /\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b/g,
];

function redact(cmd) {
  let s = String(cmd);
  // The scheme word stays, the credential after it goes — first, so the rule below
  // does not take "Bearer" for the secret and leave the token standing.
  s = s.replace(/(\b(?:Bearer|Basic|Token)\s+)([A-Za-z0-9._~+/=-]{8,})/g, (_, k, v) => k + mark(v));
  // A value after a word that says it is secret.
  s = s.replace(/((?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|auth)[A-Za-z_]*\s*[=:]\s*)(?!(?:Bearer|Basic|Token)\b|\[secret:)("[^"]*"|'[^']*'|[^\s"'&|;]+)/gi,
    (_, k, v) => k + mark(v));
  s = s.replace(/(--(?:password|token|secret|api-key)[= ])(?!\[secret:)("[^"]*"|'[^']*'|\S+)/gi, (_, k, v) => k + mark(v));
  s = s.replace(/(\/\/[^/\s:@]+:)([^@\s/]+)(@)/g, (_, a, v, b) => a + mark(v) + b);
  // A webhook URL is its own credential: whoever holds it can post. The host and
  // the ids stay readable, the token at the end goes.
  s = s.replace(/(https?:\/\/hooks\.slack\.com\/services\/[A-Za-z0-9]+\/[A-Za-z0-9]+\/)([A-Za-z0-9]+)/g, (_, a, v) => a + mark(v));
  s = s.replace(/(https?:\/\/(?:[a-z]+\.)?discord(?:app)?\.com\/api\/webhooks\/\d+\/)([A-Za-z0-9_-]+)/g, (_, a, v) => a + mark(v));
  for (const re of SECRET_PATTERNS) s = s.replace(re, (m) => mark(m));
  // Long opaque strings, except plain hex (commit and object ids are not secrets).
  s = s.replace(/[A-Za-z0-9+/_=-]{40,}/g, (m) => (/^[0-9a-f]+$/i.test(m) || m.startsWith("[secret:") ? m : mark(m)));
  return s;
}

function appendTape(repo, entry) {
  try {
    ensureSnapDir();
    fs.appendFileSync(repo.tape, JSON.stringify(entry) + "\n", { mode: 0o600 });
  } catch {}
}

function readTape(repo, since = 0) {
  let text = "";
  try { text = fs.readFileSync(repo.tape, "utf8"); } catch { return []; }
  const out = [];
  for (const line of text.split("\n")) {
    if (!line) continue;
    try { const e = JSON.parse(line); if (e.ts >= since) out.push(e); } catch {}
  }
  return out;
}

// ---------------------------------------------------------------- command tables

// Split a shell line into simple commands, each as words with its hat removed
// (assignments, sudo, env, time, nohup, command, exec, xargs and their flags).
function commands(line) {
  const out = [];
  for (const seg of String(line).split(/\r?\n|;|&&|\|\||\||&/)) {
    const words = seg.trim().match(/"[^"]*"|'[^']*'|\S+/g) || [];
    let i = 0;
    const hat = new Set(["sudo", "env", "time", "nohup", "command", "exec", "xargs", "doas", "caffeinate", "nice"]);
    while (i < words.length && (/^[A-Za-z_][A-Za-z0-9_]*=/.test(words[i]) || hat.has(words[i]) ||
           (i > 0 && hat.has(words[i - 1]) && words[i].startsWith("-")))) i++;
    if (i < words.length) {
      const w = words.slice(i).map((x) => x.replace(/^["']|["']$/g, ""));
      w[0] = path.basename(w[0]);
      out.push(w);
    }
  }
  return out;
}

const GIT_RISKY = new Set(["reset", "checkout", "clean", "restore", "stash", "switch", "rebase", "merge",
  "pull", "cherry-pick", "revert", "am", "apply", "rm", "mv", "filter-branch", "filter-repo", "worktree"]);
const PKG = new Set(["npm", "pnpm", "yarn", "bun", "pip", "pip3", "uv", "poetry", "cargo", "composer", "gem", "bundle", "go"]);
const PKG_VERBS = new Set(["install", "i", "ci", "add", "remove", "rm", "uninstall", "un", "update", "up",
  "upgrade", "sync", "lock", "get", "tidy", "dedupe", "prune"]);

// Does this command line change files in place? The table only grows; anything it
// does not know is left to the turn's snapshot.
// Deleting tools a package runner fetches and runs (`npx rimraf dist`).
const RUNNER_RISKY = new Set(["rimraf", "del-cli", "trash", "trash-cli", "shx"]);

function isRisky(line) {
  const text = String(line);
  // An output redirect that replaces a file (not 2>, not >>, not >&, not /dev/null).
  const redir = /(^|[^0-9&>])>\|?\s*([^\s|&;>]+)/g;
  let m;
  while ((m = redir.exec(text))) if (!/^(\/dev\/|&)/.test(m[2])) return true;
  for (const w of commands(text)) {
    const [head, ...rest] = w;
    switch (head) {
      case "rm": case "rmdir": case "mv": case "cp": case "shred": case "truncate": case "dd":
      case "unlink": case "ln": case "rsync": case "patch": case "unzip": case "install":
      case "trash": case "rimraf":
        return true;
      // A package runner is a hat for the deleting tools it fetches: npx rimraf dist
      // deletes like rm does, npx eslint . does not.
      case "npx": case "pnpx": case "bunx":
        if (RUNNER_RISKY.has(rest.find((a) => !a.startsWith("-")))) return true; break;
      case "pnpm": case "yarn": case "bun": case "npm":
        if (["dlx", "exec", "x"].includes(rest.find((a) => !a.startsWith("-")))) {
          const tool = rest.filter((a) => !a.startsWith("-"))[1];
          if (RUNNER_RISKY.has(tool)) return true;
        }
        if (PKG.has(head) && PKG_VERBS.has(rest.find((a) => !a.startsWith("-")))) return true;
        break;
      case "tar": if (rest.some((a) => /^-?[a-zA-Z]*x/.test(a) || a === "--extract")) return true; break;
      case "tee": if (!rest.some((a) => a === "-a" || a === "--append")) return true; break;
      case "sed": if (rest.some((a) => /^-[a-zA-Z]*i/.test(a) || a.startsWith("--in-place"))) return true; break;
      case "perl": case "ruby": if (rest.some((a) => /^-[a-zA-Z]*i/.test(a))) return true; break;
      case "find": if (rest.some((a) => a === "-delete" || a === "-exec" || a === "-execdir")) return true; break;
      case "git": { const sub = rest.find((a) => !a.startsWith("-")); if (GIT_RISKY.has(sub)) return true; break; }
      default:
        if (PKG.has(head) && PKG_VERBS.has(rest.find((a) => !a.startsWith("-")))) return true;
    }
  }
  return false;
}

// Commands whose effect lives outside the work tree, so no restore can take it back.
const EXTERNAL = [
  [/^git$/, (r) => ["push", "send-email"].includes(r.find((a) => !a.startsWith("-"))), "Pushed to a remote: revert or force-push there by hand."],
  [/^(curl|wget|http|https|xh)$/, null, "Talked to a server: check what it changed there."],
  [/^(ssh|scp|sftp)$/, null, "Ran on or copied to another machine."],
  [/^rsync$/, (r) => r.some((a) => /^[^/]*:/.test(a)), "Synced to another machine."],
  [/^(psql|mysql|mariadb|mongo|mongosh|redis-cli|sqlcmd|cqlsh)$/, null, "Changed a database: restore it from its own backup."],
  [/^(gh|glab)$/, null, "Acted on GitHub/GitLab (issues, PRs, releases)."],
  [/^docker$/, (r) => ["push", "rm", "rmi", "volume", "system"].includes(r.find((a) => !a.startsWith("-"))), "Changed Docker images, containers or a registry."],
  [/^(kubectl|helm|terraform|pulumi|tofu)$/, null, "Changed infrastructure."],
  [/^(aws|gcloud|az|fly|flyctl|vercel|netlify|heroku|wrangler|firebase|supabase)$/, null, "Changed a cloud account."],
  [/^(npm|pnpm|yarn|cargo|twine|gem)$/, (r) => r.includes("publish") || r.includes("upload") || r.includes("-g") || r.includes("--global"), "Published a package or installed globally."],
  [/^brew$/, (r) => ["install", "uninstall", "upgrade", "remove"].includes(r[0]), "Changed Homebrew packages."],
];

function external(line) {
  const hits = [];
  for (const w of commands(line)) {
    const [head, ...rest] = w;
    for (const [re, test, hint] of EXTERNAL) {
      if (re.test(head) && (!test || test(rest))) { hits.push(hint); break; }
    }
  }
  return hits;
}

// ---------------------------------------------------------------- hook entry points

const isOff = () => fs.existsSync(OFF_FILE);
const SHELL_TOOLS = new Set(["bash", "run_shell_command", "shell", "exec_command", "local_shell", "terminal"]);
const isShellTool = (name) => SHELL_TOOLS.has(String(name || "").toLowerCase());

// Turn start: a snapshot in a detached child, so the hook exits at once.
function onPrompt({ cwd, session, agent }) {
  if (isOff() || !cwd) return;
  try {
    const job = JSON.stringify({ cwd, session, agent, reason: "turn" });
    cp.spawn(process.execPath, [__filename, "run", job], {
      detached: true, stdio: "ignore", env: process.env,
    }).unref();
  } catch {}
}

// A shell command about to run: onto the tape, and if it changes files in place, a
// snapshot first — bounded, because the command waits on it (rule 4's exception).
function onShell({ cwd, session, agent, command, budgetMs = DEFAULT_BUDGET_MS }) {
  if (isOff() || !cwd || !command) return null;
  const deadline = Date.now() + budgetMs;
  const repo = repoFor(cwd, deadline);
  if (!repo) return null;
  const risky = isRisky(command);
  let result = null;
  if (risky) result = snapshot({ repo, session, agent, reason: "pre-shell", cmd: command, budgetMs: Math.max(1, deadline - Date.now()) });
  const entry = { ts: Date.now(), session, agent, cmd: redact(command) };
  if (risky) {
    entry.risky = true;
    entry.protected = !!(result && result.point);
    if (result && result.point) entry.point = result.point;
    else if (result) entry.why = result.skipped;
  }
  appendTape(repo, entry);
  return result;
}

// ---------------------------------------------------------------- reading

function points(repo, { limit = 200, session } = {}) {
  if (!fs.existsSync(path.join(repo.shadow, "HEAD"))) return [];
  const r = git(["log", "refs/heads/timeline", `-n${limit}`, "--format=%x1e%H%x1f%P%x1f%B%x1f", "--shortstat"],
    { env: shadowEnv(repo), cwd: repo.top });
  if (!r.ok) return [];
  const out = [];
  for (const rec of r.out.split("\x1e")) {
    if (!rec.trim()) continue;
    const [id, parent, msg, stat = ""] = rec.split("\x1f");
    const body = parseBody(msg.split("\n\n").slice(1).join("\n\n"));
    if (session && body.session !== session) continue;
    // The first point has no parent: its stat is the whole project, not a change.
    const n = (re) => (parent.trim() ? Number((stat.match(re) || [])[1] || 0) : 0);
    out.push({
      id, parent: parent.trim() || null, ts: body.ts || 0, reason: body.reason || "",
      session: body.session || "", agent: body.agent || "", cmd: body.cmd,
      files: n(/(\d+) files? changed/), added: n(/(\d+) insertions?/), removed: n(/(\d+) deletions?/),
    });
  }
  return out;
}

// The work tree as a tree id, without making a point (the shadow index is updated,
// which is ours to update).
function currentTree(repo) {
  const release = lock(repo);
  if (!release) return null;
  try {
    const o = { env: shadowEnv(repo), cwd: repo.top };
    if (!git(["add", "-A", "--ignore-errors", "--", "."], o).ok) return null;
    const t = git(["write-tree"], o);
    return t.ok ? t.out.trim() : null;
  } finally { release(); }
}

function nameStatus(repo, from, to) {
  const r = git(["diff-tree", "-r", "-z", "--no-renames", "--name-status", from, to],
    { env: shadowEnv(repo), cwd: repo.top });
  if (!r.ok) return null;
  const parts = r.out.split("\0").filter((x, i, a) => !(x === "" && i === a.length - 1));
  const out = [];
  for (let i = 0; i + 1 < parts.length; i += 2) out.push({ status: parts[i], path: parts[i + 1] });
  return out;
}

function numstat(repo, from, to) {
  const r = git(["diff-tree", "-r", "--no-renames", "--numstat", from, to], { env: shadowEnv(repo), cwd: repo.top });
  let added = 0, removed = 0, files = 0;
  if (!r.ok) return null;
  for (const line of r.out.split("\n")) {
    const m = line.match(/^(\d+|-)\t(\d+|-)\t/);
    if (!m) continue;
    files++;
    if (m[1] !== "-") added += Number(m[1]);
    if (m[2] !== "-") removed += Number(m[2]);
  }
  return { files, added, removed };
}

// What a session changed since its latest turn began: the hero row's "+320 −80".
function changes({ cwd, session }) {
  const repo = repoFor(cwd);
  if (!repo) return { protected: false, reason: "not-git" };
  const meta = readJSON(repo.meta) || {};
  const turn = points(repo, { limit: 400 }).find((p) => p.reason === "turn" && (!session || p.session === session));
  const base = { protected: true, repo: repo.id, lastTs: meta.lastTs || 0 };
  if (!turn) return Object.assign(base, { files: 0, added: 0, removed: 0 });
  const now = currentTree(repo);
  if (!now) return Object.assign(base, { busy: true });
  return Object.assign(base, { since: turn.id, sinceTs: turn.ts }, numstat(repo, turn.id, now));
}

// The same diff, file by file: what the Session page lists. Paths come out of git
// with -z, so a name with a tab or a quote in it is not mangled. At most `max`
// files are listed; the totals still count every one.
function fileStat(repo, from, to, max = 300) {
  const names = nameStatus(repo, from, to);
  const r = git(["diff-tree", "-r", "-z", "--no-renames", "--numstat", from, to], { env: shadowEnv(repo), cwd: repo.top });
  if (!names || !r.ok) return null;
  const status = new Map(names.map((n) => [n.path, n.status]));
  const files = [];
  let added = 0, removed = 0, count = 0;
  for (const rec of r.out.split("\0")) {
    const m = rec.match(/^(\d+|-)\t(\d+|-)\t([\s\S]+)$/);
    if (!m) continue;
    count++;
    const a = m[1] === "-" ? 0 : Number(m[1]), d = m[2] === "-" ? 0 : Number(m[2]);
    added += a; removed += d;
    if (files.length < max) files.push({ path: m[3], status: status.get(m[3]) || "M", added: a, removed: d, binary: m[1] === "-" });
  }
  files.sort((x, y) => (y.added + y.removed) - (x.added + x.removed) || (x.path < y.path ? -1 : 1));
  return { from, files, total: { files: count, added, removed } };
}

// One session's side of its project, for the Session page and `agentbar session`:
// what its current turn changed and what changed since its first point, file by
// file; the project's points; and the commands this session ran, from the tape,
// each with what no rewind can take back. Read-only: the shadow index is the only
// thing written, as `changes` writes it.
function sessionDetail({ cwd, session, tapeLimit = 200 }) {
  const repo = repoFor(cwd);
  if (!repo) return { protected: false, reason: "not-git", points: [], tape: [] };
  const all = points(repo, { limit: 400 });
  const mine = all.filter((p) => p.session === session);
  const turn = mine.find((p) => p.reason === "turn");
  const first = mine[mine.length - 1];
  const out = { protected: true, repo: repo.id, top: repo.top, points: all.slice(0, 200) };
  if (first) {
    const now = currentTree(repo);
    if (!now) out.busy = true;
    else {
      if (turn) out.turn = Object.assign({ sinceTs: turn.ts }, fileStat(repo, turn.id, now));
      out.overall = Object.assign({ sinceTs: first.ts }, fileStat(repo, first.id, now));
    }
  }
  out.tape = readTape(repo).filter((e) => !session || e.session === session).slice(-tapeLimit)
    .map((e) => Object.assign({}, e, { external: external(e.cmd || "") }));
  return out;
}

// ---------------------------------------------------------------- restore

function busySessions(top) {
  const out = [];
  const dir = path.join(ROOT, "state.d");
  let names = [];
  try { names = fs.readdirSync(dir); } catch { return out; }
  for (const n of names) {
    if (!n.endsWith(".json")) continue;
    const row = readJSON(path.join(dir, n));
    if (!row || !row.cwd) continue;
    let cwd = row.cwd;
    try { cwd = fs.realpathSync(cwd); } catch {}
    if (cwd !== top && !cwd.startsWith(top + path.sep)) continue;
    if (["thinking", "tool", "working", "compacting"].includes(row.state)) out.push({ id: n.slice(0, -5), agent: row.agent || "" });
  }
  return out;
}

const paused = () => fs.existsSync(path.join(ROOT, "paused"));

// Is it safe to write `rel` under `top`? Inside the tree, no `..`, and every existing
// parent directory resolves inside the tree (a symlinked directory pointing out
// would carry the write out with it).
function safePath(top, rel) {
  if (!rel || path.isAbsolute(rel) || rel.split("/").includes("..") || rel.split("/")[0] === ".git") return false;
  let dir = path.dirname(path.join(top, rel));
  while (dir.length >= top.length) {
    try {
      const real = fs.realpathSync(dir);
      return real === top || real.startsWith(top + path.sep);
    } catch { dir = path.dirname(dir); }
  }
  return false;
}

function rangeCommits(repo, from, to) {
  const r = git(["rev-list", "--reverse", `${from}..${to}`], { env: shadowEnv(repo), cwd: repo.top });
  return r.ok ? r.out.split("\n").filter(Boolean) : [];
}

function changedBy(repo, commit) {
  const r = git(["diff-tree", "--no-commit-id", "-r", "-z", "--name-only", "--root", commit], { env: shadowEnv(repo), cwd: repo.top });
  return r.ok ? r.out.split("\0").filter(Boolean) : [];
}

function sessionOf(repo, commit) {
  const r = git(["log", "-1", "--format=%B", commit], { env: shadowEnv(repo), cwd: repo.top });
  return parseBody(r.out.split("\n\n").slice(1).join("\n\n"));
}

function resolvePoint(repo, ref) {
  const r = git(["rev-parse", "-q", "--verify", `${ref}^{commit}`], { env: shadowEnv(repo), cwd: repo.top });
  if (!r.ok) return null;
  const id = r.out.trim();
  // Only points on our own timeline: a ref the shadow repo happens to resolve but
  // that is not one of ours is not something to restore.
  const anc = git(["merge-base", "--is-ancestor", id, "refs/heads/timeline"], { env: shadowEnv(repo), cwd: repo.top });
  return anc.ok ? id : null;
}

// Restore the work tree to point `to`. Options: dryRun, onlySession, force (skip the
// working-session check), via (who asked: "cli" | "app").
function restore({ cwd, repo, to, dryRun = false, onlySession, force = false, via = "cli" }) {
  repo = repo || repoFor(cwd);
  if (!repo) return { ok: false, error: "Not inside a git work tree with rewind points." };
  const target = resolvePoint(repo, to);
  if (!target) return { ok: false, error: `No rewind point "${to}" in this project.` };

  const working = busySessions(repo.top);
  if (!dryRun && working.length && !paused() && !force) {
    return { ok: false, error: "An agent is still working in this project; it would keep writing over the restore. Stop it first (agentbar stop), or pass --force.", working };
  }

  // The undo of the undo, then the diff from the target to that present.
  let before;
  if (dryRun) {
    const tree = currentTree(repo);
    if (!tree) return { ok: false, error: "The project is busy being snapshotted; try again." };
    before = { tree };
  } else {
    const s = snapshot({ repo, reason: "before-rewind", agent: via });
    if (!s.point) return { ok: false, error: `Could not save the present first (${s.skipped || s.error}); nothing was changed.` };
    before = s;
  }
  let changes = nameStatus(repo, target, before.tree || before.point);
  if (!changes) return { ok: false, error: "Could not compare the point with the present." };

  // Sessions whose points sit in the range: rewinding one takes their work too.
  const range = before.point ? rangeCommits(repo, target, before.point) : rangeCommits(repo, target, "refs/heads/timeline");
  const bySession = new Map();
  for (const c of range) {
    const body = sessionOf(repo, c);
    if (!body.session) continue;
    const set = bySession.get(body.session) || { agent: body.agent, paths: new Set() };
    for (const p of changedBy(repo, c)) set.paths.add(p);
    bySession.set(body.session, set);
  }
  const sessions = [...bySession.entries()].map(([id, v]) => ({ id, agent: v.agent, files: v.paths.size }));

  let shared = [];
  if (onlySession) {
    const mine = (bySession.get(onlySession) || { paths: new Set() }).paths;
    const others = new Set();
    for (const [id, v] of bySession) if (id !== onlySession) for (const p of v.paths) others.add(p);
    shared = [...mine].filter((p) => others.has(p));
    changes = changes.filter((c) => mine.has(c.path) && !others.has(c.path));
  }

  const refused = changes.filter((c) => !safePath(repo.top, c.path)).map((c) => c.path);
  const apply = changes.filter((c) => !refused.includes(c.path));

  // What no restore can take back: commands in the range that reached outside.
  const sinceTs = (points(repo, { limit: 2000 }).find((p) => p.id === target) || {}).ts || 0;
  const notUndone = [];
  for (const e of readTape(repo, sinceTs)) {
    for (const hint of external(e.cmd || "")) notUndone.push({ ts: e.ts, agent: e.agent, cmd: e.cmd, hint });
  }

  const result = {
    ok: true, dryRun, repo: repo.id, top: repo.top, to: target, before: before.point || null,
    files: apply.length,
    removed: apply.filter((c) => c.status === "A").map((c) => c.path),
    restored: apply.filter((c) => c.status !== "A").map((c) => c.path),
    refused, shared, sessions, notUndone,
    notCovered: "Files your .gitignore ignores (often .env) and anything outside this project were not snapshotted and are as they are.",
  };
  if (dryRun) return result;

  const env = shadowEnv(repo);
  for (const rel of result.removed) {
    const abs = path.join(repo.top, rel);
    try { fs.rmSync(abs, { force: true }); } catch {}
    // Empty directories the added files leave behind go too, up to the project root.
    let dir = path.dirname(abs);
    while (dir !== repo.top && dir.startsWith(repo.top)) {
      try { fs.rmdirSync(dir); } catch { break; }
      dir = path.dirname(dir);
    }
  }
  if (result.restored.length) {
    const r = git(["checkout", target, "--pathspec-from-file=-", "--pathspec-file-nul"],
      { env, cwd: repo.top, input: result.restored.join("\0") + "\0" });
    if (!r.ok) return Object.assign(result, { ok: false, error: "Restoring files failed: " + r.err.trim() + ` — your work as it was is point ${before.point.slice(0, 8)}.` });
  }
  writeEvent({ kind: "rewind", via, repo: repo.id, top: repo.top, to: target, before: before.point,
               files: result.files, sessions: sessions.map((s) => s.id), external: notUndone.length });
  return result;
}

// A fact for the app to seal into the ledger (hooks and the CLI hold no key).
function writeEvent(fact) {
  try {
    const dir = path.join(ROOT, "events.d");
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const ts = Date.now();
    writeAtomic(path.join(dir, `${ts}-${process.pid}.json`), JSON.stringify(Object.assign({ ts }, fact)) + "\n");
  } catch {}
}

// ---------------------------------------------------------------- housekeeping

function dirSize(p) {
  let total = 0;
  const walk = (d) => {
    let ents = [];
    try { ents = fs.readdirSync(d, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      const f = path.join(d, e.name);
      if (e.isDirectory()) walk(f);
      else { try { total += fs.statSync(f).size; } catch {} }
    }
  };
  walk(p);
  return total;
}

// Drop points older than the retention, and the oldest beyond the size cap. The
// kept chain is re-rooted (its ids change; the ledger keeps the old ones as history).
function prune(repo, { days = RETENTION_DAYS, capBytes = CAP_BYTES } = {}) {
  const all = points(repo, { limit: 100000 }).reverse(); // oldest first
  if (!all.length) return { kept: 0, dropped: 0 };
  const cutoff = Date.now() - days * 86400000;
  let keepFrom = all.findIndex((p) => p.ts >= cutoff);
  if (keepFrom < 0) keepFrom = all.length - 1; // keep at least the newest
  if (dirSize(repo.shadow) > capBytes) keepFrom = Math.max(keepFrom, Math.floor(all.length / 2));
  if (keepFrom === 0) return { kept: all.length, dropped: 0 };
  const release = lock(repo);
  if (!release) return { busy: true };
  try {
    const env = shadowEnv(repo);
    const o = { env, cwd: repo.top };
    let parent = "";
    for (const p of all.slice(keepFrom)) {
      const msg = git(["log", "-1", "--format=%B", p.id], o).out;
      const tree = git(["rev-parse", p.id + "^{tree}"], o).out.trim();
      const c = git(["commit-tree", tree, ...(parent ? ["-p", parent] : []), "-F", "-"], Object.assign({}, o, { input: msg }));
      if (!c.ok) return { error: c.err.trim() };
      parent = c.out.trim();
    }
    git(["update-ref", "refs/heads/timeline", parent], o);
    git(["reflog", "expire", "--expire=now", "--all"], o);
    git(["gc", "--prune=now", "--quiet"], o);
    writeMeta(repo, { lastPoint: parent });
    const tape = readTape(repo, all[keepFrom].ts);
    try { writeAtomic(repo.tape, tape.map((e) => JSON.stringify(e)).join("\n") + (tape.length ? "\n" : "")); } catch {}
    return { kept: all.length - keepFrom, dropped: keepFrom };
  } finally { release(); }
}

function repos() {
  let names = [];
  try { names = fs.readdirSync(SNAP_DIR); } catch { return []; }
  return names.filter((n) => n.endsWith(".json")).map((n) => repoById(n.slice(0, -5))).filter(Boolean);
}

function purge(repo) {
  for (const p of [repo.shadow, repo.tape, repo.meta]) {
    try { fs.rmSync(p, { recursive: true, force: true }); } catch {}
  }
}

module.exports = {
  BRAND, ROOT, SNAP_DIR, OFF_FILE, DEFAULT_BUDGET_MS,
  repoFor, repoById, repos, snapshot, onPrompt, onShell, isShellTool, isRisky, external,
  redact, readTape, points, changes, sessionDetail, restore, prune, purge, commands,
};

// ---------------------------------------------------------------- process entry

// `node snapshot.js run <job>` is the detached turn snapshot. The other verbs are
// for the app, which shells out here so it shares this engine with the CLI.
if (require.main === module) {
  const [verb, arg, ...rest] = process.argv.slice(2);
  const say = (o) => process.stdout.write(JSON.stringify(o) + "\n");
  try {
    if (verb === "run") {
      const job = JSON.parse(arg || "{}");
      snapshot(job);
    } else if (verb === "changes") {
      say(changes({ cwd: arg, session: rest[0] }));
    } else if (verb === "session") {
      say(sessionDetail({ cwd: arg, session: rest[0] || "" }));
    } else if (verb === "points") {
      const repo = repoFor(arg);
      say(repo ? { repo: repo.id, top: repo.top, points: points(repo, { limit: 200 }) } : { points: [] });
    } else if (verb === "restore") {
      const opts = JSON.parse(rest[0] || "{}");
      say(restore(Object.assign({ cwd: arg, to: opts.to }, opts)));
    } else if (verb === "prune") {
      say(repos().map((r) => Object.assign({ repo: r.id }, prune(r))));
    } else {
      process.stderr.write("usage: snapshot.js run <job> | changes <cwd> [session] | session <cwd> <session> | points <cwd> | restore <cwd> <json> | prune\n");
      process.exit(2);
    }
  } catch (e) {
    say({ ok: false, error: String(e && e.message || e) });
    process.exit(1);
  }
}

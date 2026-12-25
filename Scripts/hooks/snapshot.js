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
//   <root>/snapshots/<repo-id>.json   {top, lastPoint, lastTs, lastReason, common, ...},
//                                     for the app and for the cleaning (`clean`).
//   <root>/snapshots/.clean.json      what the last cleaning did and what is left.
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
const DAY_MS = 86400000;

// How long points are kept, and what every project's store may take together.
const RETENTION_DAYS = 14;
// A folder that is gone and was made to go: a linked worktree whose repository is
// still here (its commits are in that repository; only what was never committed is
// lost), or a system temporary folder. Three days outlast a weekend.
const SHORT_RETENTION_DAYS = 3;
const LIMIT_BYTES = 10 * 1024 * 1024 * 1024;

// Heavy, regenerable trees. The project's own .gitignore files apply as well,
// because they live in the work tree; these are for projects that forgot.
const EXCLUDES = [
  "node_modules/", ".venv/", "venv/", "__pycache__/", "target/", ".build/",
  "DerivedData/", ".next/", ".nuxt/", ".turbo/", ".gradle/", "Pods/", ".cache/",
  ".DS_Store", "*.pyc",
];

// The bytes as they are on disk, whatever the project's .gitattributes say: no line
// endings changed, no filter run. With Git LFS switched on for the whole Mac, a plain
// `git add` put a pointer in the store and the file itself in `<store>/lfs`, where no
// pruning reached it and where a restore needed git-lfs on the PATH.
// Points taken this way say `raw` in their body; older ones are read back with the
// filters they were written with (`restore`).
const RAW_ATTRIBUTES = "* -text !eol -filter -ident !working-tree-encoding\n";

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

function git(args, { env, cwd, deadline, input, timeoutMs = 120000, encoding = "utf8" } = {}) {
  const timeout = deadline ? Math.max(1, deadline - Date.now()) : timeoutMs;
  const r = cp.spawnSync("git", [
    "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
    "-c", "core.quotepath=off", "-c", "advice.addEmbeddedRepo=false",
    "-c", "core.autocrlf=false", "-c", "core.safecrlf=false", ...args,
  ], { env, cwd, input, timeout, killSignal: "SIGKILL", maxBuffer: 256 * 1024 * 1024, encoding });
  const timedOut = !!(r.error && r.error.code === "ETIMEDOUT");
  return { ok: r.status === 0 && !r.error, out: r.stdout || "", err: r.stderr || "", timedOut };
}

// ---------------------------------------------------------------- repositories

const repoId = (top) => crypto.createHash("sha256").update(top).digest("hex").slice(0, 16);

function storeFor(top, id) {
  return { top, id, shadow: path.join(SNAP_DIR, id + ".git"),
           tape: path.join(SNAP_DIR, id + ".tape"), meta: path.join(SNAP_DIR, id + ".json") };
}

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
  return storeFor(top, repoId(top));
}

// A repo from its id, for callers that have no cwd (the app's report, --purge).
function repoById(id) {
  if (!/^[0-9a-f]{16}$/.test(id || "")) return null;
  const meta = readJSON(path.join(SNAP_DIR, id + ".json"));
  if (!meta || !meta.top) return null;
  return storeFor(meta.top, id);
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
  if (!git(["init", "--bare", "-q", "--template=", repo.shadow], { env, deadline }).ok) return false;
  const cfg = (k, v) => git(["--git-dir", repo.shadow, "config", k, v], { env, deadline });
  cfg("core.bare", "false");
  cfg("gc.auto", "0");
  cfg("core.logAllRefUpdates", "false");
  fs.mkdirSync(path.join(repo.shadow, "info"), { recursive: true });
  fs.writeFileSync(path.join(repo.shadow, "info", "exclude"), EXCLUDES.join("\n") + "\n");
  fs.writeFileSync(attributes(repo), RAW_ATTRIBUTES);
  writeMeta(repo, {});
  return true;
}

const attributes = (repo) => path.join(repo.shadow, "info", "attributes");
const isRaw = (repo) => fs.existsSync(attributes(repo));

// A store from before raw points. Its index holds what the filters made of the files
// and would go on doing so for every file that does not change, so it is built anew,
// unless the project has no attributes and the filters never had a say. That reads
// the whole project, so only the detached turn snapshot does it, under its lock.
function makeRaw(repo) {
  const names = git(["ls-files", "-z"], { env: shadowEnv(repo), cwd: repo.shadow });
  if (!names.ok || names.out.split("\0").some((n) => path.basename(n) === ".gitattributes")) {
    try { fs.unlinkSync(path.join(repo.shadow, "index")); } catch {}
  }
  fs.mkdirSync(path.dirname(attributes(repo)), { recursive: true });
  fs.writeFileSync(attributes(repo), RAW_ATTRIBUTES);
}

// What the cleaning has to know about a folder that may be gone by then: the git
// directory it shares with its other worktrees, whether it is one of them, and the
// disk it is on when that is not the home's. File reads only, no git.
function origin(top) {
  const out = {};
  try {
    const dot = path.join(top, ".git");
    let dir = dot;
    if (!fs.statSync(dot).isDirectory()) {
      dir = path.resolve(top, fs.readFileSync(dot, "utf8").replace(/^gitdir:/, "").trim());
      try {
        dir = path.resolve(dir, fs.readFileSync(path.join(dir, "commondir"), "utf8").trim());
        out.linked = true;
      } catch {} // a submodule: a repository of its own
    }
    out.common = fs.realpathSync(dir);
  } catch {}
  try {
    const dev = fs.statSync(top).dev;
    if (dev !== fs.statSync(os.homedir()).dev && dev !== fs.statSync("/").dev) {
      let at = top;
      while (fs.statSync(path.dirname(at)).dev === dev) at = path.dirname(at);
      out.mount = at;
    }
  } catch {}
  return out;
}

// The first point of a worktree is a whole copy of a project that another store of
// the same repository mostly has. Its object files are hard-linked, the way
// `git clone --local` does it: git never changes an object file, only adds and
// removes, so each store stays whole on its own whatever happens to the others or
// to the repository. `git add` still writes every object that is missing, so a
// half-finished linking costs space, never a point.
function linkFromSibling(repo) {
  const { common } = origin(repo.top);
  if (!common) return;
  let best = null, bestTs = 0;
  for (const r of repos()) {
    if (r.id === repo.id) continue;
    const m = readJSON(r.meta) || {};
    if ((m.common || path.join(r.top, ".git")) === common && m.lastTs > bestTs) { best = r; bestTs = m.lastTs; }
  }
  if (!best) return;
  const from = path.join(best.shadow, "objects"), to = path.join(repo.shadow, "objects");
  for (const dir of fs.readdirSync(from)) {
    if (!/^([0-9a-f]{2}|pack)$/.test(dir)) continue;
    let names = [];
    try { names = fs.readdirSync(path.join(from, dir)).filter((n) => !n.startsWith("tmp_") && !n.startsWith(".")); } catch { continue; }
    // git finds a pack by its .idx, so that comes last.
    names.sort((a, b) => a.endsWith(".idx") - b.endsWith(".idx"));
    fs.mkdirSync(path.join(to, dir), { recursive: true });
    for (const n of names) {
      if (n.endsWith(".idx") && !fs.existsSync(path.join(to, dir, n.slice(0, -4) + ".pack"))) continue;
      try { fs.linkSync(path.join(from, dir, n), path.join(to, dir, n)); } catch {}
    }
  }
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

const isAlive = (pid) => {
  if (!(pid > 0)) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === "EPERM"; }
};

// One snapshot per repository at a time. A lock left by a process that was killed
// (a timed-out snapshot) is stale after a minute, and so is git's own index.lock.
// While its process lives it holds for ten: a big project's first point takes a while.
function lock(repo) {
  const file = path.join(repo.shadow, "agentbar.lock");
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      fs.writeFileSync(file, String(process.pid), { flag: "wx" });
      return () => { try { fs.unlinkSync(file); } catch {} };
    } catch (e) {
      if (e.code !== "EEXIST") return null;
      try {
        const age = Date.now() - fs.statSync(file).mtimeMs;
        if (age < STALE_LOCK_MS || (age < 10 * STALE_LOCK_MS && isAlive(Number(fs.readFileSync(file, "utf8"))))) return null;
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
    // Nothing waits on the detached snapshot, so what takes longer is done there.
    if (!deadline && !isRaw(repo)) makeRaw(repo);
    if (!deadline && !fs.existsSync(path.join(repo.shadow, "index"))) { try { linkFromSibling(repo); } catch {} }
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
    if (isRaw(repo)) body.raw = true;
    const title = [reason, agent || "?", (session || "").slice(0, 8)].filter(Boolean).join(" · ");
    const commit = git(["commit-tree", treeId, ...(headId ? ["-p", headId] : []), "-F", "-"],
      Object.assign({}, o, { input: `${title}\n\n${JSON.stringify(body)}\n` }));
    if (!commit.ok) return commit.timedOut ? abandon(repo) : { skipped: "error", error: commit.err.trim() };
    const point = commit.out.trim();
    const upd = git(["update-ref", "refs/heads/timeline", point, ...(headId ? [headId] : [])], o);
    if (!upd.ok) return upd.timedOut ? abandon(repo) : { skipped: "error", error: upd.err.trim() };
    writeMeta(repo, Object.assign({ lastPoint: point, lastTs: ts, lastReason: reason }, origin(repo.top)));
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
  // A file that only moved is one file and no lines, here and in `fileStat`. A restore
  // goes by `nameStatus`, where it is two.
  const r = git(["diff-tree", "-r", "-M", "--numstat", from, to], { env: shadowEnv(repo), cwd: repo.top });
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
// files are listed; the totals still count every one. A moved file says where it `was`.
function fileStat(repo, from, to, max = 300) {
  const names = nameStatus(repo, from, to);
  const r = git(["diff-tree", "-r", "-z", "-M", "--numstat", from, to], { env: shadowEnv(repo), cwd: repo.top });
  if (!names || !r.ok) return null;
  const status = new Map(names.map((n) => [n.path, n.status]));
  const files = [];
  let added = 0, removed = 0, count = 0;
  const parts = r.out.split("\0");
  for (let i = 0; i < parts.length; i++) {
    const m = parts[i].match(/^(\d+|-)\t(\d+|-)\t([\s\S]*)$/);
    if (!m) continue;
    // With -z a moved file has no name here: the old and the new one follow.
    const was = m[3] === "" ? parts[++i] : undefined, name = m[3] === "" ? parts[++i] : m[3];
    count++;
    const a = m[1] === "-" ? 0 : Number(m[1]), d = m[2] === "-" ? 0 : Number(m[2]);
    added += a; removed += d;
    if (files.length < max) files.push({ path: name, status: was ? "R" : status.get(name) || "M", added: a, removed: d, binary: m[1] === "-", ...(was ? { was } : {}) });
  }
  files.sort((x, y) => (y.added + y.removed) - (x.added + x.removed) || (x.path < y.path ? -1 : 1));
  return { from, files, total: { files: count, added, removed } };
}

// The lines of one file, or, without a file, the list: for the paired iPhone and the
// Session page, which ask when somebody opens it. `from` is the session's newest turn
// point, or its oldest point with `whole`. Read-only like `changes`. A file is one of the
// changed ones or nothing: a path is never looked up on the disk.
const MOST_LINES = 1500, MOST_BYTES = 200 * 1024;
function diff({ cwd, session, whole = false, file }) {
  const repo = repoFor(cwd);
  if (!repo) return { protected: false, reason: "not-git" };
  const mine = session ? points(repo, { limit: 400, session }) : [];
  const from = whole ? mine[mine.length - 1] : mine.find((p) => p.reason === "turn");
  const base = { protected: true };
  if (!from) return base;
  const now = currentTree(repo);
  if (!now) return Object.assign(base, { busy: true });
  base.sinceTs = from.ts;
  if (!file) return Object.assign(base, fileStat(repo, from.id, now));
  const one = ((fileStat(repo, from.id, now, Infinity) || {}).files || []).find((f) => f.path === file);
  if (!one) return Object.assign(base, { gone: true });
  Object.assign(base, { file: one });
  if (one.binary) return base;
  if (one.added + one.removed > MOST_LINES) return Object.assign(base, { long: true });
  const o = { env: shadowEnv(repo), cwd: repo.top };
  const names = [one.was, one.path].filter(Boolean);
  // A private key anywhere in the file, also outside the lines that changed.
  const holds = (tree, name) => /-----BEGIN [A-Z ]*PRIVATE KEY-----/.test(git(["cat-file", "blob", `${tree}:${name}`], o).out);
  if (holds(from.id, one.was || one.path) || holds(now, one.path)) base.key = true;
  const r = git(["diff-tree", "-r", "-p", "-M", "--no-color", "--no-ext-diff", "--no-textconv", "-U3", from.id, now, "--", ...names], o);
  if (!r.ok) return Object.assign(base, { gone: true });
  if (Buffer.byteLength(r.out) > MOST_BYTES) return Object.assign(base, { long: true });
  return Object.assign(base, { hunks: hunks(r.out) });
}

// A patch of one file as hunks: where each begins on both sides, and its lines with their
// sign in front. Counted off the header, so a line that looks like a header stays a line.
function hunks(patch) {
  const out = [];
  let left = 0, right = 0;
  for (const line of patch.split("\n")) {
    if (left <= 0 && right <= 0) {
      const m = line.match(/^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/);
      if (!m) continue;
      left = m[2] === undefined ? 1 : Number(m[2]);
      right = m[4] === undefined ? 1 : Number(m[4]);
      out.push({ was: Number(m[1]), line: Number(m[3]), lines: [] });
      continue;
    }
    if (line[0] === "\\") continue; // "\ No newline at end of file"
    if (line[0] !== "+") left--;
    if (line[0] !== "-") right--;
    out[out.length - 1].lines.push(line.replace(/\r$/, ""));
  }
  return out;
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

function sha256File(p) {
  const h = crypto.createHash("sha256"), buf = Buffer.alloc(1 << 20);
  const fd = fs.openSync(p, "r");
  try { for (let n; (n = fs.readSync(fd, buf, 0, buf.length, null)) > 0;) h.update(buf.subarray(0, n)); }
  finally { fs.closeSync(fd); }
  return h.digest("hex");
}

// The Git LFS pointers among `paths` in a point from before raw points:
// path -> {exec, sha, file}, `file` being the store's own copy of the bytes.
function lfsPointers(repo, point, paths) {
  const o = { env: shadowEnv(repo), cwd: repo.top }, wanted = new Set(paths), found = new Map();
  const small = [];
  for (const line of git(["ls-tree", "-r", "-z", "-l", point], o).out.split("\0")) {
    const m = line.match(/^(\d+) blob ([0-9a-f]+) +(\d+)\t([\s\S]+)$/);
    if (m && Number(m[3]) < 1024 && wanted.has(m[4])) small.push({ exec: m[1] === "100755", id: m[2], path: m[4] });
  }
  if (!small.length) return found;
  const all = git(["cat-file", "--batch"], Object.assign({ input: small.map((f) => f.id).join("\n") + "\n", encoding: "latin1" }, o)).out;
  let at = 0;
  for (const f of small) {
    const eol = all.indexOf("\n", at), size = Number(all.slice(at, eol).split(" ")[2]);
    if (eol < 0 || !Number.isFinite(size)) break;
    const text = all.slice(eol + 1, eol + 1 + size);
    at = eol + size + 2;
    const sha = text.startsWith("version https://git-lfs.github.com/spec/") && (text.match(/^oid sha256:([0-9a-f]{64})$/m) || [])[1];
    if (sha) found.set(f.path, { exec: f.exec, sha, file: path.join(repo.shadow, "lfs", "objects", sha.slice(0, 2), sha.slice(2, 4), sha) });
  }
  return found;
}

// Write `paths` of `point` into the work tree. A point from before raw points needs
// the filters it was written with: for that one checkout, under the lock, the raw
// attributes step aside, with an index of its own so the store's stays raw. LFS files
// come straight from the store's copy, without git-lfs.
function writeFiles(repo, point, paths, raw, lfs) {
  const o = { env: shadowEnv(repo), cwd: repo.top };
  const plain = paths.filter((p) => !lfs.has(p));
  const checkout = (extra) => (!plain.length ? { ok: true } :
    git([...extra, "checkout", point, "--pathspec-from-file=-", "--pathspec-file-nul"],
      Object.assign({}, o, { input: plain.join("\0") + "\0" })));
  if (raw) return checkout([]);
  const release = lock(repo);
  if (!release) return { ok: false, err: "the project is being snapshotted; try again" };
  const aside = attributes(repo) + ".aside", index = path.join(repo.shadow, "index.old");
  const wasRaw = isRaw(repo);
  let r;
  try {
    if (wasRaw) fs.renameSync(attributes(repo), aside);
    o.env = Object.assign({}, o.env, { GIT_INDEX_FILE: index });
    r = checkout(["-c", "filter.lfs.process=", "-c", "filter.lfs.smudge=cat", "-c", "filter.lfs.required=false"]);
  } finally {
    if (wasRaw) fs.renameSync(aside, attributes(repo));
    try { fs.unlinkSync(index); } catch {}
    release();
  }
  if (!r.ok) return r;
  try {
    for (const p of paths) {
      const f = lfs.get(p), abs = path.join(repo.top, p);
      if (!f) continue;
      fs.mkdirSync(path.dirname(abs), { recursive: true });
      fs.rmSync(abs, { force: true });
      fs.copyFileSync(f.file, abs);
      fs.chmodSync(abs, f.exec ? 0o755 : 0o644);
    }
  } catch (e) { return { ok: false, err: String(e.message || e) }; }
  return r;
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

  // A point from before raw points holds a pointer where the present holds the file:
  // only the files whose bytes differ are a change.
  const raw = sessionOf(repo, target).raw === true;
  const lfs = raw ? new Map() : lfsPointers(repo, target, changes.map((c) => c.path));
  changes = changes.filter((c) => {
    const f = lfs.get(c.path), abs = path.join(repo.top, c.path);
    if (!f) return true;
    try { return !fs.lstatSync(abs).isFile() || sha256File(abs) !== f.sha; } catch { return true; }
  });

  const refused = changes.filter((c) => !safePath(repo.top, c.path)
    || (lfs.has(c.path) && !fs.existsSync(lfs.get(c.path).file))).map((c) => c.path);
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
    const r = writeFiles(repo, target, result.restored, raw, lfs);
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

// Deleting a store: out of the way in one step, so a hook that comes at that moment
// starts a new one instead of writing into half of the old one; then the files.
function purge(repo) {
  const gone = path.join(SNAP_DIR, `.gone-${repo.id}-${process.pid}-${Date.now()}`);
  try { fs.renameSync(repo.shadow, gone); } catch {}
  for (const p of [gone, repo.tape, repo.meta]) {
    try { fs.rmSync(p, { recursive: true, force: true }); } catch {}
  }
}

// What a store takes on disk. A file shared by hard links counts once in all the
// stores together, its share in each.
function storeBytes(repo) {
  let total = 0;
  const walk = (d) => {
    let ents = [];
    try { ents = fs.readdirSync(d, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      const f = path.join(d, e.name);
      if (e.isDirectory()) walk(f);
      else { try { const s = fs.lstatSync(f); total += s.blocks * 512 / s.nlink; } catch {} }
    }
  };
  walk(repo.shadow);
  try { total += fs.lstatSync(repo.tape).blocks * 512; } catch {}
  return total;
}

// Every point, oldest first. Asked of the store alone: the project may be gone.
function chain(repo) {
  const r = git(["log", "refs/heads/timeline", "--format=%x1e%H%x1f%B"], { env: cleanEnv({ GIT_DIR: repo.shadow }), cwd: repo.shadow });
  if (!r.ok) return [];
  return r.out.split("\x1e").filter((x) => x.trim()).map((rec) => {
    const [id, msg] = rec.split("\x1f");
    const body = parseBody(msg.split("\n\n").slice(1).join("\n\n"));
    return { id, ts: body.ts || 0, session: body.session || "", raw: body.raw === true };
  }).reverse();
}

// "here", "gone", or "away": on a disk that is not mounted, or not ours to look at.
// Only a plain "no such file" on a mounted disk is gone.
function whereabouts(top, meta) {
  try { fs.lstatSync(top); return "here"; } catch (e) { if (e.code !== "ENOENT" && e.code !== "ENOTDIR") return "away"; }
  const disk = meta.mount || (top.match(/^(\/Volumes\/[^/]+|\/mnt\/[^/]+|\/(?:run\/)?media\/[^/]+\/[^/]+)\//) || [])[1];
  if (!disk) return "gone";
  try { return fs.lstatSync(disk).dev !== fs.lstatSync(path.dirname(disk)).dev ? "gone" : "away"; } catch { return "away"; }
}

const TEMP_ROOTS = ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders", "/private/var/folders"];

// Was this folder made to go? See SHORT_RETENTION_DAYS. Stores from before `common`
// was written down are known by where agents put their worktrees.
function isPassing(top, meta, tempRoots) {
  if (tempRoots.some((t) => top.startsWith(t + path.sep))) return true;
  const main = meta.common ? (meta.linked ? meta.common : null)
    : (top.match(/^(.+?)\/(?:\.claude\/worktrees|\.worktrees)\/[^/]+$/) || [])[1];
  if (!main) return false;
  return fs.existsSync(path.join(main, meta.common ? "HEAD" : ".git"));
}

// The sessions running now: their ids and folders. A state.d that cannot be read is
// an error, not "nobody", so the cleaning stops there.
function liveSessions() {
  const dir = path.join(ROOT, "state.d"), ids = new Set(), cwds = [];
  let names = [];
  try { names = fs.readdirSync(dir); } catch (e) { if (e.code !== "ENOENT") throw e; }
  for (const n of names) {
    if (!n.endsWith(".json")) continue;
    const row = readJSON(path.join(dir, n)) || {};
    if (row.pid && !isAlive(Number(row.pid))) continue;
    ids.add(n.slice(0, -5));
    if (row.sessionId) ids.add(String(row.sessionId));
    if (row.cwd) cwds.push(String(row.cwd));
  }
  return { ids, inside: (top) => cwds.some((c) => c === top || c.startsWith(top + path.sep)) };
}

// Forget the points before `from`. The timeline is cut the way a shallow clone is:
// one file names the point history now begins at, so every id stays what it was and
// a snapshot at the same moment is not disturbed. The objects go in `sweep`.
function cut(repo, points, from) {
  const release = lock(repo);
  if (!release) return false;
  const file = path.join(repo.shadow, "shallow");
  let before = null;
  try { before = fs.readFileSync(file, "utf8"); } catch {}
  try {
    writeAtomic(file, points[from].id + "\n");
    // An index a `gc` made of the whole history; git does without it from now on.
    fs.rmSync(path.join(repo.shadow, "objects", "info", "commit-graph"), { force: true });
    const left = chain(repo);
    if (!left.length || left[0].id !== points[from].id) {
      if (before === null) fs.unlinkSync(file); else writeAtomic(file, before);
      return false;
    }
    const tape = readTape(repo, points[from].ts);
    try { writeAtomic(repo.tape, tape.map((e) => JSON.stringify(e)).join("\n") + (tape.length ? "\n" : "")); } catch {}
    return true;
  } catch { return false; } finally { release(); }
}

// Give back what no point needs: the objects of points that were cut, the versions
// only a status line ever looked at, halves left by a snapshot that ran out of time,
// and the LFS copies once the last point that names one is gone. Without the lock, so
// no hook finds the store busy: git keeps whatever was touched within `grace`.
function sweep(repo, points, wasCut, grace) {
  const o = { env: cleanEnv({ GIT_DIR: repo.shadow }), cwd: repo.shadow, timeoutMs: 30 * 60 * 1000 };
  git(["prune", "--expire=" + grace], o);
  if (wasCut) {
    // Only a store an older AgentBar pruned has packs. One that others share is left:
    // packing it anew would take the space a second time.
    const dir = path.join(repo.shadow, "objects", "pack");
    let packs = [];
    try { packs = fs.readdirSync(dir).filter((n) => n.endsWith(".pack")); } catch {}
    if (packs.length && packs.every((n) => { try { return fs.statSync(path.join(dir, n)).nlink === 1; } catch { return false; } })) {
      git(["-c", "pack.threads=1", "gc", "--quiet", "--prune=" + grace], o);
    }
  }
  const lfs = path.join(repo.shadow, "lfs");
  if (points.length && points.every((p) => p.raw) && fs.existsSync(lfs)) {
    const release = lock(repo);
    if (release) try { if (isRaw(repo) && chain(repo).every((p) => p.raw)) fs.rmSync(lfs, { recursive: true, force: true }); } catch {} finally { release(); }
  }
}

// The cleaning, over every project's store. Never called from a hook; the app runs it
// once a day at the lowest priority. It may be killed at any moment: each step leaves
// every store whole, and the next run goes on from there.
//
//  1. A store whose folder is gone goes 14 days after its last point (or after the
//     folder was first missed, when that is later), 3 days after its last point when
//     the folder was made to go.
//  2. Points older than 14 days go.
//  3. While all stores together are over the limit, the oldest go first.
//
// The newest point of a folder that is here, or on a disk that is away, never goes;
// nor does a folder a session is running in. The limit also spares every point a
// running session made. Rule 1 does not in a worktree or a temporary folder: a session
// that runs for days makes and removes many, and would keep them all.
function clean({ via = "app", days = RETENTION_DAYS, shortDays = SHORT_RETENTION_DAYS, limitBytes = LIMIT_BYTES,
                 budgetMs = 20 * 60 * 1000, grace = "1.hour.ago", tempRoots = TEMP_ROOTS } = {}) {
  if (!fs.existsSync(SNAP_DIR)) return { ok: true, done: true, bytes: 0, freed: 0, projects: 0, points: 0 };
  const lockFile = path.join(SNAP_DIR, ".clean.lock"), stateFile = path.join(SNAP_DIR, ".clean.json");
  const holder = Number((() => { try { return fs.readFileSync(lockFile, "utf8"); } catch { return 0; } })());
  if (isAlive(holder)) return { ok: true, busy: true };
  try { fs.unlinkSync(lockFile); } catch {}
  try { fs.writeFileSync(lockFile, String(process.pid), { flag: "wx" }); } catch { return { ok: true, busy: true }; }
  try { os.setPriority(19); } catch {}
  try {
    const now = Date.now(), late = () => Date.now() - now > budgetMs;
    const state = readJSON(stateFile) || {}, missed = {}, swept = {};
    const live = liveSessions();
    const out = { ok: true, done: true, freed: 0, projects: 0, points: 0 };

    // What a purge that was cut short left behind.
    for (const n of fs.readdirSync(SNAP_DIR)) {
      if (n.startsWith(".gone-")) try { fs.rmSync(path.join(SNAP_DIR, n), { recursive: true, force: true }); } catch {}
    }

    let stores = repos().map((repo) => {
      const meta = readJSON(repo.meta) || {}, s = { repo, points: chain(repo), where: whereabouts(repo.top, meta) };
      s.common = meta.common || path.join(repo.top, ".git");
      s.live = s.points.some((p) => live.ids.has(p.session));
      s.last = s.points.length ? s.points[s.points.length - 1].ts : meta.lastTs || 0;
      if (!s.last) { try { s.last = fs.statSync(repo.shadow).mtimeMs; } catch {} }
      if (s.where === "gone") {
        s.passing = isPassing(repo.top, meta, tempRoots);
        s.keepDays = shortDays;
        if (!s.passing) {
          s.keepDays = days;
          missed[repo.id] = (state.missed || {})[repo.id] || now;
          s.last = Math.max(s.last, missed[repo.id]);
        }
        // An abandoned first snapshot: there is no point in it to go back to.
        if (!s.points.length) s.keepDays = Math.min(s.keepDays, 1);
      }
      s.bytes = storeBytes(repo);
      return s;
    });
    const sum = () => stores.reduce((n, s) => n + s.bytes, 0);
    const before = sum();
    const measure = (s) => { for (const x of stores) if (x === s || x.common === s.common) x.bytes = storeBytes(x.repo); };

    const drop = (s, forLimit) => {
      if (s.live && (forLimit || !s.passing)) return;
      // Looked at again: the folder may be back, or a session may have begun there.
      if (liveSessions().inside(s.repo.top) || whereabouts(s.repo.top, readJSON(s.repo.meta) || {}) !== "gone") return;
      purge(s.repo);
      stores = stores.filter((x) => x !== s);
      delete missed[s.repo.id];
      out.projects++; out.points += s.points.length;
      measure(s);
    };
    const trim = (s, cutoff, sparing) => {
      let from = s.points.findIndex((p) => p.ts >= cutoff);
      if (from < 0) from = s.points.length - 1;
      if (sparing) { const l = s.points.findIndex((p) => live.ids.has(p.session)); if (l >= 0) from = Math.min(from, l); }
      if (from <= 0 || !cut(s.repo, s.points, from)) return false;
      s.points = s.points.slice(from);
      out.points += from;
      return true;
    };

    for (const s of stores.slice()) {
      if (late()) { out.done = false; break; }
      if (s.where === "gone" && s.last < now - s.keepDays * DAY_MS) drop(s, false);
    }
    for (const s of stores) {
      const was = (state.swept || {})[s.repo.id] || 0;
      if (was) swept[s.repo.id] = was;
      if (late()) { out.done = false; continue; }
      if (s.where === "gone") continue; // it goes as a whole
      const wasCut = trim(s, now - days * DAY_MS, false);
      if (!wasCut && was > s.last) continue; // nothing new since the last sweep
      sweep(s.repo, s.points, wasCut, grace);
      swept[s.repo.id] = now;
      measure(s);
    }
    // Over the limit: everything past a week, then past three days, then a day, then
    // the rest. In each step folders that are gone go before a project's history does.
    // What a running session holds in folders that are gone goes by itself in days: no
    // project loses its history to make up for that.
    const held = () => stores.reduce((n, s) => n + (s.where === "gone" && s.live ? s.bytes : 0), 0);
    for (const age of [7, 3, 1, 0]) {
      if (sum() <= limitBytes) break;
      const cutoff = now - age * DAY_MS, oldest = (s) => (s.points[0] || s).ts || s.last;
      const order = stores.slice().sort((a, b) => (b.where === "gone") - (a.where === "gone")
        || (a.where === "gone" ? a.last - b.last : oldest(a) - oldest(b)));
      for (const s of order) {
        if (sum() <= limitBytes) break;
        if (late()) { out.done = false; break; }
        if (s.where === "gone") { if (s.last <= cutoff) drop(s, true); }
        else if (sum() - held() > limitBytes && trim(s, cutoff, true)) { sweep(s.repo, s.points, true, grace); measure(s); }
      }
    }

    out.bytes = Math.round(sum());
    out.freed = Math.max(0, Math.round(before - out.bytes));
    writeAtomic(stateFile, JSON.stringify({ ts: now, bytes: out.bytes, limit: limitBytes, missed, swept }) + "\n");
    // Counts only: a ledger row can be shown elsewhere, a path is nobody's business.
    if (out.points || out.projects) writeEvent({ kind: "clean", via, projects: out.projects, points: out.points, bytes: out.freed });
    return out;
  } finally { try { fs.unlinkSync(lockFile); } catch {} }
}

function repos() {
  let names = [];
  try { names = fs.readdirSync(SNAP_DIR); } catch { return []; }
  return names.filter((n) => n.endsWith(".json")).map((n) => repoById(n.slice(0, -5))).filter(Boolean);
}

module.exports = {
  BRAND, ROOT, SNAP_DIR, OFF_FILE, DEFAULT_BUDGET_MS,
  repoFor, repoById, repos, snapshot, onPrompt, onShell, isShellTool, isRisky, external,
  redact, readTape, points, changes, diff, sessionDetail, restore, clean, purge, commands,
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
    } else if (verb === "diff") {
      say(diff({ cwd: arg, session: rest[0] || "", whole: rest[1] === "whole", file: rest[2] }));
    } else if (verb === "points") {
      const repo = repoFor(arg);
      say(repo ? { repo: repo.id, top: repo.top, points: points(repo, { limit: 200 }) } : { points: [] });
    } else if (verb === "restore") {
      const opts = JSON.parse(rest[0] || "{}");
      say(restore(Object.assign({ cwd: arg, to: opts.to }, opts)));
    } else if (verb === "clean") {
      say(clean({ via: arg || "app" }));
    } else {
      process.stderr.write("usage: snapshot.js run <job> | changes <cwd> [session] | session <cwd> <session> | diff <cwd> <session> turn|whole [file] | points <cwd> | restore <cwd> <json> | clean [via]\n");
      process.exit(2);
    }
  } catch (e) {
    say({ ok: false, error: String(e && e.message || e) });
    process.exit(1);
  }
}

#!/bin/bash
# What the cleaning of rewind's backups may delete and, above all, what it must not;
# that a restore after it brings back the same bytes, LFS files included; and that
# worktrees of one repository share what they have in common without depending on each
# other. Made-up repositories in a throwaway directory.
set -uo pipefail
cd "$(dirname "$0")/../.."
TESTROOT="$(mktemp -d)"
TESTROOT="$(cd "$TESTROOT" && pwd -P)"
trap 'rm -rf "$TESTROOT"' EXIT
unset CLAUDE_CONFIG_DIR GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$TESTROOT/home"
export HOME="$TESTROOT/home" AGENTBAR_HOME="$TESTROOT/state" GIT_CONFIG_NOSYSTEM=1
node - "$PWD/Scripts/hooks/snapshot.js" "$PWD/Scripts/cli/agentbar" "$TESTROOT" <<'JS'
const fs = require("fs"), path = require("path"), cp = require("child_process"), crypto = require("crypto");
const [, , engine, cli, root] = process.argv;
const s = require(engine);
const DAY = 86400000, state = process.env.AGENTBAR_HOME;
let pass = 0, fail = 0;
const check = (name, ok) => { console.log((ok ? "ok   " : "FAIL ") + name); ok ? pass++ : fail++; };
const sh = (cwd, ...a) => cp.execFileSync(a[0], a.slice(1), { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
const git = (cwd, ...a) => sh(cwd, "git", "-c", "user.name=t", "-c", "user.email=t@t", ...a);
const inStore = (r, ...a) => cp.execFileSync("git", ["--git-dir", r.shadow, ...a], { stdio: ["ignore", "pipe", "ignore"] });
const write = (p, data) => { fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, data); };
const gone = (p) => fs.rmSync(p, { recursive: true, force: true });
const has = (r) => fs.existsSync(r.shadow);
const stateFile = path.join(state, "snapshots", ".clean.json");
// Everything here lies in a temporary folder; only the test about that says so.
const clean = (o = {}) => s.clean(Object.assign({ tempRoots: [], grace: "now" }, o));
const events = () => { const d = path.join(state, "events.d"); return fs.existsSync(d) ? fs.readdirSync(d).map((n) => JSON.parse(fs.readFileSync(path.join(d, n)))) : []; };
const reset = () => { gone(state); fs.mkdirSync(path.join(state, "state.d"), { recursive: true }); };
const session = (id, cwd, pid) => write(path.join(state, "state.d", id + ".json"), JSON.stringify({ agent: "claude", cwd, pid, state: "idle" }));
let n = 0;
function project(name = "p" + ++n) {
  const top = path.join(root, "w", name);
  write(path.join(top, "a.txt"), "one\n");
  git(top, "init", "-q"); git(top, "add", "-A"); git(top, "commit", "-qm", "init");
  return top;
}
// A point as if taken `ago` days ago: the clock is moved, not the store.
function point(top, ago, o = {}) {
  const real = Date.now; Date.now = () => real() - ago * DAY;
  try { return s.snapshot(Object.assign({ cwd: top, session: "s", agent: "t", reason: "turn" }, o)); } finally { Date.now = real; }
}
const change = (top, text) => write(path.join(top, "a.txt"), text);
const worktree = (main, name) => { const w = path.join(main, ".worktrees", name); git(main, "worktree", "add", "-q", w, "-b", name); return w; };
const makeOld = (dir) => { for (const e of fs.readdirSync(dir, { withFileTypes: true })) { const f = path.join(dir, e.name); if (e.isDirectory()) makeOld(f); else fs.utimesSync(f, 1, 1); } };
const whole = (r) => { try { inStore(r, "fsck", "--connectivity-only"); return true; } catch { return false; } };
const ids = (r) => s.points(r).map((p) => p.id).join();

console.log("== a folder that is gone");
reset();
{
  const top = project(), r = s.repoFor(top);
  point(top, 20); gone(top); clean();
  check("deleted today, last point 20 days ago: kept", has(r));
  const missed = (days) => { const c = JSON.parse(fs.readFileSync(stateFile)); c.missed[r.id] = Date.now() - days * DAY; fs.writeFileSync(stateFile, JSON.stringify(c)); clean(); };
  missed(13);
  check("missed for 13 days: kept", has(r));
  missed(15);
  check("missed for 15 days: gone, tape and all", !has(r) && !fs.existsSync(r.meta));
  const e = events().filter((x) => x.kind === "clean");
  check("written down as a fact", e.length === 1 && e[0].projects === 1 && e[0].points === 1);
  check("the fact names no path", !JSON.stringify(e).includes("/") && !("top" in e[0]));
}
{
  const top = project(), r = s.repoFor(top);
  point(top, 13); gone(top); clean();
  check("an ordinary project, 13 days: kept", has(r));
  git(root, "init", "-q", top);
  check("the folder is back: its file restores", s.restore({ cwd: top, to: s.points(r)[0].id }).ok && fs.readFileSync(path.join(top, "a.txt"), "utf8") === "one\n");
  clean();
  check("back again, nobody misses it", !(r.id in JSON.parse(fs.readFileSync(stateFile)).missed));
}
{
  const main = project(), w1 = worktree(main, "w1"), w2 = worktree(main, "w2"), w3 = worktree(main, "w3");
  const [r1, r2, r3] = [w1, w2, w3].map((w) => s.repoFor(w));
  point(w1, 2); point(w2, 4); point(w3, 4);
  gone(w1); gone(w2); clean();
  check("a removed worktree, 2 days: kept", has(r1));
  check("a removed worktree, 4 days: gone", !has(r2));
  check("a worktree that is still there: kept", has(r3));
  gone(main); clean();
  check("its repository gone as well: kept the full time", has(r3) && has(r1));
}
{
  const main = project(), w = worktree(main, "old"), r = s.repoFor(w);
  point(w, 4);
  const m = JSON.parse(fs.readFileSync(r.meta)); delete m.common; delete m.linked; fs.writeFileSync(r.meta, JSON.stringify(m));
  gone(w); clean();
  check("a store from an older version: a worktree is known by its place", !has(r));
}
{
  const top = project(), r = s.repoFor(top);
  point(top, 4); gone(top);
  clean({ tempRoots: [path.join(root, "w")] });
  check("a temporary folder, 4 days: gone", !has(r));
}
{
  const top = project(), r = s.repoFor(top);
  point(top, 40);
  const m = JSON.parse(fs.readFileSync(r.meta)); gone(top);
  const survives = (o) => { if (has(r)) fs.writeFileSync(r.meta, JSON.stringify(Object.assign({}, m, o))); clean(); clean({ limitBytes: 1 }); return has(r); };
  check("on a disk under /Volumes that is not mounted: kept", survives({ top: "/Volumes/AgentBar Not Mounted/p" }));
  fs.mkdirSync(path.join(root, "mnt"));
  check("on a disk mounted elsewhere that is away: kept", survives({ mount: path.join(root, "mnt") }));
}
{
  const main = project(), w = worktree(main, "busy"), r = s.repoFor(w);
  point(w, 5); gone(w);
  session("x", path.join(w, "sub"), process.pid);
  clean();
  check("a session still sits in the folder: kept", has(r));
}

console.log("== old points of a project that is here");
reset();
{
  const top = project(), r = s.repoFor(top), p = [];
  for (const [i, d] of [30, 20, 10, 5].entries()) { change(top, "v" + i + "\n"); p.push(point(top, d).point); }
  const blob = inStore(r, "rev-parse", p[0] + ":a.txt").toString().trim();
  const kept = () => fs.existsSync(path.join(r.shadow, "objects", blob.slice(0, 2), blob.slice(2)));
  clean({ grace: "1.hour.ago" });
  check("what was just written is not swept", kept());
  const left = s.points(r);
  check("past 14 days gone, the rest kept under the same ids", ids(r) === [p[3], p[2]].join());
  check("the first one left is a whole project, not a change", left[1].parent === null && left[1].files === 0);
  check("a dropped point is no longer offered", !s.restore({ cwd: top, to: p[0] }).ok);
  makeOld(path.join(r.shadow, "objects")); gone(stateFile);
  clean({ grace: "1.hour.ago" });
  check("its objects are given back", !kept());
  check("the store is whole", whole(r));
  change(top, "now\n");
  const out = s.restore({ cwd: top, to: p[2] });
  check("a restore after it", out.ok && fs.readFileSync(path.join(top, "a.txt"), "utf8") === "v2\n");
  s.restore({ cwd: top, to: out.before });
  check("and its undo", fs.readFileSync(path.join(top, "a.txt"), "utf8") === "now\n");
  change(top, "later\n");
  const more = s.points(r).length;
  check("the next point goes on from there", point(top, 0).point && s.points(r).length === more + 1);
}
{
  const top = project(), r = s.repoFor(top), p = point(top, 400).point;
  clean(); clean({ limitBytes: 1 });
  check("the only point of a project that is here: never", ids(r) === p);
}
{
  const top = project(), r = s.repoFor(top);
  for (const [i, d] of [30, 20, 3, 1].entries()) { change(top, "v" + i + "\n"); point(top, d); }
  inStore(r, "gc", "-q");
  const packs = () => fs.readdirSync(path.join(r.shadow, "objects", "pack")).join(), before = packs();
  clean();
  check("a store an older version packed is cleaned too", s.points(r).length === 2 && whole(r) && packs() !== before);
}

console.log("== the limit for everything together");
reset();
{
  const fill = (top, days, o) => days.map((d) => { write(path.join(top, "big"), crypto.randomBytes(400 * 1024)); return point(top, d, o).point; });
  const a = project("la"), b = project("lb"), main = project("lm"), w = worktree(main, "lw"), v = worktree(main, "lv");
  const [ra, rb, rw, rv] = [a, b, w, v].map((t) => s.repoFor(t));
  const pa = fill(a, [9, 6, 0.5]), pb = fill(b, [8, 2, 0.4], { session: "running" });
  fill(w, [2]); gone(w);
  session("running", b, process.pid);
  const all = clean({ limitBytes: 1e9 });
  check("under it nothing goes", all.points === 0 && all.freed === 0 && s.points(ra).length === 3 && has(rw));
  const one = clean({ limitBytes: all.bytes - 200 * 1024 });
  check("a little over: only the oldest goes", ids(ra) === [pa[2], pa[1]].join() && has(rw) && one.bytes < all.bytes);
  clean({ limitBytes: one.bytes - 200 * 1024 });
  check("then the next oldest", ids(ra) === pa[2] && has(rw));
  // v holds 400 kB for the running session: with that aside, w is all that is too much.
  fill(v, [2.5], { session: "running" }); gone(v);
  write(path.join(a, "more"), crypto.randomBytes(400 * 1024)); pa.push(point(a, 0.2).point);
  const held = clean({ limitBytes: 1e9 }).bytes;
  clean({ limitBytes: held - 600 * 1024 });
  check("then a folder that is gone", !has(rw));
  check("no project pays for what a running session holds elsewhere", ids(ra) === [pa[3], pa[2]].join() && has(rv));
  clean({ limitBytes: 1 });
  check("a running session's points stay, all of them", ids(rb) === [pb[2], pb[1], pb[0]].join() && has(rv));
  check("the newest of a project that is here stays", ids(ra) === pa[3]);
  session("running", b, 99999999);
  clean({ limitBytes: 1 });
  check("once its process has ended they count like any other", ids(rb) === pb[2] && !has(rv));
  check("both projects restore", [[a, pa[3]], [b, pb[2]]].every(([t, id]) => { gone(path.join(t, "big")); return s.restore({ cwd: t, to: id }).ok && fs.statSync(path.join(t, "big")).size === 400 * 1024; }));
}

console.log("== worktrees share");
reset();
{
  const main = project("sm"), bytes = crypto.randomBytes(2 << 20);
  write(path.join(main, "big"), bytes); git(main, "add", "-A"); git(main, "commit", "-qm", "big");
  point(main, 1);
  const w1 = worktree(main, "sw1"), w2 = worktree(main, "sw2"), [rm, r1, r2] = [main, w1, w2].map((t) => s.repoFor(t));
  change(w1, "w1\n"); const p = point(w1, 1).point; point(w2, 1);
  const c = clean();
  check("three copies take the room of one", c.bytes < 3 << 20);
  const du = Number(sh(root, "du", "-sk", path.join(state, "snapshots")).split("\t")[0]) * 1024;
  check("and that is what du says", Math.abs(du - c.bytes) < 256 * 1024);
  // The other stores and every object of the repository itself.
  s.purge(rm); s.purge(r2); gone(path.join(main, ".git", "objects")); fs.mkdirSync(path.join(main, ".git", "objects"));
  check("the others deleted, the repository emptied: whole", whole(r1));
  gone(path.join(w1, "big")); change(w1, "x");
  check("and it restores", s.restore({ cwd: w1, to: p }).ok && fs.readFileSync(path.join(w1, "big")).equals(bytes) && fs.readFileSync(path.join(w1, "a.txt"), "utf8") === "w1\n");
}

async function crowd() {
  const main = project("tm");
  for (let i = 0; i < 300; i++) write(path.join(main, "d", "f" + i), i + crypto.randomBytes(20).toString("hex"));
  git(main, "add", "-A"); git(main, "commit", "-qm", "many"); point(main, 0);
  const tops = [1, 2, 3, 4].map((i) => worktree(main, "tw" + i)).concat(main);
  await Promise.all(tops.map((w, i) => {
    write(path.join(w, "own"), "own" + i);
    const k = cp.spawn(process.execPath, [engine, "run", JSON.stringify({ cwd: w, session: "s", agent: "t", reason: "turn" })], { stdio: "ignore" });
    return new Promise((done) => k.on("exit", done));
  }));
  clean();
  check("five hooks at once, then a cleaning: every store whole", tops.every((w) => { const r = s.repoFor(w); return s.points(r).length >= 1 && whole(r); }));
}

function sameBytes() {
  console.log("== the same bytes");
  reset();
  const attrs = "* text=auto\n*.c ident\n*.txt text eol=lf\nu16.txt working-tree-encoding=UTF-16\n*.bin filter=lfs diff=lfs merge=lfs -text\n";
  {
    const files = { "crlf.txt": Buffer.from("a\r\nb\r\n"), "id.c": Buffer.from("/* $Id$ */\n"), "u16.txt": Buffer.from("\ufeffhi\n", "utf16le") };
    const top = project("attr"); write(path.join(top, ".gitattributes"), attrs);
    for (const f in files) write(path.join(top, f), files[f]);
    const p = point(top, 0).point;
    for (const f in files) gone(path.join(top, f));
    check("line endings, ident and encodings come back as they were", s.restore({ cwd: top, to: p }).ok
      && Object.keys(files).every((f) => fs.readFileSync(path.join(top, f)).equals(files[f])));
  }
  try { cp.execFileSync("git", ["lfs", "version"], { stdio: "ignore" }); } catch { console.log("skip LFS: git-lfs is not installed"); return; }
  const filter = (k, v) => sh(root, "git", "config", "--global", "filter.lfs." + k, v);
  filter("clean", "git-lfs clean -- %f"); filter("smudge", "git-lfs smudge -- %f"); filter("process", "git-lfs filter-process"); filter("required", "true");
  const top = project("lfs"), r = s.repoFor(top), lfs = path.join(r.shadow, "lfs");
  const one = crypto.randomBytes(300000), two = crypto.randomBytes(300000), still = crypto.randomBytes(1000);
  const bin = path.join(top, "x.bin"), stay = path.join(top, "still.bin");
  write(path.join(top, ".gitattributes"), attrs); write(stay, still); write(bin, one);
  // A store the way an older version left it: no raw attributes, the filters at work.
  fs.mkdirSync(r.shadow, { recursive: true }); sh(root, "git", "init", "-q", "--bare", r.shadow);
  inStore(r, "config", "core.bare", "false");
  const old = point(top, 5, { budgetMs: 60000 }).point;
  check("an older store kept LFS files beside git", fs.existsSync(path.join(lfs, "objects")));
  write(bin, two);
  const now = point(top, 1).point;
  check("a new point holds the bytes, of files that did not change as well",
    inStore(r, "cat-file", "blob", now + ":x.bin").equals(two) && inStore(r, "cat-file", "blob", now + ":still.bin").equals(still));
  clean();
  check("the copies stay while a point needs them", fs.existsSync(path.join(lfs, "objects")));
  // From here on without git-lfs: the app's PATH may not have it.
  filter("process", "false"); filter("smudge", "false");
  const dry = s.restore({ cwd: top, to: old, dryRun: true });
  check("only the file whose bytes differ is a change", dry.ok && dry.restored.join() === "x.bin");
  check("an older point brings back the file, not a pointer", s.restore({ cwd: top, to: old }).ok && fs.readFileSync(bin).equals(one));
  check("and forward again", s.restore({ cwd: top, to: now }).ok && fs.readFileSync(bin).equals(two) && fs.readFileSync(stay).equals(still));
  clean({ days: 2 });
  check("with the last older point the copies go", !fs.existsSync(lfs) && whole(r));
  gone(bin); gone(stay);
  check("and LFS files still restore", s.restore({ cwd: top, to: now }).ok && fs.readFileSync(bin).equals(two) && fs.readFileSync(stay).equals(still));
}

function oneAtATime() {
  console.log("== one at a time, and cut short");
  reset();
  const top = project(), r = s.repoFor(top); point(top, 20); change(top, "2\n"); point(top, 1);
  const lock = path.join(state, "snapshots", ".clean.lock"), store = path.join(r.shadow, "agentbar.lock");
  fs.writeFileSync(lock, String(process.pid));
  check("a second cleaning steps aside", clean().busy === true && s.points(r).length === 2);
  fs.writeFileSync(lock, "99999999");
  const left = path.join(state, "snapshots", ".gone-0000000000000000-1-1"); write(path.join(left, "x"), "x");
  const none = clean({ budgetMs: -1 });
  check("out of time it says so and drops nothing", none.done === false && s.points(r).length === 2);
  check("a dead one's lock and leftovers are cleared", !fs.existsSync(left) && !fs.existsSync(lock));
  fs.writeFileSync(store, String(process.pid));
  clean();
  check("a store a hook is writing is left alone", s.points(r).length === 2);
  gone(store);
  gone(path.join(state, "state.d")); fs.writeFileSync(path.join(state, "state.d"), "");
  let stopped = false; try { clean(); } catch { stopped = true; }
  check("who is running cannot be read: nothing is touched", stopped && s.points(r).length === 2);
  gone(path.join(state, "state.d")); gone(stateFile);
  const o = JSON.parse(sh(root, process.execPath, engine, "clean"));
  check("the app's verb answers with counts", o.ok && o.done && o.points === 1 && o.bytes > 0);
  check("agentbar rewind --prune", /The backups take/.test(sh(root, process.execPath, cli, "rewind", "--prune")));
  check("the doctor says how much they take", /Backups take \d/.test(cp.spawnSync(process.execPath, [cli, "doctor", "--protection"], { cwd: root, encoding: "utf8" }).stdout));
}

crowd().then(sameBytes).then(oneAtATime).catch((e) => { console.log("FAIL " + (e.stack || e)); fail++; }).then(() => {
  console.log(`---\n${pass} passed, ${fail} failed`);
  process.exitCode = fail ? 1 : 0;
});
JS

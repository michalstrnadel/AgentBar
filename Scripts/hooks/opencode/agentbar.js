// AgentBar bridge for OpenCode. Loaded as an OpenCode plugin
// (~/.config/opencode/plugins/agentbar.js), it maps the event bus to a
// per-session state file in ~/.agentbar/state.d/. Observe-only: writes state,
// decides nothing, and every handler swallows its own errors — a status bridge
// must never take an OpenCode session down with it.
//
// OpenCode 1 calls the exported function; OpenCode 2, whose plugins are another API,
// calls its `setup` (below), which hands the same events to the same handlers. There one
// more thing is possible, and only what the person picked in AgentBar while its prompts
// switch is on: the model, the effort or the compaction of one session (`controls`).
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn, execSync } from "node:child_process";
import { createRequire } from "node:module";

const AGENT = "opencode";
const STOPPED = "Stopped by the user in AgentBar. Do not retry this or work around it; wait until the user resumes.";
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
// The state root (docs/protocol.md, "Where state lives"): AGENTBAR_HOME when it is
// an absolute path, ~/.agentbar otherwise. A relative value is ignored, not refused:
// a hook must never fail its host.
const stateRoot = () => {
  const v = process.env.AGENTBAR_HOME || "";
  return path.isAbsolute(v) ? v.replace(/\/+$/, "") || "/" : path.join(os.homedir(), ".agentbar");
};
const base = stateRoot();
const stateDir = path.join(base, "state.d");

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
const oneLine = (s) => sliceSafe(String(s).replace(/\s+/g, " ").trim(), 120);
const writeAtomic = (file, obj) => {
  const tmp = file + "." + process.pid + ".tmp";
  fs.writeFileSync(tmp, JSON.stringify(obj, paired));
  fs.renameSync(tmp, file);
};
// The macOS app, or the CLI's watch/waybar heartbeat (any platform).
const running = () => {
  if (process.platform === "darwin") {
    try { execSync(`pgrep -x -U ${process.getuid()} AgentBar`, { stdio: "ignore" }); return true; } catch {}
  }
  try {
    const w = JSON.parse(fs.readFileSync(path.join(base, "watcher.json"), "utf8"));
    return Date.now() / 1000 - w.ts < 60;
  } catch { return false; }
};

// Rewind's engine is the installed hooks' copy (this file is copied into OpenCode's
// plugin folder, so it has no sibling to load). Missing or broken: no snapshots,
// never a failed tool call.
const rewind = (() => {
  let engine;
  return () => {
    if (engine === undefined) {
      try { engine = createRequire(import.meta.url)(path.join(base, "hooks", "snapshot.js")); }
      catch { engine = null; }
    }
    return engine;
  };
})();

// The tripwires, from the same installed copy. They refuse, ask or stop; never allow.
const tripwire = (() => {
  let engine;
  return () => {
    if (engine === undefined) {
      try { engine = createRequire(import.meta.url)(path.join(base, "hooks", "tripwire.js")); }
      catch { engine = null; }
    }
    return engine;
  };
})();

// Fixture capture (capture.js), from the same installed copy: nothing unless
// `agentbar fixtures record` is running. Never throws into OpenCode.
const capture = (() => {
  let engine;
  return (event, payload) => {
    if (engine === undefined) {
      try { engine = createRequire(import.meta.url)(path.join(base, "hooks", "capture.js")); }
      catch { engine = null; }
    }
    try { if (engine) engine.capture(AGENT, event, payload, { argv: false }); } catch {}
  };
})();

const bridge = (directory) => {
  const cwd = directory || process.cwd();
  // What a row carries beside its state (`controls`, `control_ack`), by session.
  const extra = new Map();

  // OpenCode has no per-session "the window closed" event, and every session
  // shares the server's pid — so the app's pid-based pruning can only ever drop
  // them all at once. Retire finished rows on our own clock instead: the "Done"
  // line stays readable for a while, then the file goes.
  const RETIRE_MS = 10 * 60 * 1000;
  const retireTimers = new Map();
  const cancelRetire = (id) => {
    const t = retireTimers.get(id);
    if (t) { clearTimeout(t); retireTimers.delete(id); }
  };

  const write = (id, patch) => {
    // Any new activity on a session means it is not finished after all.
    cancelRetire(id);
    try {
      fs.mkdirSync(stateDir, { recursive: true });
      const statePath = path.join(stateDir, safeId(id) + ".json");
      let prev = {};
      try { prev = JSON.parse(fs.readFileSync(statePath, "utf8")); } catch {}
      writeAtomic(statePath, {
        agent: AGENT, project: path.basename(cwd), cwd,
        sessionId: String(id), entrypoint: "cli",
        term_program: process.env.TERM_PROGRAM || "",
        // The plugin runs inside the opencode process, so this pid is the
        // session's own liveness handle.
        pid: process.pid, started: true,
        started_at: prev.started_at || Math.floor(Date.now() / 1000),
        ...(prev.prompt ? { prompt: prev.prompt } : {}),
        ...extra.get(id), ...patch, ts: Math.floor(Date.now() / 1000),
      });
    } catch {}
  };
  const row = (id) => {
    try { return JSON.parse(fs.readFileSync(path.join(stateDir, safeId(id) + ".json"), "utf8")); } catch { return null; }
  };
  // `extra` onto a row as it stands: not news of the session, so neither its state nor
  // its time moves. False when the row is gone.
  const touch = (id) => {
    const prev = row(id);
    if (!prev || prev.pid !== process.pid) return false;
    const { controls, control_ack, ...rest } = prev;
    try { writeAtomic(path.join(stateDir, safeId(id) + ".json"), { ...rest, ...extra.get(id) }); } catch {}
    return true;
  };
  const remove = (id) => {
    cancelRetire(id);
    try { fs.rmSync(path.join(stateDir, safeId(id) + ".json"), { force: true }); } catch {}
  };
  const retireLater = (id) => {
    cancelRetire(id);
    const t = setTimeout(() => { retireTimers.delete(id); remove(id); }, RETIRE_MS);
    // Never hold the OpenCode server open just to tidy a status file.
    if (typeof t.unref === "function") t.unref();
    retireTimers.set(id, t);
  };
  // Session ids appear in different shapes across the event bus.
  const sid = (p) => p?.sessionID || p?.info?.id || p?.info?.sessionID || "";
  // Whatever the error payload chose to call itself; "failed" when it says
  // nothing useful.
  const errorText = (p) => {
    const e = p?.error;
    if (typeof e === "string" && e.trim()) return e;
    return e?.data?.message || e?.message || e?.name || "";
  };

  let launched = false;
  const launchOnce = () => {
    // Latch on the first call either way: the pgrep is a blocking exec inside
    // OpenCode's own event loop, and once is all it's owed.
    if (launched || process.platform !== "darwin") return;
    launched = true;
    if (running()) return;
    try { spawn("open", launchArgs(), { stdio: "ignore", detached: true }).unref(); }
    catch {}
  };
  // Subagent child sessions ride inside their parent's work — a row per child
  // would triple the list every time OpenCode fans out.
  const children = new Set();
  // OpenCode publishes session.error and then, for the same turn, session.idle.
  // Taken at face value the idle overwrites the failure with a green "done"
  // and a celebration cue, so the error claims the turn until real work starts.
  const failed = new Set();

  const hooks = {
    "tool.execute.before": async (input, output) => {
      capture("tool.execute.before", { input, output });
      // AgentBar's stop (docs/protocol.md, "paused"): a throw here refuses the call,
      // for subagents too, with the reason as the tool's error.
      if (fs.existsSync(path.join(base, "paused"))) throw new Error(STOPPED);
      // A repo policy, the loop wire (subagents included): OpenCode has no "ask",
      // so anything not let through is refused, with the reason as the error.
      const wires = tripwire();
      if (wires) {
        const shell = typeof output?.args?.command === "string" && /bash|shell/i.test(input?.tool || "") ? output.args.command : "";
        let v = null;
        try { v = wires.pre({ session: safeId(input?.sessionID || "?"), agent: AGENT, cwd, tool: input?.tool, input: output?.args, shell }); } catch {}
        if (v) throw new Error(v.reason);
      }
      const id = input?.sessionID; if (!id || children.has(id)) return;
      failed.delete(id); // real work: the last turn's failure is history
      // A shell command that changes files in place gets a bounded point first
      // (CLAUDE.md rule 4's exception), and every shell command goes on the tape.
      const command = output?.args?.command;
      if (typeof command === "string" && command) {
        const snap = rewind();
        try { if (snap && snap.isShellTool(input?.tool)) snap.onShell({ cwd, session: safeId(id), agent: AGENT, command }); } catch {}
      }
      write(id, { state: "tool", label: oneLine(input?.tool || "Using tool") });
    },
    "tool.execute.after": async (input, output) => {
      capture("tool.execute.after", { input, output });
      // A canary in the output: trip, and mask it before the model reads it.
      const wires = tripwire();
      if (wires && output && typeof output.output === "string") {
        let hit = null;
        try { hit = wires.post({ session: safeId(input?.sessionID || "?"), agent: AGENT, output: output.output }); } catch {}
        if (hit) {
          for (const c of wires.canaries()) output.output = output.output.split(c.value).join("[decoy]");
          output.output += `\n\n${hit.reason}`;
        }
      }
      const id = input?.sessionID; if (!id || children.has(id)) return;
      write(id, { state: "thinking", label: "Thinking…" });
    },
    event: async ({ event }) => {
      const type = event?.type || "";
      capture(type, { event });
      const p = event?.properties || {};
      const id = sid(p);
      if (id && children.has(id)) return;
      switch (type) {
        case "session.created":
          launchOnce();
          if (id && p?.info?.parentID) { children.add(id); break; }
          if (id) write(id, { state: "idle", label: "", started: false });
          break;
        case "message.updated":
          // A user message opens the turn — the row starts thinking even when
          // no tool ever runs, so text-only turns don't pop up already done.
          if (id && p?.info?.role === "user") {
            failed.delete(id);
            try { const snap = rewind(); if (snap) snap.onPrompt({ cwd, session: safeId(id), agent: AGENT }); } catch {}
            write(id, { state: "thinking", label: "Thinking…" });
          }
          break;
        case "session.updated": {
          // The session title is OpenCode's own one-line name for the task.
          if (!id) break;
          const title = p?.info?.title;
          if (typeof title === "string" && title.trim()) {
            try {
              const statePath = path.join(stateDir, safeId(id) + ".json");
              const prev = JSON.parse(fs.readFileSync(statePath, "utf8"));
              writeAtomic(statePath, { ...prev, prompt: oneLine(title),
                                       ts: Math.floor(Date.now() / 1000) });
            } catch {}
          }
          break;
        }
        case "permission.asked":
          if (id) write(id, { state: "permission",
                              label: oneLine(p?.title || p?.permission?.title || "needs approval") });
          break;
        case "permission.replied":
          if (id) write(id, { state: "thinking", label: "Thinking…" });
          break;
        case "session.idle":
          if (!id) break;
          // The idle that trails a failure is bookkeeping, not a finish.
          if (failed.has(id)) break;
          write(id, { state: "done", label: "" });
          retireLater(id);
          break;
        case "session.error":
          // A failed turn is its own state — reporting it as "done" would put a
          // green tick and a celebration cue on an error.
          if (id) {
            failed.add(id);
            write(id, { state: "error", label: oneLine(errorText(p)) });
            retireLater(id);
          }
          break;
        case "session.deleted":
          if (id) { children.delete(id); failed.delete(id); remove(id); }
          break;
        default:
          break;
      }
    },
  };
  return { hooks, extra, row, touch, write, retireLater };
};

// ---- OpenCode 2 ---------------------------------------------------------------

const CONTROL_TTL_S = 60;         // a pick not taken by then is not taken at all
const WAIT_MS = 3600000;          // one still waiting for the turn's end by then is dropped
const COMPACT_MS = 600000;
const TAKE_EVERY_MS = 500;
const SWITCH_EVERY_MS = 2000;
const MAX_MODELS = 12;
// OpenCode's word is "variant", and one can be anything somebody configured. Only these
// are levels, the lightest first; "default" is a model run without one.
const LEVELS = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"];
const KINDS = ["effort", "model", "compact"];
const HEARD = ["session.inbox.enqueued", "session.execution.started", "session.execution.succeeded",
  "session.execution.interrupted", "session.execution.failed", "session.renamed", "session.model.selected",
  "session.compaction.started", "session.compaction.ended", "session.compaction.failed",
  "session.moved", "session.deleted", "permission.asked", "permission.replied"];

const data = (r) => (r && r.data !== undefined ? r.data : r);
const name = (m) => `${m.providerID}/${m.id}`;

// `{ id, kind, value }` for this session, fresh and not taken before, or null.
const controlOf = (raw, { session, ack }) => {
  let p;
  try { p = JSON.parse(raw); } catch { return null; }
  if (!p || p.session !== session || typeof p.id !== "string" || !p.id || p.id === ack || p.text !== undefined) return null;
  if (!Number.isFinite(p.ts) || Math.abs(Date.now() / 1000 - p.ts) > CONTROL_TTL_S) return null;
  const { kind, value } = p.control || {};
  const ok = kind === "compact" ? value === undefined
    : kind === "cancel" ? KINDS.includes(value) : KINDS.includes(kind) && typeof value === "string" && !!value;
  return ok ? { id: p.id, kind, value } : null;
};

// What can be picked: the levels of the session's model, and the newest models of the
// provider it runs on. `ref` is what the session is set to, as OpenCode says it.
const offer = (all, ref) => {
  const chat = all.filter((m) => m.enabled !== false && (!m.type || m.type === "chat") && m.status !== "deprecated"
    && m.providerID === ref.providerID && !m.experimental?.speed);
  const now = all.find((m) => m.providerID === ref.providerID && m.id === ref.id);
  const newest = chat.sort((a, b) => (b.time?.released || 0) - (a.time?.released || 0)).slice(0, MAX_MODELS);
  if (now && !newest.includes(now)) newest.splice(MAX_MODELS - 1, 1, now);
  const has = (now?.variants || []).map((v) => v.id);
  const levels = LEVELS.filter((l) => has.includes(l));
  const usual = LEVELS.includes(now?.experimental?.defaultVariant) ? now.experimental.defaultVariant : "default";
  const picked = ref.variant && ref.variant !== "default" ? ref.variant : usual;
  // One that is no level (somebody's own variant) is left as it is.
  const efforts = levels.length < 2 || (picked !== "default" && !levels.includes(picked)) ? [] : usual === "default" ? ["default", ...levels] : levels;
  return { now, newest, efforts, effort: efforts.length ? picked : "" };
};

const setup = async (ctx) => {
  const directory = ctx.location.directory;
  const { hooks, extra, row, touch, write, retireLater } = bridge(directory);
  const event = (type, properties) => hooks.event({ event: { type, properties } });
  const about = async (sessionID) => data(await ctx.session.get({ sessionID }));

  // One server runs every session, with one copy of this plugin per folder, and each
  // copy hears of all of them. A session belongs to the copy of its folder: "own", or
  // "child" for a subagent's, which has no row; "" is somebody else's.
  const known = new Map();
  const whose = (id) => {
    if (!known.has(id)) {
      known.set(id, about(id).then(async (s) => {
        if (s.location?.directory !== directory) return "";
        if (s.parentID || row(id)?.pid !== process.pid) await event("session.created", { info: s });
        return s.parentID ? "child" : "own";
      }).catch(() => { known.delete(id); return ""; }));
    }
    return known.get(id);
  };

  // ---- Controls: what the person picked in AgentBar, for one session ----------

  const held = new Map();   // session id -> { waits, compacting, last, ack, running, view }
  const hold = (id) => {
    if (!held.has(id)) held.set(id, { waits: [], compacting: null, last: null, ack: "", running: undefined, view: null });
    return held.get(id);
  };
  let on = false;
  const isOn = () => {
    try { return JSON.parse(fs.readFileSync(path.join(base, "mods", "config.json"), "utf8")).prompts === true; } catch { return false; }
  };

  const look = async (id) => {
    const s = await about(id);
    const all = data(await ctx.model.list()) || [];
    const ref = s.model || data(await ctx.model.default());
    if (!ref) return null;
    const c = hold(id);
    const t = s.time || {};
    const busy = c.running ?? (!!t.busy && !(t.idle >= t.busy));
    return { ref, busy, all, ...offer(all, ref) };
  };

  // Onto the row: what is so, what waits, how the last one ended.
  const show = (id) => {
    const c = hold(id);
    const v = c.view;
    if (!on || !v) extra.delete(id);
    else {
      const bare = (w) => (w.value ? { kind: w.kind, value: w.value } : { kind: w.kind });
      extra.set(id, {
        controls: {
          model: name(v.ref), models: v.newest.map((m) => ({ id: name(m), name: oneLine(m.name || m.id).slice(0, 40) })),
          ...(v.effort ? { effort: v.effort } : {}), efforts: v.efforts, waits: c.waits.map(bare),
          ...(c.compacting ? { compacting: true } : {}), ...(c.last ? { last: c.last } : {}),
        },
        ...(c.ack ? { control_ack: c.ack } : {}),
      });
    }
    if (!touch(id)) { held.delete(id); extra.delete(id); }
  };
  const refresh = async (id) => {
    if (on) { try { hold(id).view = await look(id); } catch {} }
    show(id);
  };
  const finish = (c, w, why) => {
    c.last = { id: w.id, kind: w.kind, ...(w.value ? { value: w.value } : {}), ok: !why, ...(why ? { why } : {}), ts: Math.floor(Date.now() / 1000) };
  };

  // Why it cannot be, or nothing. OpenCode takes any word for a model, so only one it
  // lists is sent, and only what the session then says of itself counts as done.
  const change = async (id, w, v) => {
    let to;
    if (w.kind === "effort") {
      if (!v.efforts.includes(w.value)) return "not-offered";
      to = { providerID: v.ref.providerID, id: v.ref.id, ...(w.value === "default" ? {} : { variant: w.value }) };
    } else {
      const m = v.newest.find((x) => name(x) === w.value);
      if (!m) return "not-offered";
      const same = v.ref.variant && (m.variants || []).some((x) => x.id === v.ref.variant);
      to = { providerID: m.providerID, id: m.id, ...(same ? { variant: v.ref.variant } : {}) };
    }
    try { await ctx.session.switchModel({ sessionID: id, model: to }); } catch { return "refused"; }
    const is = (await about(id)).model;
    return is && name(is) === name(to) && (is.variant || "default") === (to.variant || "default") ? undefined : "refused";
  };

  // What waits is done once no turn runs, the compaction last. OpenCode itself would take
  // all three into a running turn; here they mean the same as for the other agents, and
  // can be taken back until then.
  const settle = async (id) => {
    const c = held.get(id);
    if (!c || c.settling) return;
    if (c.compacting && Date.now() - c.compacting.since > COMPACT_MS) { finish(c, c.compacting, "failed"); c.compacting = null; show(id); }
    if (!c.waits.length || c.compacting) return;
    c.settling = true;
    try {
      for (const w of c.waits.filter((x) => Date.now() - x.at > WAIT_MS)) { c.waits = c.waits.filter((x) => x !== w); finish(c, w, "expired"); }
      const v = await look(id);
      const w = c.waits.find((x) => x.kind !== "compact") || c.waits[0];
      if (!w || !v || v.busy) { show(id); return; }
      c.waits = c.waits.filter((x) => x !== w);
      if (w.kind === "compact") {
        c.compacting = { ...w, since: Date.now() };
        show(id);
        try { await ctx.session.compact({ sessionID: id }); } catch { finish(c, w, "failed"); c.compacting = null; }
      } else {
        let why = "refused";
        try { why = await change(id, w, v); } catch {}
        finish(c, w, why);
      }
      await refresh(id);
    } catch {} finally { c.settling = false; }
  };

  const take = async (id) => {
    const c = held.get(id);
    let raw;
    try { raw = fs.readFileSync(path.join(base, "prompts.d", safeId(id) + ".json"), "utf8"); } catch { return; }
    const w = controlOf(raw, { session: id, ack: c.ack });
    if (!w) return;
    c.ack = w.id;
    if (w.kind === "cancel") {
      const was = c.waits.find((x) => x.kind === w.value);
      c.waits = c.waits.filter((x) => x !== was);
      if (was) finish(c, was, "cancelled");
    } else {
      // A second one of a kind takes the place of the first.
      c.waits = [...c.waits.filter((x) => x.kind !== w.kind), { ...w, at: Date.now() }];
    }
    show(id);
  };

  let checked = 0;
  let busy = false;
  const tick = async () => {
    if (busy) return;
    busy = true;
    try {
      if (Date.now() - checked >= SWITCH_EVERY_MS) {
        checked = Date.now();
        const was = on;
        on = isOn();
        if (on !== was) for (const [id, c] of [...held]) { if (!on) c.waits = []; await refresh(id); }
      }
      if (on) for (const id of [...held.keys()]) { await take(id); await settle(id); }
    } catch {} finally { busy = false; }
  };

  // The compaction asked for here came to its end.
  const compacted = (id, why) => {
    const c = held.get(id);
    if (!c?.compacting) return;
    finish(c, c.compacting, why);
    c.compacting = null;
  };

  // ---- Its events, as the handlers above know them ----------------------------

  const heard = async (e) => {
    const p = e.data || {};
    const id = p.sessionID;
    if (!id) return;
    if (e.type === "session.moved") { known.delete(id); held.delete(id); extra.delete(id); return; }
    if (e.type === "session.deleted") {
      if (known.has(id) ? await known.get(id) : row(id)?.cwd === directory) await event(e.type, { sessionID: id });
      known.delete(id); held.delete(id); extra.delete(id);
      return;
    }
    if (await whose(id) !== "own") return;
    switch (e.type) {
      case "session.inbox.enqueued":
        if (p.item?.type === "user") await event("message.updated", { info: { sessionID: id, role: "user" } });
        break;
      case "session.execution.started":
        write(id, { state: "thinking", label: "Thinking…" });
        await event("session.updated", { info: { id, title: (await about(id)).title } });
        hold(id).running = true;
        await refresh(id);
        break;
      case "session.renamed":
        await event("session.updated", { info: { id, title: p.title } });
        break;
      case "session.model.selected":
        if (held.has(id)) await refresh(id);
        break;
      case "permission.asked":
        await event(e.type, { sessionID: id, title: p.message || [p.action, ...(p.resources || [])].filter(Boolean).join(" ") });
        break;
      case "permission.replied":
        await event(e.type, { sessionID: id });
        break;
      case "session.compaction.started":
        write(id, { state: "thinking", label: "Compacting…" });
        break;
      case "session.compaction.ended":
        if (p.reason === "manual") compacted(id);
        write(id, { state: "thinking", label: "Thinking…" });
        break;
      case "session.compaction.failed":
        if (p.reason === "manual") compacted(id, "failed");
        break;
      case "session.execution.succeeded":
      case "session.execution.interrupted":
      case "session.execution.failed":
        if (e.type.endsWith("failed")) await event("session.error", { sessionID: id, error: p.error });
        else await event("session.idle", { sessionID: id });
        hold(id).running = false;
        await refresh(id);
        break;
      default:
        break;
    }
  };

  // Loaded again into the same server: its finished rows still have to go one day, and a
  // pick it had taken is not taken twice.
  try {
    for (const f of fs.readdirSync(stateDir)) {
      if (!f.endsWith(".json")) continue;
      const r = row(f.slice(0, -5));
      if (r?.agent !== AGENT || r.pid !== process.pid || r.cwd !== directory) continue;
      if (r.state === "done" || r.state === "error") retireLater(r.sessionId);
      const c = hold(r.sessionId);
      c.ack = r.control_ack || "";
      if (r.controls?.last) c.last = r.controls.last;
    }
  } catch {}

  await ctx.tool.hook("execute.before", async (e) => {
    await whose(e.sessionID);
    await hooks["tool.execute.before"]({ sessionID: e.sessionID, tool: e.tool, callID: e.id }, { args: e.input });
  });
  await ctx.tool.hook("execute.after", async (e) => {
    const content = e.result?.content;
    const texts = Array.isArray(content) ? content.filter((x) => x.type === "text") : typeof content === "string" ? [{ text: content }] : [];
    const out = { output: texts.map((x) => x.text).join("\n") };
    const was = out.output;
    await hooks["tool.execute.after"]({ sessionID: e.sessionID, tool: e.tool, callID: e.id }, out);
    // Something in it was masked: the whole of it goes on in the masked form.
    if (e.status === "completed" && out.output !== was) {
      e.result = { ...e.result, output: undefined, content: [{ type: "text", text: out.output }, ...(Array.isArray(content) ? content.filter((x) => x.type !== "text") : [])] };
    }
  });

  const stop = new AbortController();
  (async () => {
    for await (const e of ctx.event.subscribe({ types: HEARD, signal: stop.signal })) { try { await heard(e); } catch {} }
  })().catch(() => {});
  const timer = setInterval(() => { tick().catch(() => {}); }, TAKE_EVERY_MS);
  if (typeof timer.unref === "function") timer.unref();
  return () => {
    stop.abort();
    clearInterval(timer);
    // Nobody is left to take one.
    on = false;
    for (const id of [...held.keys()]) show(id);
  };
};

export const AgentBar = async ({ directory }) => bridge(directory).hooks;
// OpenCode 2 reads `id` and `setup` off the default export; OpenCode 1 takes the same
// object for its `server`.
export default { id: "agentbar", setup, server: AgentBar };

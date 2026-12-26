#!/bin/bash
# Tests Scripts/hooks/opencode/agentbar.js — the OpenCode plugin — by loading it
# the way OpenCode does (ESM import, factory call) and driving its handlers with
# synthetic event-bus payloads against a throwaway HOME. Each scenario runs in
# one plugin instance, since the plugin keeps per-session bookkeeping (child
# sessions, failed turns) in memory.
set -uo pipefail
cd "$(dirname "$0")/../.."
NODE="${NODE:-node}"
PLUGIN="$PWD/Scripts/hooks/opencode/agentbar.js"

pass=0; fail=0
check() {
  if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
}

# The tests borrow HOME; an inherited CLAUDE_CONFIG_DIR, COPILOT_HOME or
# CODEX_HOME would still point at the runner's real config.
unset CLAUDE_CONFIG_DIR COPILOT_HOME CODEX_HOME AGENTBAR_HOME
TESTROOT="$(mktemp -d)"
trap 'rm -rf "$TESTROOT"' EXIT

# A counter, not $RANDOM: two draws out of 32768 collide about once in three
# hundred runs, and a "fresh" home that is really a previous one still holds its
# files — which fails exactly the checks that assert a directory is empty, on a
# machine nobody is watching. (Caught in CI: "codex non-complete event ignored".)
HOME_SEQ=0
fresh_home() {
  HOME_SEQ=$((HOME_SEQ + 1))
  export HOME="$TESTROOT/home.$$.$HOME_SEQ"
  mkdir -p "$HOME/.agentbar/state.d"
}
state() { cat "$HOME/.agentbar/state.d/$1.json" 2>/dev/null; }

# The driver: `node drive.mjs <scenario>` loads the plugin, runs one scripted
# sequence of bus events, and exits; the shell then asserts the state files.
DRIVER="$TESTROOT/drive.mjs"
cat > "$DRIVER" <<'JS'
import { pathToFileURL } from "node:url";
const { AgentBar } = await import(pathToFileURL(process.env.PLUGIN).href);
const h = await AgentBar({ directory: "/tmp/proj" });
const ev = (type, properties) => h.event({ event: { type, properties } });
const S = { info: { id: "oc1" } };
switch (process.argv[2]) {
  case "basic":
    await ev("session.created", S);
    await ev("message.updated", { info: { sessionID: "oc1", role: "user" } });
    await h["tool.execute.before"]({ sessionID: "oc1", tool: "bash" });
    break;
  case "tool-after":
    await ev("session.created", S);
    await h["tool.execute.before"]({ sessionID: "oc1", tool: "bash" });
    await h["tool.execute.after"]({ sessionID: "oc1", tool: "bash" });
    break;
  case "permission":
    await ev("session.created", S);
    await ev("permission.asked", { sessionID: "oc1", title: "Run  rm -rf\nbuild/" });
    break;
  case "permission-replied":
    await ev("session.created", S);
    await ev("permission.asked", { sessionID: "oc1", title: "Run rm" });
    await ev("permission.replied", { sessionID: "oc1" });
    break;
  case "idle":
    await ev("session.created", S);
    await ev("message.updated", { info: { sessionID: "oc1", role: "user" } });
    await ev("session.idle", { sessionID: "oc1" });
    break;
  case "error-then-idle":
    await ev("session.created", S);
    await ev("message.updated", { info: { sessionID: "oc1", role: "user" } });
    await ev("session.error", { sessionID: "oc1", error: { data: { message: "provider returned 429" } } });
    await ev("session.idle", { sessionID: "oc1" }); // the bookkeeping idle that trails a failure
    break;
  case "error-then-work":
    await ev("session.created", S);
    await ev("session.error", { sessionID: "oc1", error: "boom" });
    await h["tool.execute.before"]({ sessionID: "oc1", tool: "edit" }); // real work clears the failure
    await ev("session.idle", { sessionID: "oc1" });
    break;
  case "title":
    await ev("session.created", S);
    await ev("session.updated", { info: { id: "oc1", title: "  Refactor   the\nauth  module  " } });
    break;
  case "long-title":
    await ev("session.created", S);
    await ev("session.updated", { info: { id: "oc1", title: "a".repeat(119) + "\u{1F41B}".repeat(3) } });
    break;
  case "child":
    await ev("session.created", S);
    await ev("session.created", { info: { id: "child1", parentID: "oc1" } });
    await h["tool.execute.before"]({ sessionID: "child1", tool: "bash" });
    break;
  case "deleted":
    await ev("session.created", S);
    await ev("message.updated", { info: { sessionID: "oc1", role: "user" } });
    await ev("session.deleted", S);
    break;
  case "unknown":
    await ev("something.else", { sessionID: "oc1" });
    break;
}
JS
drive() { PLUGIN="$PLUGIN" "$NODE" "$DRIVER" "$1"; }

# Loads and constructs: the same shape OpenCode expects (async factory → handlers).
fresh_home
check "plugin loads as ESM"           '"$NODE" --input-type=module --check < "$PLUGIN"'

# session.created seeds a hidden row; a user message opens the turn; a tool
# call names the step. Rows carry the protocol's required fields.
fresh_home; drive basic
check "created+prompt+tool → tool"    'state oc1 | grep -q "\"state\":\"tool\""'
check "tool label is the tool name"   'state oc1 | grep -q "\"label\":\"bash\""'
check "agent id is opencode"          'state oc1 | grep -q "\"agent\":\"opencode\""'
check "project from directory"        'state oc1 | grep -q "\"project\":\"proj\""'
check "started after real work"       'state oc1 | grep -q "\"started\":true"'
check "pid is the plugin process"     'state oc1 | grep -q "\"pid\":[0-9]"'
check "started_at stamped"            'state oc1 | grep -q "\"started_at\":"'

fresh_home; drive tool-after
check "tool.execute.after → thinking" 'state oc1 | grep -q "\"state\":\"thinking\""'

# permission.asked is the only waiting state OpenCode exposes; its title is the
# label, flattened to one line.
fresh_home; drive permission
check "permission.asked → permission" 'state oc1 | grep -q "\"state\":\"permission\""'
check "permission label one-lined"    'state oc1 | grep -q "\"label\":\"Run rm -rf build/\""'
fresh_home; drive permission-replied
check "permission.replied → thinking" 'state oc1 | grep -q "\"state\":\"thinking\""'

fresh_home; drive idle
check "session.idle → done"           'state oc1 | grep -q "\"state\":\"done\""'

# A failed turn is its own state, and the idle that trails it must not repaint
# it green; real work afterwards clears the failure so the next idle IS done.
fresh_home; drive error-then-idle
check "session.error → error"         'state oc1 | grep -q "\"state\":\"error\""'
check "error label carries reason"    'state oc1 | grep -q "\"label\":\"provider returned 429\""'
check "trailing idle keeps error"     '! state oc1 | grep -q "\"state\":\"done\""'
fresh_home; drive error-then-work
check "work after error → done"       'state oc1 | grep -q "\"state\":\"done\""'

# The session title becomes the row's task line, whitespace collapsed and cut
# surrogate-safe.
fresh_home; drive title
check "title → prompt, one-lined"     'state oc1 | grep -q "\"prompt\":\"Refactor the auth module\""'
fresh_home; drive long-title
check "long title cut utf16-clean"    'python3 -c "import json,sys;json.load(open(sys.argv[1]))[\"prompt\"].encode(\"utf-8\")" "$HOME/.agentbar/state.d/oc1.json"'

# Subagent children ride inside the parent — no row of their own, ever.
fresh_home; drive child
check "child session has no row"      '[ ! -e "$HOME/.agentbar/state.d/child1.json" ]'
check "parent row unaffected"         '[ -e "$HOME/.agentbar/state.d/oc1.json" ]'

fresh_home; drive deleted
check "session.deleted removes row"   '[ ! -e "$HOME/.agentbar/state.d/oc1.json" ]'

fresh_home; drive unknown
check "unknown event writes nothing"  '[ -z "$(ls "$HOME/.agentbar/state.d/")" ]'

# AGENTBAR_HOME (docs/protocol.md "Where state lives"): the plugin writes under the
# root it names and leaves ~/.agentbar alone.
HOME_SEQ=$((HOME_SEQ + 1))
export HOME="$TESTROOT/home.$$.$HOME_SEQ"; mkdir -p "$HOME"
ROOT="$TESTROOT/root.$$.$HOME_SEQ"
AGENTBAR_HOME="$ROOT/" drive basic
check "AGENTBAR_HOME: row under the root"        '[ -f "$ROOT/state.d/oc1.json" ]'
check "AGENTBAR_HOME: nothing under ~/.agentbar" '[ ! -e "$HOME/.agentbar" ]'

# ---- OpenCode 2: `setup(ctx)` with its own client, events and hooks ----------
# A made-up server: sessions with a model, a list of models, a turn that runs or not.
# What it answers and in which shape is as OpenCode 2.6.7 does it.
DRIVER2="$TESTROOT/drive2.mjs"
cat > "$DRIVER2" <<'JS'
import fs from "node:fs";
import { pathToFileURL } from "node:url";
const { default: plugin } = await import(pathToFileURL(process.env.PLUGIN).href);
const AB = `${process.env.HOME}/.agentbar`;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const levels = (...ids) => ids.map((id) => ({ id }));
const models = [
  { id: "one", providerID: "acme", name: "Acme One", variants: levels("high", "low", "review"), time: { released: 1 } },
  { id: "two", providerID: "acme", name: "Acme Two", variants: levels("low", "high", "max"), time: { released: 2 } },
  { id: "plain", providerID: "acme", name: "Acme Plain", variants: [], time: { released: 0 } },
  { id: "two-fast", providerID: "acme", name: "Fast", variants: [], experimental: { speed: { base: "two" } } },
  { id: "paint", providerID: "acme", type: "image", name: "Paint", variants: [] },
  { id: "else", providerID: "other", name: "Else", variants: [] },
];
const at = (directory, more) => ({ location: { directory }, time: {}, ...more });
const sessions = {
  oc1: at("/tmp/proj", { id: "oc1", title: "Fix  the login", model: { providerID: "acme", id: "one" } }),
  kid: at("/tmp/proj", { id: "kid", parentID: "oc1" }),
  far: at("/tmp/elsewhere", { id: "far" }),
};
const calls = [];
const queue = [];
let wake = () => {};
const heard = async (type, data) => { queue.push({ type, data }); wake(); await wait(30); };
const tool = {};
const ctx = {
  location: { directory: "/tmp/proj" },
  session: {
    get: async ({ sessionID }) => { if (!sessions[sessionID]) throw new Error("no"); return structuredClone(sessions[sessionID]); },
    switchModel: async ({ sessionID, model }) => { calls.push(["switchModel", sessionID, model]); if (process.env.DEAF !== "1") sessions[sessionID].model = model; },
    compact: async ({ sessionID }) => { calls.push(["compact", sessionID]); return { id: "msg_1" }; },
  },
  model: { list: async () => ({ location: {}, data: models }), default: async () => ({ location: {}, data: models[0] }) },
  tool: { hook: async (name, f) => { tool[name] = f; } },
  event: { subscribe: async function* () { for (;;) { while (queue.length) yield queue.shift(); await new Promise((r) => { wake = r; }); } } },
};
const start = () => heard("session.execution.started", { sessionID: "oc1" });
const end = (how = "succeeded", more = {}) => heard(`session.execution.${how}`, { sessionID: "oc1", ...more });
const row = () => JSON.parse(fs.readFileSync(`${AB}/state.d/oc1.json`, "utf8"));
let n = 0;
const pick = async (control, more = {}) => {
  fs.mkdirSync(`${AB}/prompts.d`, { recursive: true });
  fs.writeFileSync(`${AB}/prompts.d/oc1.json`, JSON.stringify({ id: `p${++n}`, session: "oc1", ts: Date.now() / 1000, control, ...more }));
  await wait(1200);
};
const same = (a, b, what) => { if (JSON.stringify(a) !== JSON.stringify(b)) { console.log(`BAD ${what}: ${JSON.stringify(a)}`); process.exit(1); } };
if (process.env.PROMPTS !== "0") { fs.mkdirSync(`${AB}/mods`, { recursive: true }); fs.writeFileSync(`${AB}/mods/config.json`, '{"prompts":true}'); }
const stop = await plugin.setup(ctx);
await wait(600);
switch (process.argv[2]) {
  case "turn":
    await heard("session.inbox.enqueued", { sessionID: "oc1", item: { type: "user" } }); await start();
    same([row().state, row().prompt, row().cwd, row().started], ["thinking", "Fix the login", "/tmp/proj", true], "working");
    await tool["execute.before"]({ sessionID: "oc1", tool: "shell", id: "c", input: { command: "ls" } });
    same([row().state, row().label], ["tool", "shell"], "tool");
    await heard("permission.asked", { sessionID: "oc1", action: "shell", resources: ["rm x"] });
    same([row().state, row().label], ["permission", "shell rm x"], "asked");
    await heard("permission.replied", { sessionID: "oc1" }); await end();
    same(row().state, "done", "done");
    await start(); await end("failed", { error: { message: "no credit" } });
    same([row().state, row().label], ["error", "no credit"], "failed");
    await heard("session.deleted", { sessionID: "oc1" });
    same(fs.existsSync(`${AB}/state.d/oc1.json`), false, "deleted");
    break;
  case "others":
    for (const id of ["kid", "far"]) await heard("session.execution.started", { sessionID: id });
    await tool["execute.before"]({ sessionID: "kid", tool: "shell", input: {} });
    same(fs.readdirSync(`${AB}/state.d`), [], "nobody else's row");
    break;
  case "guards": {
    fs.writeFileSync(`${AB}/paused`, "{}");
    let why = "";
    try { await tool["execute.before"]({ sessionID: "kid", tool: "shell", input: { command: "ls" } }); } catch (e) { why = e.message; }
    same(why.startsWith("Stopped by the user in AgentBar"), true, "stopped");
    fs.mkdirSync(`${AB}/hooks`, { recursive: true });
    fs.writeFileSync(`${AB}/hooks/tripwire.js`, 'module.exports={pre:()=>null,post:({output})=>output.includes("decoy1")?{reason:"tripped"}:null,canaries:()=>[{value:"decoy1"}]}');
    const again = await import(pathToFileURL(process.env.PLUGIN).href + "?again");
    await again.default.setup(ctx);
    const e = { sessionID: "oc1", tool: "shell", input: {}, status: "completed", result: { output: { output: "a decoy1" }, content: [{ type: "text", text: "a decoy1" }, { type: "file", uri: "x" }] } };
    await tool["execute.after"](e);
    same(e.result, { content: [{ type: "text", text: "a [decoy]\n\ntripped" }, { type: "file", uri: "x" }] }, "masked");
    break;
  }
  case "offers": {
    await start(); await end();
    const c = row().controls;
    same([c.model, c.effort, c.efforts, c.waits], ["acme/one", "default", ["default", "low", "high"], []], "levels, not somebody's own variant");
    same(c.models, [{ id: "acme/two", name: "Acme Two" }, { id: "acme/one", name: "Acme One" }, { id: "acme/plain", name: "Acme Plain" }], "its provider's chat models");
    break;
  }
  case "picks": {
    await start(); await end();
    const ts = row().ts; await wait(1100);
    await pick({ kind: "effort", value: "high" });
    same(calls, [["switchModel", "oc1", { providerID: "acme", id: "one", variant: "high" }]], "one call");
    same([row().controls.effort, row().controls.last.ok, row().control_ack, row().state, row().ts], ["high", true, "p1", "done", ts], "so, and no news of the session");
    await start(); await pick({ kind: "model", value: "acme/two" });
    same([calls.length, row().controls.waits, row().controls.model], [1, [{ kind: "model", value: "acme/two" }], "acme/one"], "waits for the turn");
    await pick({ kind: "compact" }); await end(); await wait(1700);
    same([row().controls.model, row().controls.effort, calls.at(-1), row().controls.compacting], ["acme/two", "high", ["compact", "oc1"], true], "the model first, its level kept, then the compaction");
    await start(); await heard("session.compaction.ended", { sessionID: "oc1", reason: "manual" }); await end();
    same([row().controls.last.kind, row().controls.last.ok, row().controls.compacting], ["compact", true, undefined], "compacted");
    await pick({ kind: "model", value: "acme/plain" });
    same([sessions.oc1.model, row().controls.efforts], [{ providerID: "acme", id: "plain" }, []], "a model without levels");
    break;
  }
  case "taken-back":
    await start(); await pick({ kind: "effort", value: "low" }); await pick({ kind: "cancel", value: "effort" }); await end(); await wait(700);
    same([calls, row().controls.last.why, row().controls.waits], [[], "cancelled", []], "taken back");
    break;
  case "refuses":
    await start(); await end();
    for (const c of [{ kind: "effort", value: "review" }, { kind: "model", value: "other/else" }, { kind: "model", value: "acme/one; rm" }]) {
      await pick(c); same([calls, row().controls.last.ok, row().controls.last.why], [[], false, "not-offered"], "not offered");
    }
    const ack = row().control_ack;
    await pick({ kind: "shell", value: "ls" }); await pick({ kind: "compact" }, { text: "hi" }); await pick({ kind: "compact" }, { session: "far" });
    await pick({ kind: "compact" }, { ts: Date.now() / 1000 - 90 });
    same([calls, row().control_ack], [[], ack], "not a control at all");
    break;
  case "deaf":
    await start(); await end(); await pick({ kind: "effort", value: "high" });
    same([row().controls.effort, row().controls.last.ok, row().controls.last.why], ["default", false, "refused"], "said plainly");
    break;
  case "off":
    await start(); await end(); await pick({ kind: "effort", value: "high" });
    same([calls, row().controls, row().control_ack], [[], undefined, undefined], "off");
    break;
  case "unloaded":
    await start(); await end(); same(!!row().controls, true, "there"); await stop(); same(row().controls, undefined, "gone with the plugin");
    break;
}
console.log("fine");
process.exit(0);
JS
two() { fresh_home; OUT="$(PLUGIN="$PLUGIN" "$NODE" "$DRIVER2" "$1" 2>&1)"; [ "$OUT" = fine ] || echo "     $OUT"; }
two turn;       check "v2: a turn, a tool, a question, its end"      '[ "$OUT" = fine ]'
two others;     check "v2: no row for a subagent or another folder"  '[ "$OUT" = fine ]'
two guards;     check "v2: Stop refuses, a decoy is masked"          '[ "$OUT" = fine ]'
two offers;     check "v2: offers the session's own models, levels"  '[ "$OUT" = fine ]'
two picks;      check "v2: picks, in order, as the session says"     '[ "$OUT" = fine ]'
two taken-back; check "v2: one that waits can be taken back"         '[ "$OUT" = fine ]'
two refuses;    check "v2: nothing that was not offered"             '[ "$OUT" = fine ]'
DEAF=1 two deaf;   check "v2: a pick OpenCode did not take says so"  '[ "$OUT" = fine ]'
PROMPTS=0 two off; check "v2: nothing while the switch is off"       '[ "$OUT" = fine ]'
two unloaded;   check "v2: no controls once the plugin is gone"      '[ "$OUT" = fine ]'

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

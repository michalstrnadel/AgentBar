#!/bin/bash
# `agentbar fixtures record`, in throwaway state roots: with no capture flag the hooks
# write nothing extra; while a record runs they append what they were sent, with
# secrets masked and the home folder as `~`, and answer the agent exactly as they
# would have; an expired flag (a record that was killed) captures nothing; the record
# ends on its window or on Ctrl-C, removes its flag, writes one file per event and
# shape, and deletes the raw capture.
set -uo pipefail
cd "$(dirname "$0")/../.."
HOOKS="$PWD/Scripts/hooks"
CLI="$PWD/Scripts/cli/agentbar"
unset CLAUDE_CONFIG_DIR

pass=0; fail=0
check() {
  if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
}
TESTROOT="$(mktemp -d)"; TESTROOT="$(cd "$TESTROOT" && pwd -P)"
REC=""
cleanup() { [ -n "$REC" ] && kill "$REC" 2>/dev/null; rm -rf "$TESTROOT"; }
trap cleanup EXIT
export AGENTBAR_HOME="$TESTROOT/state"
export HOME="$TESTROOT/home"
mkdir -p "$AGENTBAR_HOME/state.d" "$HOME"
P="$HOME/proj"; mkdir -p "$P"
OUT="$TESTROOT/out"
# Assembled at run time so the source never holds something shaped like a real key.
TOKEN="ghp_$(printf 'a%.0s' $(seq 1 36))"

claude() { printf '%s' "$2" | node "$HOOKS/claude/update.js" "$1"; }
pre_call() { printf '{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"%s","tool_name":"Bash","tool_input":{"command":"%s"}}' "$P" "$1"; }
prompt_call() { printf '{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"%s","prompt":"use %s please","api_key":"plainvalue"}' "$P" "$TOKEN"; }
gemini_call() { printf '{"hook_event_name":"BeforeTool","session_id":"g1","cwd":"%s","tool_name":"run_shell_command","tool_input":{"command":"ls"}}' "$P" | node "$HOOKS/gemini/gemini.js"; }
mode() { node -e 'console.log((require("fs").statSync(process.argv[1]).mode & 0o777).toString(8))' "$1"; }
wait_for() { for _ in $(seq 1 50); do eval "$1" && return 0; sleep 0.1; done; return 1; }

echo "== off by default"
claude pre "$(pre_call ls)" >/dev/null
check "no flag: nothing captured"        "[ ! -d \"$AGENTBAR_HOME/capture.d\" ]"
printf '{"agent":"claude","until":%s}' "$(( $(date +%s) * 1000 - 1000 ))" > "$AGENTBAR_HOME/capture"
claude pre "$(pre_call ls)" >/dev/null
check "an expired flag captures nothing" "[ ! -d \"$AGENTBAR_HOME/capture.d\" ]"
check "fixtures status: off"             "node \"$CLI\" fixtures status | grep -q 'Capture is off'"
rm -f "$AGENTBAR_HOME/capture"

echo "== usage"
check "an unknown agent is refused"      "! node \"$CLI\" fixtures record nosuch 2>/dev/null"
check "--for over an hour is refused"    "! node \"$CLI\" fixtures record claude --for 99999 2>/dev/null"
check "help names fixtures record"       "node \"$CLI\" help | grep -q 'agentbar fixtures record'"

echo "== a record, ended by its window"
node "$CLI" fixtures record claude --for 3 --out "$OUT" --json > "$TESTROOT/rec.json" 2>"$TESTROOT/rec.err" &
REC=$!
check "the flag is on while it runs"     "wait_for '[ -f \"$AGENTBAR_HOME/capture\" ]'"
check "the flag is private"              "[ \"\$(mode \"$AGENTBAR_HOME/capture\")\" = 600 ]"
check "a second record is refused"       "! node \"$CLI\" fixtures record claude --for 2 2>/dev/null"
check "fixtures status names it"         "node \"$CLI\" fixtures status | grep -q 'Capturing claude'"
check "the hook still answers as before" "[ -z \"\$(claude pre \"\$(pre_call ls)\")\" ]"
claude prompt "$(prompt_call)" >/dev/null
claude pre "$(pre_call 'rm -rf build')" >/dev/null
gemini_call >/dev/null
CAP="$AGENTBAR_HOME/capture.d/claude.jsonl"
check "payloads are appended"            "[ \"\$(wc -l < \"$CAP\" | tr -d ' ')\" -eq 3 ]"
check "the capture file is private"      "[ \"\$(mode \"$CAP\")\" = 600 ]"
check "a token never reaches the disk"   "! grep -q \"$TOKEN\" \"$CAP\""
check "a secret-named key is masked"     "! grep -q plainvalue \"$CAP\" && grep -q '\"api_key\":\"\\[secret\\]\"' \"$CAP\""
check "the home folder is written as ~"  "! grep -q \"$HOME\" \"$CAP\" && grep -q '\"cwd\":\"~/proj\"' \"$CAP\""
check "another agent is not captured"    "[ ! -f \"$AGENTBAR_HOME/capture.d/gemini.jsonl\" ]"
wait "$REC"; CODE=$?; REC=""
check "the record exits 0"               "[ $CODE -eq 0 ]"
check "the flag is gone"                 "[ ! -f \"$AGENTBAR_HOME/capture\" ]"
check "the raw capture is deleted"       "[ ! -f \"$CAP\" ]"
check "one file per event"               "[ -f \"$OUT/PreToolUse.json\" ] && [ -f \"$OUT/UserPromptSubmit.json\" ]"
check "same shape, same file"            "[ ! -f \"$OUT/PreToolUse-2.json\" ]"
check "a fixture holds the payload"      "node -e 'const f=require(process.argv[1]); process.exit(f.agent===\"claude\"&&f.event===\"PreToolUse\"&&f.payload.tool_name===\"Bash\"?0:1)' \"$OUT/PreToolUse.json\""
check "the fixture keeps the verb"       "grep -q '\"pre\"' \"$OUT/PreToolUse.json\""
check "--json reports the count"         "node -e 'const r=require(process.argv[1]); process.exit(r.payloads===3&&r.events.PreToolUse===2?0:1)' \"$TESTROOT/rec.json\""
check "it says nothing changes"          "grep -q 'Nothing in Claude' \"$TESTROOT/rec.err\""
claude pre "$(pre_call ls)" >/dev/null
check "after it, nothing is captured"    "[ ! -f \"$CAP\" ]"

echo "== a record, ended by Ctrl-C, through other bridges"
rm -rf "$OUT"
node "$CLI" fixtures record gemini --for 60 --out "$OUT" >/dev/null 2>&1 &
REC=$!
wait_for '[ -f "$AGENTBAR_HOME/capture" ]' >/dev/null
check "gemini still decides as before"   "! gemini_call | grep -q deny"
node "$CLI" stop --soft >/dev/null
check "a stop still refuses while recording" "gemini_call | grep -q '\"decision\":\"deny\"'"
node "$CLI" resume >/dev/null
kill -INT "$REC"; wait "$REC"; CODE=$?; REC=""
check "Ctrl-C ends it with fixtures"     "[ $CODE -eq 0 ] && [ -f \"$OUT/BeforeTool.json\" ] && [ ! -f \"$AGENTBAR_HOME/capture\" ]"
node "$CLI" fixtures record cursor --for 60 --out "$TESTROOT/none" >/dev/null 2>&1 &
REC=$!
wait_for '[ -f "$AGENTBAR_HOME/capture" ]' >/dev/null
node "$CLI" fixtures off >/dev/null
check "fixtures off removes the flag"    "[ ! -f \"$AGENTBAR_HOME/capture\" ]"
kill -INT "$REC"; wait "$REC"; CODE=$?; REC=""
check "nothing arrived: exit 1, no dir"  "[ $CODE -eq 1 ] && [ ! -d \"$TESTROOT/none\" ]"

echo "== OpenCode (in-process)"
mkdir -p "$AGENTBAR_HOME/hooks" && cp -R "$HOOKS/." "$AGENTBAR_HOME/hooks/"
printf '{"agent":"opencode","until":%s}' "$(( $(date +%s) * 1000 + 60000 ))" > "$AGENTBAR_HOME/capture"
cat > "$TESTROOT/drive.mjs" <<'EOF'
import { pathToFileURL } from "node:url";
const { AgentBar } = await import(pathToFileURL(process.env.PLUGIN).href);
const h = await AgentBar({ directory: process.env.PROJ });
await h["tool.execute.before"]({ sessionID: "o1", tool: "bash" }, { args: { command: "ls" } });
process.exit(0);
EOF
PLUGIN="$HOOKS/opencode/agentbar.js" PROJ="$P" node "$TESTROOT/drive.mjs"
check "the plugin captures, without the host's argv" "grep -q 'tool.execute.before' \"$AGENTBAR_HOME/capture.d/opencode.jsonl\" && grep -q '\"argv\":\\[\\]' \"$AGENTBAR_HOME/capture.d/opencode.jsonl\""
rm -f "$AGENTBAR_HOME/capture"

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

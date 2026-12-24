#!/bin/bash
# The big red button, in throwaway state roots: while `paused` exists every bridge
# that runs before a tool refuses it in its own harness's words, and without it none
# refuses anything (a pause must never turn into an allow, nor linger as a deny);
# the CLI's stop/resume write and remove it and leave facts for the ledger; a hard
# stop freezes the shell under a command-line agent and nothing under any other
# process, and resume thaws exactly what it froze.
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
PIDS=()
cleanup() {
  for p in "${PIDS[@]:-}"; do [ -n "$p" ] && kill -CONT "$p" 2>/dev/null; pkill -CONT -P "$p" 2>/dev/null; pkill -KILL -P "$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; done
  rm -rf "$TESTROOT"
}
trap cleanup EXIT
export AGENTBAR_HOME="$TESTROOT/state"
mkdir -p "$AGENTBAR_HOME/state.d"
P="$TESTROOT/proj"; mkdir -p "$P"

BASH_CALL='"tool_name":"Bash","tool_input":{"command":"ls"}'
claude_pre()  { printf '{"session_id":"s1","cwd":"%s",%s}' "$P" "$BASH_CALL" | node "$HOOKS/claude/update.js" pre; }
codex_pre()   { printf '{"session_id":"s2","cwd":"%s",%s}' "$P" "$BASH_CALL" | node "$HOOKS/codex/hook.js" update.js pre; }
gemini_pre()  { printf '{"hook_event_name":"BeforeTool","session_id":"s3","cwd":"%s","tool_name":"run_shell_command","tool_input":{"command":"ls"}}' "$P" | node "$HOOKS/gemini/gemini.js"; }
cursor_pre()  { printf '{"hook_event_name":"preToolUse","conversation_id":"s4","cwd":"%s","tool_name":"Shell","tool_input":{"command":"ls"}}' "$P" | node "$HOOKS/cursor/cursor.js"; }
agy_pre()     { printf '{"hook_event_name":"PreToolUse","session_id":"s5","cwd":"%s"}' "$P" | node "$HOOKS/antigravity/antigravity.js" PreToolUse; }
opencode_pre() {
  cat > "$TESTROOT/drive.mjs" <<'EOF'
import { pathToFileURL } from "node:url";
const { AgentBar } = await import(pathToFileURL(process.env.PLUGIN).href);
const h = await AgentBar({ directory: process.env.PROJ });
try { await h["tool.execute.before"]({ sessionID: "s6", tool: "bash" }, { args: { command: "ls" } }); console.log("passed"); }
catch (e) { console.log("refused: " + e.message); }
process.exit(0);
EOF
  PLUGIN="$HOOKS/opencode/agentbar.js" PROJ="$P" node "$TESTROOT/drive.mjs"
}
STOPPED="Stopped by the user in AgentBar"

echo "== not stopped: nobody refuses"
check "claude: silent"          "[ -z \"\$(claude_pre)\" ]"
check "codex: silent"           "[ -z \"\$(codex_pre)\" ]"
check "gemini: no deny"         "! gemini_pre | grep -q deny"
check "cursor: no deny"         "! cursor_pre | grep -q deny"
check "antigravity: allow"      "agy_pre | grep -q '\"decision\":\"allow\"'"
check "opencode: passes"        "opencode_pre | grep -q passed"

echo "== stopped: everyone refuses, in their own words"
node "$CLI" stop --soft >/dev/null
check "agentbar stop writes paused" "[ -f \"$AGENTBAR_HOME/paused\" ]"
check "claude: PreToolUse deny"  "claude_pre | node -e 'let s=\"\";process.stdin.on(\"data\",d=>s+=d).on(\"end\",()=>{const o=JSON.parse(s).hookSpecificOutput;process.exit(o.permissionDecision===\"deny\"&&o.permissionDecisionReason.startsWith(\"$STOPPED\")?0:1)})'"
check "codex: PreToolUse deny"   "codex_pre | grep -q '\"permissionDecision\":\"deny\"'"
check "gemini: decision deny"    "gemini_pre | grep -q '\"decision\":\"deny\"'"
check "cursor: permission deny"  "cursor_pre | grep -q '\"permission\":\"deny\"'"
check "antigravity: deny, not allow" "agy_pre | grep -q '\"decision\":\"deny\"' && ! agy_pre | grep -q allow"
check "opencode: throws"         "opencode_pre | grep -q \"refused: $STOPPED\""
check "a pause never allows"     "! (claude_pre; codex_pre; gemini_pre; cursor_pre) | grep -qi '\"allow\"'"
check "stop --status says so"    "node \"$CLI\" stop --status | grep -q 'Stopped since'"
node "$CLI" resume >/dev/null
check "agentbar resume removes it" "[ ! -f \"$AGENTBAR_HOME/paused\" ]"
check "claude silent again"      "[ -z \"\$(claude_pre)\" ]"
check "stop and resume left facts" "grep -l '\"kind\":\"stop\"' \"$AGENTBAR_HOME\"/events.d/*.json >/dev/null && grep -l '\"kind\":\"resume\"' \"$AGENTBAR_HOME\"/events.d/*.json >/dev/null"

# The app writes the file itself, so that the refusal holds at once, and then calls the
# engine: that stop is one fact, and asking again is none.
facts() { cat "$AGENTBAR_HOME"/events.d/*.json 2>/dev/null | grep -c '"kind":"stop"'; }
n0="$(facts)"
printf '{"since":1,"via":"app","frozen":[],"fresh":true}\n' > "$AGENTBAR_HOME/paused"
node "$HOOKS/stop.js" stop --via=app >/dev/null; n1="$(facts)"
node "$HOOKS/stop.js" stop --via=app >/dev/null; n2="$(facts)"
node "$HOOKS/stop.js" resume --via=app >/dev/null
check "a stop from the app leaves one fact" "[ $((n1 - n0)) = 1 ] && [ $((n2 - n1)) = 0 ]"

echo "== hard stop"
# A command-line agent (node) running a shell, and a non-agent (perl, standing in for
# an editor) running one too. Only the first may be frozen.
node -e 'require("child_process").spawn("bash", ["-c", "while true; do sleep 0.2; done"], { stdio: "ignore" }); setInterval(() => {}, 1000)' &
AGENT=$!; PIDS+=("$AGENT")
perl -e 'system("bash", "-c", "while true; do sleep 0.2; done")' &
EDITOR_PID=$!; PIDS+=("$EDITOR_PID")
sleep 0.6
printf '{"agent":"claude","state":"working","cwd":"%s","pid":%s}' "$P" "$AGENT" > "$AGENTBAR_HOME/state.d/a1.json"
printf '{"agent":"cursor","state":"working","cwd":"%s","pid":%s}' "$P" "$EDITOR_PID" > "$AGENTBAR_HOME/state.d/e1.json"
printf '{"agent":"devin","state":"working","entrypoint":"cloud"}' > "$AGENTBAR_HOME/state.d/c1.json"
AGENT_SHELL=$(pgrep -P "$AGENT" bash | head -1)
EDITOR_SHELL=$(pgrep -P "$EDITOR_PID" bash | head -1)
pstate() { ps -o stat= -p "$1" | tr -d ' ' | cut -c1; }
OUT=$(node "$CLI" stop --json)
check "the agent's shell is frozen"     "[ \"\$(pstate $AGENT_SHELL)\" = T ]"
check "the agent itself is not"         "[ \"\$(pstate $AGENT)\" != T ]"
check "the editor's shell is not"       "[ \"\$(pstate $EDITOR_SHELL)\" != T ]"
check "the editor is named, and why"    "echo '$OUT' | grep -q 'its shells are yours'"
check "a cloud session is named, and why" "echo '$OUT' | grep -q 'runs in the cloud'"
node "$CLI" resume >/dev/null
sleep 0.2
check "resume thaws it"                 "[ \"\$(pstate $AGENT_SHELL)\" != T ]"

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

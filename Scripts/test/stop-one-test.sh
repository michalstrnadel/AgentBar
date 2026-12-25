#!/bin/bash
# Stop this one: `stops.d/<session>.json` ends one session's turn, in its own harness's
# words, and touches no other. It holds until the person writes to that session; what the
# harness says to itself lifts nothing. Only bridges that honour it say so in their row.
set -uo pipefail
cd "$(dirname "$0")/../.."
HOOKS="$PWD/Scripts/hooks"
unset CLAUDE_CONFIG_DIR
pass=0; fail=0
check() { if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
# A few small files in the system's temporary folder, which macOS clears.
TESTROOT="$(mktemp -d)"; TESTROOT="$(cd "$TESTROOT" && pwd -P)"
export HOME="$TESTROOT/home" AGENTBAR_HOME="$TESTROOT/state" AGENTBAR_FORCE_APP=1
P="$TESTROOT/proj"; mkdir -p "$HOME" "$P" "$AGENTBAR_HOME/state.d" "$AGENTBAR_HOME/stops.d"

CALL='"tool_name":"Bash","tool_input":{"command":"ls"}'
ev() { # agent event session extra
  printf '{"session_id":"%s","cwd":"%s"%s}' "$3" "$P" "${4:+,$4}" | AGENTBAR_AGENT="$1" node "$HOOKS/claude/update.js" "$2"
}
gem() { printf '{"hook_event_name":"%s","session_id":"%s","cwd":"%s"%s}' "$1" "$2" "$P" "${3:+,$3}" | node "$HOOKS/gemini/gemini.js"; }
row() { node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1]+"/state.d/"+process.argv[2]+".json"));console.log(r[process.argv[3]]===undefined?"-":r[process.argv[3]])' "$AGENTBAR_HOME" "$1" "$2"; }
halt() { echo '{"since":1,"via":"phone"}' > "$AGENTBAR_HOME/stops.d/$1.json"; }
held() { [ -f "$AGENTBAR_HOME/stops.d/$1.json" ]; }
says() { row "$1" state; row "$1" label; }

for A in claude codex copilot; do
  echo "== $A"
  ev $A prompt $A-1 '"prompt":"build it"' >/dev/null; ev $A prompt $A-2 '"prompt":"build it"' >/dev/null
  check "its row says that it can be stopped" '[ "$(row $A-1 stops)" = true ]'
  check "nothing is refused before"  '[ -z "$(ev $A pre $A-1 "$CALL")" ]'
  halt $A-1
  OUT="$(ev $A pre $A-1 "$CALL")"
  check "the next command is refused"  '[[ "$OUT" == *"\"permissionDecision\":\"deny\""* ]]'
  check "and the agent is told to wait" '[[ "$OUT" == *"wait until the user writes"* ]]'
  check "another session goes on"    '[ -z "$(ev $A pre $A-2 "$CALL")" ]'
  ev $A stop $A-1 >/dev/null
  check "it ends stopped, not done"  '[ "$(says $A-1 | xargs)" = "idle Stopped" ]'
  check "it holds after the turn"    'held $A-1'
  ev $A prompt $A-1 '"prompt":"<task-notification>done</task-notification>"' >/dev/null
  check "the harness lifts nothing"  'held $A-1 && [ -n "$(ev $A pre $A-1 "$CALL")" ]'
  ev $A prompt $A-1 '"prompt":"go on"' >/dev/null
  check "a word from the person lifts it" '! held $A-1 && [ -z "$(ev $A pre $A-1 "$CALL")" ]'
  ev $A stop $A-1 >/dev/null
  check "and the next turn finishes" '[ "$(row $A-1 state)" = done ]'
done

echo "== the words each takes"
halt codex-1; halt claude-1
# Codex 0.157.0 calls the whole answer invalid over `continue`, and runs the command.
check "codex hears no continue"      '[[ "$(ev codex pre codex-1 "$CALL")" != *continue* ]]'
check "codex: nothing after a tool"  '[ -z "$(ev codex post codex-1 "$CALL")" ]'
check "claude's turn ends"           '[[ "$(ev claude pre claude-1 "$CALL")" == *"\"continue\":false"* ]]'
check "also after a command"         '[[ "$(ev claude post claude-1 "$CALL")" == *"\"continue\":false"* ]]'
check "and its row says so"          '[ "$(says claude-1 | xargs)" = "idle Stopped" ]'
ev claude prompt claude-1 '"prompt":"go on"' >/dev/null; halt claude-1
ev claude pre claude-1 "$CALL,\"agent_id\":\"sub\"" >/dev/null
check "a subagent's end is not the session's" '[ "$(row claude-1 state)" = thinking ]'
printf '{"session_id":"claude-1","cwd":"%s"}' "$P" | node "$HOOKS/claude/lifecycle.js" end >/dev/null
check "a session that ends takes its stop along" '! held claude-1'

echo "== gemini"
gem BeforeAgent g1 '"prompt":"build it"' >/dev/null; gem BeforeAgent g2 '"prompt":"build it"' >/dev/null
check "its row says that it can be stopped" '[ "$(row g1 stops)" = true ]'
halt g1
OUT="$(gem BeforeTool g1 "$CALL")"
check "its turn ends at the next command"   '[[ "$OUT" == *"\"continue\":false"*"\"decision\":\"deny\""* ]]'
check "the row says so"                     '[ "$(says g1 | xargs)" = "idle Stopped" ]'
check "another session goes on"             '[ -z "$(gem BeforeTool g2 "$CALL")" ]'
gem AfterAgent g1 >/dev/null
check "it ends stopped, not done"           '[ "$(says g1 | xargs)" = "idle Stopped" ]'
gem BeforeAgent g1 '"prompt":"go on"' >/dev/null
check "a word from the person lifts it"     '! held g1 && [ -z "$(gem BeforeTool g1 "$CALL")" ]'
halt g1; gem SessionEnd g1 >/dev/null
check "a session that ends takes its stop along" '! held g1'

echo "== who does not claim it"
# Cursor and Antigravity never say that the person wrote, so nothing could lift a stop.
check "no other bridge says stops"  '! grep -rqE "stops: ?true" "$HOOKS/cursor" "$HOOKS/antigravity" "$HOOKS/opencode"'
ev qwen prompt q1 '"prompt":"build it"' >/dev/null
check "nor one that was not tried"  '[ "$(row q1 stops)" = - ]'

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

#!/bin/bash
# `agentbar mcp`, end to end over stdio against a throwaway AGENTBAR_HOME: the
# handshake, the tool list (every tool read-only, none that could answer anything),
# each tool's answer from fixture files, JSON-RPC errors, and the promise that a
# whole conversation leaves the state root exactly as it found it.
set -uo pipefail
cd "$(dirname "$0")/../.."
CLI="$PWD/Scripts/cli/agentbar"
HOOKS="$PWD/Scripts/hooks"
unset CLAUDE_CONFIG_DIR GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

pass=0; fail=0
check() {
  if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
}

TESTROOT="$(mktemp -d)"
TESTROOT="$(cd "$TESTROOT" && pwd -P)"
trap 'rm -rf "$TESTROOT"' EXIT
export AGENTBAR_HOME="$TESTROOT/state"
H="$AGENTBAR_HOME"
mkdir -p "$H/state.d" "$H/events.d"
NOW=$(date +%s); NOWMS=$(node -e 'console.log(Date.now())')

# --- fixtures
P="$TESTROOT/proj"
mkdir -p "$P"; (cd "$P" && git init -q && printf 'one\n' > a.txt && git add -A && git -c user.name=t -c user.email=t@t commit -qm init)
node -e 'const s=require(process.argv[1]); s.snapshot({cwd:process.argv[2],session:"s1",agent:"claude"});' "$HOOKS/snapshot.js" "$P"
printf 'two\n' >> "$P/a.txt"
node -e 'const s=require(process.argv[1]); s.snapshot({cwd:process.argv[2],session:"s1",agent:"claude",reason:"pre-shell",cmd:"rm -rf build"});' "$HOOKS/snapshot.js" "$P"

# Two live sessions (this shell's pid) that edited one file; one waits on the person.
printf '{"agent":"claude","state":"permission","label":"Bash: rm -rf build","project":"proj","cwd":"%s","pid":%s,"started":true,"started_at":%s,"ts":%s,"edits":[{"path":"%s/a.txt","ts":%s}]}' \
  "$P" $$ $((NOW-300)) "$NOW" "$P" $((NOW-60)) > "$H/state.d/live-claude.json"
printf '{"agent":"codex","state":"tool","project":"proj","cwd":"%s","pid":%s,"started":true,"ts":%s,"edits":[{"path":"%s/a.txt","ts":%s}]}' \
  "$P" $$ "$NOW" "$P" $((NOW-30)) > "$H/state.d/live-codex.json"
# A dead row: hidden from the answer, but left on disk (the server changes nothing).
printf '{"agent":"gemini","state":"tool","pid":999999,"started":true,"ts":%s}' "$NOW" > "$H/state.d/dead.json"

cat > "$H/decisions.jsonl" <<EOF
{"v":1,"ts":$((NOW-7200)),"agent":"claude","project":"proj","cwd":"$P","tool":"Bash","shape":"Bash:git","display":"Bash: git status","decision":"allow","via":"click","waited":4}
{"v":1,"ts":$((NOW-3600)),"agent":"codex","project":"proj","tool":"Bash","shape":"Bash:rm","display":"Bash: rm -rf /","decision":"deny","via":"rule","rule":"r1"}
{"v":1,"ts":$((NOW-60)),"event":"trip","shape":"trip","tool":"trip","decision":"trip","display":"loop","detail":"{\"ts\":$((NOWMS-60000)),\"kind\":\"trip\",\"wire\":\"loop\",\"session\":\"live-codex\",\"agent\":\"codex\",\"what\":\"npm test\",\"action\":\"paused\"}"}
EOF
printf '{"ts":%s,"kind":"trip","wire":"canary","session":"live-claude","agent":"claude","what":"~/.aws/credentials","action":"paused"}' "$NOWMS" > "$H/events.d/$NOWMS-1-trip.json"
printf '{"ts":%s,"kind":"stop","via":"cli","soft":2,"hard":0}' "$NOWMS" > "$H/events.d/$NOWMS-2.json"
printf '{"since":%s,"via":"tripwire:canary","frozen":[{"pid":1}]}' "$NOWMS" > "$H/paused"
cat > "$H/usage.json" <<EOF
{"v":1,"ts":$NOWMS,"providers":[{"provider":"Claude","text":"","stale":false,"asOf":$NOWMS,"windows":[{"name":"5h","usedPercent":42,"resetsAt":$((NOWMS+7200000)),"expired":false}]}]}
EOF
TODAY=$(date +%Y-%m-%d)
printf '{"v":1,"today":"%s","rows":[{"day":"%s","model":"opus","project":"proj","tokens":1000,"cost":1.5}]}' "$TODAY" "$TODAY" > "$H/cost-summary.json"

before="$(cd "$H" && find . -type f | LC_ALL=C sort | xargs shasum)"

# --- one conversation
REQS="$TESTROOT/reqs.jsonl"
cat > "$REQS" <<EOF
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_sessions","arguments":{}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_usage","arguments":{}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"recent_decisions","arguments":{"limit":5}}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"rewind_points","arguments":{"path":"$P"}}}
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"rewind_points","arguments":{}}}
{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"collisions","arguments":{}}}
{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"recent_trips","arguments":{}}}
{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"is_paused","arguments":{}}}
{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"approve","arguments":{}}}
{"jsonrpc":"2.0","id":12,"method":"resources/list"}
this is not json
{"jsonrpc":"2.0","id":13,"method":"ping"}
{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"rewind_points","arguments":{"path":"relative/dir"}}}
EOF
OUT="$TESTROOT/out.jsonl"
"$CLI" mcp < "$REQS" > "$OUT" 2> "$TESTROOT/err"
RC=$?
# r ID EXPR — evaluate EXPR against the response with that id (`r` is the message).
r() { node -e '
  const lines=require("fs").readFileSync(process.argv[1],"utf8").split("\n").filter(Boolean).map(JSON.parse);
  const id=JSON.parse(process.argv[2]); const r=lines.find(m=>m.id===id);
  const s=r&&r.result&&r.result.structuredContent;
  process.exit(eval(process.argv[3])?0:1)' "$OUT" "$1" "$2"; }

echo "== protocol"
check "exits 0 when stdin closes"             '[ "$RC" -eq 0 ]'
check "nothing on stderr"                     '[ ! -s "$TESTROOT/err" ]'
check "every stdout line is JSON-RPC"         'node -e "for (const l of require(\"fs\").readFileSync(process.argv[1],\"utf8\").split(\"\\n\").filter(Boolean)) if (JSON.parse(l).jsonrpc!==\"2.0\") process.exit(1)" "$OUT"'
check "a notification gets no answer"         '[ "$(wc -l < "$OUT" | tr -d " ")" -eq 15 ]'
check "initialize echoes the protocol"        'r 1 "r.result.protocolVersion===\"2025-06-18\" && r.result.capabilities.tools && r.result.serverInfo.name===\"agentbar\""'
check "an unknown protocol gets ours"         'printf "%s\n" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"1999-01-01\"}}" | "$CLI" mcp | grep -q "\"protocolVersion\":\"2025-06-18\""'
check "ping answers {}"                       'r 13 "JSON.stringify(r.result)===\"{}\""'
check "unknown method is -32601"              'r 12 "r.error.code===-32601"'
check "unknown tool is -32602"                'r 11 "r.error.code===-32602"'
check "bad JSON is -32700 with id null"       'r null "r.error.code===-32700"'

echo "== tools/list"
check "seven tools"                           'r 2 "r.result.tools.length===7"'
check "every tool says it only reads"         'r 2 "r.result.tools.every(t=>t.annotations.readOnlyHint===true && t.annotations.destructiveHint===false)"'
check "every tool has an object schema"       'r 2 "r.result.tools.every(t=>t.inputSchema.type===\"object\")"'
check "no tool that answers, stops or writes" 'r 2 "!r.result.tools.some(t=>/approve|deny|answer|allow|stop\$|resume|restore|rule_|setting|awake|^rewind\$/i.test(t.name))"'

echo "== tools/call"
check "list_sessions: the two live rows"      'r 3 "s.sessions.length===2"'
check "list_sessions: the waiting one first"  'r 3 "s.sessions[0].id===\"live-claude\" && s.sessions[0].waitingOnYou===true"'
check "list_sessions: the collision is named" 'r 3 "s.sessions[0].alsoEditedBy && s.sessions[0].alsoEditedBy.agent===\"Codex\""'
check "list_sessions: text content too"       'r 3 "r.result.content[0].type===\"text\" && JSON.parse(r.result.content[0].text).sessions.length===2"'
check "get_usage: the app snapshot"           'r 4 "s.providers[0].provider===\"Claude\" && s.providers[0].windows[0].usedPercent===42"'
check "get_usage: spend today"                'r 4 "s.spend.today.cost===1.5"'
check "recent_decisions: newest first"        'r 5 "s.decisions.length===2 && s.decisions[0].decision===\"deny\""'
check "recent_decisions: who answered"        'r 5 "s.decisions[0].by===\"rule\" && s.decisions[0].rule===\"r1\" && s.decisions[1].by===\"person\""'
check "recent_decisions: event rows skipped"  'r 5 "!s.decisions.some(d=>d.decision===\"trip\")"'
check "rewind_points: the project's points"   'r 6 "s.repo===\"$P\" && s.points.length===2 && s.points[0].reason===\"pre-shell\""'
check "rewind_points: the command is shown"   'r 6 "s.points[0].command===\"rm -rf build\""'
check "rewind_points: every repo"             'r 7 "s.repos.length===1 && s.repos[0].latest.reason===\"pre-shell\""'
check "rewind_points: relative path refused"  'r 14 "r.result.isError===true && s.error"'
check "collisions: one each way"              'r 8 "s.collisions.length===2 && s.collisions.every(c=>c.path===\"$P/a.txt\")"'
check "recent_trips: sealed and pending"      'r 9 "s.trips.length===2 && s.trips[0].wire===\"canary\" && !s.trips[0].sealed && s.trips[1].wire===\"loop\" && s.trips[1].sealed"'
check "recent_trips: a stop is not a trip"    'r 9 "!s.trips.some(t=>t.wire===undefined)"'
check "is_paused: paused, by whom"            'r 10 "s.paused===true && s.via===\"tripwire:canary\" && s.frozenCommands===1"'

echo "== changes nothing"
after="$(cd "$H" && find . -type f | LC_ALL=C sort | xargs shasum)"
check "the state root is byte for byte as it was" '[ "$before" = "$after" ]'
check "the dead row is still on disk"         '[ -f "$H/state.d/dead.json" ]'
check "the pause is still there"              '[ -f "$H/paused" ]'

echo "== an empty root"
EMPTY="$TESTROOT/empty"; mkdir -p "$EMPTY"
EOUT="$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_sessions"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"is_paused"}}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"recent_decisions"}}' | AGENTBAR_HOME="$EMPTY" "$CLI" mcp)"
check "no sessions is an empty list"          'echo "$EOUT" | grep -q "\"sessions\":\[\]"'
check "not paused"                            'echo "$EOUT" | grep -q "\"paused\":false"'
check "no ledger is no decisions"             'echo "$EOUT" | grep -q "\"decisions\":\[\]"'
check "an empty root stays empty"             '[ -z "$(ls -A "$EMPTY")" ]'

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

#!/bin/bash
# Tests `agentbar statusline` against throwaway HOMEs: the line it prints from a
# fixture state.d (most urgent wait first, never this session, the working count,
# the quota), NO_COLOR, a missing ~/.agentbar, the width it fits into, that it
# writes nothing and is done in time even with a stdin nobody closes — and
# --install / --uninstall / refusal / --force / --compose on a temp Claude config.
set -uo pipefail
cd "$(dirname "$0")/../.."
CLI="$PWD/Scripts/cli/agentbar"

# --install writes Claude Code's settings and honours CLAUDE_CONFIG_DIR: inherited
# from the runner's shell it would point at the runner's REAL config. A previous
# suite once rewrote the person's settings exactly that way.
unset CLAUDE_CONFIG_DIR AGENTBAR_HOME NO_COLOR COLUMNS AGENTBAR_ALLOW_CONFIG_OUTSIDE_HOME

pass=0; fail=0
check() {
  if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
}

TESTROOT="$(mktemp -d)"
trap 'rm -rf "$TESTROOT"' EXIT
HOME_SEQ=0
fresh_home() {
  HOME_SEQ=$((HOME_SEQ + 1))
  export HOME="$TESTROOT/home.$$.$HOME_SEQ"
  mkdir -p "$HOME/.agentbar/state.d" "$HOME/.agentbar/mods.d"
}
NOW=$(date +%s)
row() { # $1 file id, $2 agent, $3 state, $4 project, $5 ts offset (seconds ago), $6 pid (default: this shell)
  printf '{"agent":"%s","state":"%s","project":"%s","cwd":"/w/%s","pid":%s,"started":true,"ts":%s}' \
    "$2" "$3" "$4" "$4" "${6:-$$}" "$((NOW - ${5:-0}))" > "$HOME/.agentbar/state.d/$1.json"
}
line() { # stdin payload in $P; plain text
  printf '%s' "${P:-}" | NO_COLOR=1 COLUMNS="${COLS:-200}" node "$CLI" statusline "$@"
}
ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }
# The statusLine entry, keys sorted (install writes them sorted, as install-hooks does).
sl_json() { node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).statusLine; console.log(JSON.stringify(s, s ? Object.keys(s).sort() : undefined))' "$1"; }

# --- the line: waits most urgent first, never this session, working count, quota
fresh_home
row self-1 claude permission me 0              # this session: never reported back to itself
row codex-a codex permission api 150
row gem-b gemini question web 0
row cl-c claude thinking docs 0
row cu-d cursor tool x 0
row done-e codex done y 0
row dead-f codex permission z 0 999999         # a process that is gone
row old-g codex permission old 3600            # waiting an hour ago: not waiting now
P="{\"session_id\":\"self-1\",\"cwd\":\"/w/me\",\"rate_limits\":{\"five_hour\":{\"used_percentage\":62,\"resets_at\":$((NOW+3600))},\"seven_day\":{\"used_percentage\":20,\"resets_at\":$((NOW+86400))}}}"
OUT="$(line)"
check "line shows the waiting codex first"      '[[ "$OUT" == "▐▛█▜▌  ⏳ Codex waits 2m · api/  ⏳ Gemini asks · web/  ● 2 working  5h 38% left" ]] || { echo "  got: $OUT"; false; }'
check "line never reports this session"          '! echo "$OUT" | grep -q "me/"'
check "a dead process is not waiting"            '! echo "$OUT" | grep -q "z/"'
check "a stale wait is not waiting"              '! echo "$OUT" | grep -q "old/"'
check "statusline wrote nothing (dead row kept)" '[ -f "$HOME/.agentbar/state.d/dead-f.json" ] && [ ! -e "$HOME/.agentbar/history.jsonl" ] && [ ! -e "$HOME/.agentbar/watcher.json" ]'

# Colour by default (Claude Code reads it from a pipe), none under NO_COLOR or --no-color.
OUT="$(printf '%s' "$P" | COLUMNS=200 node "$CLI" statusline)"
check "colour by default, even into a pipe"      'echo "$OUT" | grep -q $'"'"'\x1b\['"'"
OUT="$(line)"
check "NO_COLOR prints no escapes"               '! echo "$OUT" | grep -q $'"'"'\x1b'"'"
OUT="$(printf '%s' "$P" | COLUMNS=200 node "$CLI" statusline --no-color)"
check "--no-color prints no escapes"             '! echo "$OUT" | grep -q $'"'"'\x1b'"'"

# Self-exclusion without a session id: a Claude row in the same directory is this one.
P='{"cwd":"/w/me"}'
OUT="$(line)"
check "no session id: same-cwd claude row is self" '! echo "$OUT" | grep -q "me/"'

# Narrow: Clawd goes first, then quota, then the working count, then the waits after
# the first; the first is cut, never dropped.
P="{\"session_id\":\"self-1\"}"
OUT="$(COLS=44 line)"
check "narrow: first wait kept, the rest counted" '[[ "$OUT" == "⏳ Codex waits 2m · api/  +1 waiting" ]] || { echo "  got: $OUT"; false; }'
OUT="$(COLS=20 line)"
check "very narrow: the first wait cut"          '[[ "$OUT" == "⏳ Codex waits …" ]] || { echo "  got: $OUT"; false; }'

# Quota from the Claude Code mod's sidecar when the payload carries none; a window
# past its reset says nothing.
fresh_home
printf '{"v":1,"rate_limits":[{"kind":"five_hour","percent_used":97,"resets_at":"2099-01-01T00:00:00.000Z"},{"kind":"seven_day","percent_used":99,"resets_at":"2000-01-01T00:00:00.000Z"}]}' > "$HOME/.agentbar/mods.d/x.json"
P='{"session_id":"s"}'
OUT="$(line)"
check "quota read from mods.d, rolled window left out" '[[ "$OUT" == "▐▛█▜▌  5h 3% left" ]] || { echo "  got: $OUT"; false; }'
printf '{not json' > "$HOME/.agentbar/mods.d/x.json"
OUT="$(line)"
check "a torn mods.d file is no news"            '[[ "$OUT" == "▐▛█▜▌" ]] || { echo "  got: $OUT"; false; }'

# A held Claude session (mods.d `held`, the row not moved since) waits on you.
row other claude tool lib 30
printf '{"v":1,"held":{"tool":"Bash","since":%s}}' "$((NOW - 10))" > "$HOME/.agentbar/mods.d/other.json"
OUT="$(line)"
check "a held claude session waits"              'echo "$OUT" | grep -q "⏳ Claude holds a command · lib/"'

# --- no ~/.agentbar, garbage on stdin, no stdin at all: one empty line, exit 0
fresh_home
rm -rf "$HOME/.agentbar"
OUT="$(P='{"session_id":"s"}' line; echo "rc=$?")"
check "missing ~/.agentbar prints an empty line" '[ "$OUT" = $'"'"'\nrc=0'"'"' ]'
fresh_home
OUT="$(P='not json at all' line; echo "rc=$?")"
check "garbage stdin still prints, exit 0"       '[ "$OUT" = $'"'"'▐▛█▜▌\nrc=0'"'"' ]'
OUT="$(NO_COLOR=1 node "$CLI" statusline < /dev/null; echo "rc=$?")"
check "no stdin still prints, exit 0"            '[ "$OUT" = $'"'"'▐▛█▜▌\nrc=0'"'"' ]'

# A stdin nobody closes is not waited for: printed and gone well inside a second.
(sleep 2) | { T0=$(ms); NO_COLOR=1 node "$CLI" statusline > "$TESTROOT/out"; T1=$(ms); echo $((T1 - T0)) > "$TESTROOT/took"; }
TOOK=$(cat "$TESTROOT/took")
check "an open stdin is not waited for (<1s)"    '[ "$TOOK" -lt 1000 ] && [ "$(cat "$TESTROOT/out")" = "▐▛█▜▌" ] || { echo "  took $TOOK ms"; false; }'

# --- --compose: the previous line kept, ours after it
fresh_home
row codex-a codex permission api 0
P='{"session_id":"s"}'
OUT="$(line --compose 'cat >/dev/null; printf "my line\n"')"
check "compose appends to the person's line"     '[[ "$OUT" == "my line  ▐▛█▜▌  ⏳ Codex waits · api/" ]] || { echo "  got: $OUT"; false; }'
OUT="$(line --compose 'grep -o "\"session_id\":\"[a-z]*\""')"
check "compose hands the payload on"             'echo "$OUT" | grep -q "\"session_id\":\"s\"  ▐▛█▜▌"'
OUT="$(line --compose 'exit 3')"
check "compose: a failing line still gets ours"  '[[ "$OUT" == "▐▛█▜▌  ⏳ Codex waits · api/" ]] || { echo "  got: $OUT"; false; }'

# --- --install / --uninstall on a temp config dir
fresh_home
mkdir -p "$HOME/.claude"
S="$HOME/.claude/settings.json"
printf '{"model":"opus"}\n' > "$S"
"$CLI" statusline --install > "$TESTROOT/out" 2>&1; RC=$?
check "install exits 0"                          '[ $RC -eq 0 ]'
check "install writes a statusLine"              'node -e "const s=require(process.argv[1]).statusLine; process.exit(s.type===\"command\" && / statusline$/.test(s.command) && s.refreshInterval===10 ? 0 : 1)" "$S"'
check "install keeps the person's keys"          'grep -q "\"model\": \"opus\"" "$S"'
check "install keeps a backup"                   'ls "$HOME/.claude/" | grep -q "settings.json.agentbar-bak-"'
check "install prints the diff"                  'grep -q "^+.*statusLine" "$TESTROOT/out"'
CMD="$(node -e 'console.log(require(process.argv[1]).statusLine.command)' "$S")"
row codex-a codex permission api 0
OUT="$(printf '{"session_id":"s"}' | NO_COLOR=1 sh -c "$CMD")"
check "the installed command runs"               '[[ "$OUT" == "▐▛█▜▌  ⏳ Codex waits · api/" ]] || { echo "  got: $OUT"; false; }'
BEFORE="$(cat "$S")"
"$CLI" statusline --install >/dev/null 2>&1
check "install again changes nothing"            '[ "$(cat "$S")" = "$BEFORE" ]'
"$CLI" statusline --uninstall >/dev/null 2>&1; RC=$?
check "uninstall exits 0"                        '[ $RC -eq 0 ]'
check "uninstall removes the statusLine"         '! grep -q statusLine "$S" && grep -q "\"model\": \"opus\"" "$S"'

# Someone else's line: refused, then --force replaces it, uninstall then removes it.
printf '{"statusLine":{"type":"command","command":"~/bin/my-line.sh","padding":1}}\n' > "$S"
"$CLI" statusline --install > "$TESTROOT/out" 2>&1; RC=$?
check "a different statusLine is refused"        '[ $RC -eq 1 ] && grep -q "my-line.sh" "$S" && grep -q "refused" "$TESTROOT/out"'
check "refusal names --force and --compose"      'grep -q -- "--force" "$TESTROOT/out" && grep -q -- "--compose" "$TESTROOT/out"'
"$CLI" statusline --install --force >/dev/null 2>&1; RC=$?
check "--force replaces it"                      '[ $RC -eq 0 ] && ! grep -q "my-line.sh" "$S" && grep -q " statusline" "$S"'
"$CLI" statusline --uninstall >/dev/null 2>&1
check "uninstall after --force removes it"       '! grep -q statusLine "$S"'

# --compose keeps the person's line inside ours and gives it back whole on uninstall.
# A single quote in it, because ours wraps it in single quotes.
node -e 'require("fs").writeFileSync(process.argv[1], JSON.stringify({statusLine: {type: "command", command: "echo \"it'"'"'s mine\"", padding: 1}}) + "\n")' "$S"
ORIG="$(sl_json "$S")"
"$CLI" statusline --install --compose >/dev/null 2>&1; RC=$?
check "--compose installs"                       '[ $RC -eq 0 ] && grep -q -- "--compose" "$S" && grep -q "\"padding\": 1" "$S"'
CMD="$(node -e 'console.log(require(process.argv[1]).statusLine.command)' "$S")"
OUT="$(printf '{"session_id":"s"}' | NO_COLOR=1 sh -c "$CMD")"
check "the composed command runs both"           '[[ "$OUT" == "it'"'"'s mine  ▐▛█▜▌  ⏳ Codex waits · api/" ]] || { echo "  got: $OUT"; false; }'
"$CLI" statusline --uninstall >/dev/null 2>&1
AFTER="$(sl_json "$S")"
check "uninstall gives the composed line back"   '[ "$AFTER" = "$ORIG" ] || { echo "  was: $ORIG"; echo "  now: $AFTER"; false; }'
"$CLI" statusline --uninstall > "$TESTROOT/out" 2>&1
check "uninstall leaves a line not ours alone"   'grep -q "not ours" "$TESTROOT/out" && [ "$(sl_json "$S")" = "$ORIG" ]'

# An unparseable settings file is never rewritten.
printf '{ "a": 1, // comment\n}\n' > "$S"
cp "$S" "$TESTROOT/orig"
"$CLI" statusline --install >/dev/null 2>&1; RC=$?
check "an unparseable config is left untouched"  '[ $RC -eq 1 ] && cmp -s "$S" "$TESTROOT/orig"'
"$CLI" statusline --install --force --compose >/dev/null 2>&1; RC=$?
check "--force with --compose is refused"        '[ $RC -eq 2 ]'

# CLAUDE_CONFIG_DIR is honoured the way install-hooks honours it: inside HOME it is
# wired; outside HOME it is skipped and named.
fresh_home
mkdir -p "$HOME/.claude-work"
CLAUDE_CONFIG_DIR="$HOME/.claude-work" "$CLI" statusline --install >/dev/null 2>&1; RC=$?
check "CLAUDE_CONFIG_DIR inside HOME is wired"   '[ $RC -eq 0 ] && grep -q " statusline" "$HOME/.claude-work/settings.json"'
CLAUDE_CONFIG_DIR="$HOME/.claude-work" "$CLI" statusline --uninstall >/dev/null 2>&1
check "...and unwired"                           '! grep -q statusLine "$HOME/.claude-work/settings.json"'
mkdir -p "$TESTROOT/elsewhere"
CLAUDE_CONFIG_DIR="$TESTROOT/elsewhere" "$CLI" statusline --install > "$TESTROOT/out" 2>&1
check "CLAUDE_CONFIG_DIR outside HOME is skipped" '[ ! -e "$TESTROOT/elsewhere/settings.json" ] && grep -q "outside HOME" "$TESTROOT/out"'
fresh_home
"$CLI" statusline --install >/dev/null 2>&1; RC=$?
check "no Claude config dir: nothing written"    '[ $RC -eq 1 ] && [ ! -e "$HOME/.claude" ]'
AGENTBAR_HOME="$TESTROOT/ab" "$CLI" statusline --install >/dev/null 2>&1; RC=$?
check "refused under a custom AGENTBAR_HOME"     '[ $RC -eq 2 ]'

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

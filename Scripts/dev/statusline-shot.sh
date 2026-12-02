#!/bin/bash
# docs/assets/statusline.png: `agentbar statusline` run over a fixture state.d in a
# throwaway HOME, drawn under a Claude Code-style prompt (statusline-shot.swift).
# macOS only (AppKit). Usage: Scripts/dev/statusline-shot.sh [out.png]
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="${1:-docs/assets/statusline.png}"
unset CLAUDE_CONFIG_DIR AGENTBAR_HOME NO_COLOR
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export HOME="$T"
S="$HOME/.agentbar/state.d"
mkdir -p "$S"
NOW=$(date +%s)
row() { # id agent state project seconds-ago
  printf '{"agent":"%s","state":"%s","project":"%s","pid":%s,"started":true,"ts":%s}' \
    "$2" "$3" "$4" "$$" "$((NOW - $5))" > "$S/$1.json"
}
row this claude thinking parser 0      # the session the line is drawn in: never listed
row cx codex permission api 130
row gm gemini question web 20
row c2 claude tool docs 5
row cu cursor thinking ios 8
P="{\"session_id\":\"this\",\"rate_limits\":{\"five_hour\":{\"used_percentage\":62,\"resets_at\":$((NOW + 5400))},\"seven_day\":{\"used_percentage\":31,\"resets_at\":$((NOW + 300000))}}}"
printf '%s' "$P" | COLUMNS=100 node Scripts/cli/agentbar statusline > "$T/line.ansi"
swift Scripts/dev/statusline-shot.swift "$OUT" < "$T/line.ansi"

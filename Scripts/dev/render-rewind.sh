#!/bin/bash
# Builds a demo project with real rewind points (a turn, an edit, a risky command,
# a deletion), then renders the hero row and the Rewind page from it:
#   Scripts/dev/render-rewind.sh <outDir>
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="${1:-.}"; mkdir -p "$OUT"
WORK="$(mktemp -d)"; WORK="$(cd "$WORK" && pwd -P)"
trap 'node -e "require(\"fs\").rmSync(process.argv[1],{recursive:true,force:true})" "$WORK"' EXIT
export AGENTBAR_HOME="$WORK/state"
mkdir -p "$AGENTBAR_HOME/hooks"
cp -R Scripts/hooks/. "$AGENTBAR_HOME/hooks/"
P="$WORK/parser"; mkdir -p "$P/src"
for f in tokenizer lexer cache ast; do seq 1 40 | sed "s/^/line /" > "$P/src/$f.ts"; done
(cd "$P" && git init -q && git add -A && git -c user.name=d -c user.email=d@d commit -qm init)
hook() { printf '%s' "$2" | node Scripts/hooks/claude/update.js "$1"; }
hook prompt '{"session_id":"demo1","cwd":"'"$P"'","prompt":"tidy up"}'; sleep 1
seq 1 30 | sed 's/^/new /' >> "$P/src/tokenizer.ts"
hook pre '{"session_id":"demo1","cwd":"'"$P"'","tool_name":"Bash","tool_input":{"command":"rm src/cache.ts && git push origin main"}}'
node -e 'require("fs").rmSync(process.argv[1])' "$P/src/cache.ts"
hook pre '{"session_id":"demo1","cwd":"'"$P"'","tool_name":"Bash","tool_input":{"command":"sed -i.bak s/line/row/ src/lexer.ts"}}'
sed -i.bak 's/line/row/' "$P/src/lexer.ts"
swiftc -target arm64-apple-macos12.0 $(find Sources/AgentBar -name "*.swift" ! -name "main.swift") \
  Scripts/dev/render-rewind.swift -o "$WORK/render-rewind" 2>&1 | grep -E "error" || true
DEMO_PROJECT="$P" "$WORK/render-rewind" "$OUT"

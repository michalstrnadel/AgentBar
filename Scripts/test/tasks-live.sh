#!/bin/bash
# Tasks in line, all the way, with a script for an agent: one starts in the background, the next
# waits for it, a prompt follows in the same session, and a restart in the middle repeats nothing.
# In a folder of its own, no agent of yours is touched and no window opens. Not in CI: it takes a
# while. Build the tests first: swift build --build-tests
set -uo pipefail
cd "$(dirname "$0")/../.."
home="$(mktemp -d /tmp/agentbar-tasks.XXXXXX)"  # short: a desk's socket has to fit in 104 bytes
export AGENTBAR_HOME="$home/state"
mkdir -p "$AGENTBAR_HOME/state.d" "$home/bin" "$home/repo"
repo="$(cd "$home/repo" && pwd -P)"
( cd "$repo" && git init -q && echo one > a.txt && git add . && git -c user.name=t -c user.email=t@t commit -qm one )
for d in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin /usr/bin; do
  [ -x "$d/qwen" ] && { echo "SKIP this Mac has a real qwen in $d, which would be started"; exit 2; }
done
cat > "$home/bin/qwen" <<'AGENT'
#!/bin/bash
# Says what a hook would, takes a moment over each prompt, and reads the next one.
row() { printf '{"agent":"qwen","sessionId":"q%s","state":"%s","started":true,"project":"repo","cwd":"%s","pid":%s,"ts":%s,"prompt":"%s","recap":"%s"}' \
  $$ "$1" "$PWD" $$ "$(date +%s)" "$2" "${3:-}" > "$AGENTBAR_HOME/state.d/q$$.tmp"; mv "$AGENTBAR_HOME/state.d/q$$.tmp" "$AGENTBAR_HOME/state.d/q$$.json"; }
turn() { echo "$1" >> "$AGENTBAR_HOME/took.txt"; row thinking "$1"; sleep 3; row done "$1" "Did $1"; echo "Did $1"; }
for a in "$@"; do case "$a" in --prompt-interactive=*) turn "${a#*=}" ;; esac; done
while read -r line; do line="${line//$'\e[200~'/}"; line="${line//$'\e[201~'/}"; [ -n "$line" ] && turn "$line"; done
AGENT
chmod +x "$home/bin/qwen"
# A session that was here once, so that the folder is one AgentBar offers.
printf '{"agent":"qwen","sessionId":"old","state":"idle","started":true,"project":"repo","cwd":"%s","ts":%s}' "$repo" "$(date +%s)" > "$AGENTBAR_HOME/state.d/old.json"
PATH="$home/bin:$PATH" AGENTBAR_TASKS_TEST=1 AGENTBAR_TASKS_REPO="$repo" \
  swift test --skip-build --filter TaskQueueLiveTests 2>&1 | grep -vE "^\[|^Build|Library|Target"; code=${PIPESTATUS[0]}
echo "state: $home"; exit "$code"

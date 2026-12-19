#!/bin/bash
# `agentbar lane`, in a throwaway repository and state root: the dry run creates
# nothing; --yes adds exactly one worktree and one branch beside the repo, from HEAD;
# the original checkout — files, index, status, every other ref, stashes — is
# byte-for-byte what it was; a second lane takes the next name; a repository with no
# commit and an unknown session are refused without touching anything.
set -uo pipefail
cd "$(dirname "$0")/../.."
CLI="$PWD/Scripts/cli/agentbar"
unset CLAUDE_CONFIG_DIR

pass=0; fail=0
check() {
  if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
}
TESTROOT="$(mktemp -d)"; TESTROOT="$(cd "$TESTROOT" && pwd -P)"
trap 'rm -rf "$TESTROOT"' EXIT
export AGENTBAR_HOME="$TESTROOT/state"
mkdir -p "$AGENTBAR_HOME/state.d"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
G() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }

R="$TESTROOT/webshop"
mkdir -p "$R/src"
G -C "$R" init -q
echo one > "$R/src/auth.ts"; echo hi > "$R/README.md"
G -C "$R" add . && G -C "$R" commit -qm first
G -C "$R" branch feature
G -C "$R" tag v1
echo two >> "$R/src/auth.ts"; G -C "$R" stash -q          # a stash to keep
echo three >> "$R/src/auth.ts"                             # uncommitted, both agents'
echo staged > "$R/staged.txt"; G -C "$R" add staged.txt     # staged
echo loose > "$R/notes.md"                                  # untracked
HEAD="$(G -C "$R" rev-parse HEAD)"

fingerprint() {
  ( cd "$R" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs shasum
    G -C "$R" status --porcelain
    G -C "$R" for-each-ref --format='%(refname) %(objectname)' | grep -v '^refs/heads/lane/'
    G -C "$R" stash list --format='%H'
    G -C "$R" rev-parse HEAD
    shasum < "$R/.git/index"
    cat "$R/.git/HEAD" )
}
BEFORE="$(fingerprint)"

NOW=$(date +%s)
row() {  # id cwd [agent]
  cat > "$AGENTBAR_HOME/state.d/$1.json" <<JSON
{"agent":"${3:-claude}","state":"tool","started":true,"ts":$NOW,"project":"webshop","cwd":"$2",
 "edits":[{"path":"$R/README.md","ts":$((NOW-60))},{"path":"$R/src/auth.ts","ts":$((NOW-10))},{"path":"/etc/hosts","ts":$NOW}]}
JSON
}
row "3f2a91c4-77b0-4e0e-9a51-000000000001" "$R/src"

out="$(node "$CLI" lane 3f2a --json)"
field() { node -e "const o=JSON.parse(process.argv[1]); const v=o[process.argv[2]]; console.log(Array.isArray(v)?v.join(','):v)" "$out" "$1"; }
check "dry run plans the sibling lanes folder" '[ "$(field path)" = "$TESTROOT/webshop-lanes/claude-3f2a91" ]'
check "dry run plans the lane branch" '[ "$(field branch)" = "lane/claude-3f2a91" ]'
check "dry run lists the session's files in the repo, newest first" '[ "$(field files)" = "src/auth.ts,README.md" ]'
check "dry run says it created nothing" '[ "$(field created)" = "false" ]'
check "dry run creates nothing" '[ ! -e "$TESTROOT/webshop-lanes" ] && ! G -C "$R" show-ref --quiet --verify refs/heads/lane/claude-3f2a91'
check "dry run leaves the checkout as it was" '[ "$(fingerprint)" = "$BEFORE" ]'

node "$CLI" lane 3f2a91c4 --yes >/dev/null; rc=$?
L="$TESTROOT/webshop-lanes/claude-3f2a91"
check "--yes exits 0" '[ $rc -eq 0 ]'
check "the worktree exists, registered with git" 'G -C "$R" worktree list --porcelain | grep -qx "worktree $L"'
check "it is on the new branch, at HEAD" '[ "$(G -C "$L" rev-parse --abbrev-ref HEAD)" = "lane/claude-3f2a91" ] && [ "$(G -C "$L" rev-parse HEAD)" = "$HEAD" ]'
check "it holds the committed files, not the uncommitted work" '[ "$(cat "$L/src/auth.ts")" = "one" ] && [ ! -e "$L/notes.md" ] && [ ! -e "$L/staged.txt" ]'
check "the original checkout is unchanged (files, index, status, refs, stash, HEAD)" '[ "$(fingerprint)" = "$BEFORE" ]'
check "exactly one branch was added" '[ "$(G -C "$R" for-each-ref --format="%(refname)" refs/heads/lane/ | wc -l | tr -d " ")" = 1 ]'

node "$CLI" lane 3f2a91c4 --yes >/dev/null
check "a second lane takes the next name" '[ -d "$TESTROOT/webshop-lanes/claude-3f2a91-2" ] && G -C "$R" show-ref --quiet --verify refs/heads/lane/claude-3f2a91-2'
check "still nothing changed in the checkout" '[ "$(fingerprint)" = "$BEFORE" ]'

# A session working inside a lane gets its lane beside it, not nested.
row "codex000-1" "$L" codex
out="$(node "$CLI" lane codex000-1 --json)"
check "a lane of a lane goes beside it" '[ "$(field path)" = "$TESTROOT/webshop-lanes/codex-codex0" ]'

# Refusals.
E="$TESTROOT/empty"; mkdir -p "$E"; G -C "$E" init -q
row "emptyrepo-1" "$E"
node "$CLI" lane emptyrepo-1 --yes >/dev/null 2>&1; rc=$?
check "a repository with no commit is refused" '[ $rc -ne 0 ] && [ ! -e "$TESTROOT/empty-lanes" ]'
node "$CLI" lane nobody --yes >/dev/null 2>&1; rc=$?
check "an unknown session is refused" '[ $rc -ne 0 ]'
row "dup-a" "$R"; row "dup-b" "$R"
node "$CLI" lane dup --yes >/dev/null 2>&1; rc=$?
check "an ambiguous prefix is refused" '[ $rc -eq 2 ]'
node "$CLI" lane >/dev/null 2>&1; rc=$?
check "no session id is a usage error" '[ $rc -eq 2 ]'
check "after all that, the checkout is still unchanged" '[ "$(fingerprint)" = "$BEFORE" ]'

echo "$pass passed, $fail failed"
[ $fail -eq 0 ]

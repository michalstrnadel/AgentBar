#!/bin/bash
# Rewind, end to end, in throwaway directories: a turn's point, a bounded point
# before a destructive shell command (through the real Claude hook), the tape and
# its redaction, a restore that is byte-identical, the project's own .git left
# untouched, ignored files untouched, the undo of an undo, a symlink that would
# carry a write out of the project refused, two sessions and --only-session,
# commands no restore can take back, and the CLI's verbs over all of it.
set -uo pipefail
cd "$(dirname "$0")/../.."
HOOKS="$PWD/Scripts/hooks"
CLI="$PWD/Scripts/cli/agentbar"
unset CLAUDE_CONFIG_DIR GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

pass=0; fail=0
check() {
  if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
}

TESTROOT="$(mktemp -d)"
TESTROOT="$(cd "$TESTROOT" && pwd -P)"
trap 'rm -rf "$TESTROOT"' EXIT
export AGENTBAR_HOME="$TESTROOT/state"
mkdir -p "$AGENTBAR_HOME/state.d"
P="$TESTROOT/proj"

# Deletes through node, never through the shell: the point is what the hook saw.
nuke() { node -e 'require("fs").rmSync(process.argv[1], { recursive: true, force: true })' "$1"; }
tree_hash() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs shasum | shasum | cut -d" " -f1); }
dotgit_hash() { (cd "$1" && find .git -type f | LC_ALL=C sort | xargs shasum | shasum | cut -d" " -f1); }
hook() { # $1 verb, $2 session, $3 json extra (tool fields); cwd = $CWD or $P
  printf '{"session_id":"%s","cwd":"%s"%s}' "$2" "${CWD:-$P}" "${3:-}" | node "$HOOKS/claude/update.js" "$1"
}
bash_pre() { hook pre "$1" ",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(node -e 'console.log(JSON.stringify(process.argv[1]))' "$2")}"; }
snap() { node "$HOOKS/snapshot.js" "$@"; }
js() { node -e "const s=require('$HOOKS/snapshot.js'); $1"; }
field() { node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s);console.log(eval(process.argv[1]))})' "$1"; }
npoints() { snap points "$P" | field 'o.points.length'; }
# A turn snapshot runs in a detached child; the count alone cannot tell it finished,
# because a turn over an unchanged tree adds no point. On a slow runner the child then
# lands in the middle of the next step. So wait for the child too.
busy() { ps -axo command= | grep -F "snapshot.js run" | grep -F "$P" | grep -vq grep; }
wait_points() { # until the detached turn snapshot has landed: $1 = expected count
  for _ in $(seq 1 100); do
    if [ "$(npoints)" -ge "$1" ] && ! busy; then return 0; fi
    sleep 0.1
  done; return 1
}
no_store() { [ -z "$(ls "$AGENTBAR_HOME/snapshots" 2>/dev/null | grep -v '^\.key$')" ]; }

mkdir -p "$P/src/deep"
cd "$P"
git init -q
printf 'one\n' > src/a.txt; printf 'two\n' > src/b.txt; printf 'three\n' > src/deep/c.txt
printf '.env\n' > .gitignore; printf 'SECRET=1\n' > .env
git add -A && git -c user.name=t -c user.email=t@t commit -qm init
cd - >/dev/null

echo "== the risky table and redaction"
check "rm -rf is risky"                 "js 'process.exit(s.isRisky(\"rm -rf src\")?0:1)'"
check "a chain hides a risky tail"      "js 'process.exit(s.isRisky(\"npm test && git reset --hard\")?0:1)'"
check "sed -i is risky, sed is not"     "js 'process.exit(s.isRisky(\"sed -i s/a/b/ f\") && !s.isRisky(\"sed s/a/b/ f\")?0:1)'"
check "a redirect that replaces a file" "js 'process.exit(s.isRisky(\"echo x > f.txt\") && !s.isRisky(\"ls 2>/dev/null\") && !s.isRisky(\"echo x >> log\")?0:1)'"
check "sudo and env are a hat"          "js 'process.exit(s.isRisky(\"FOO=1 sudo rm f\")?0:1)'"
check "git status is not risky"         "js 'process.exit(!s.isRisky(\"git status && ls -la\")?0:1)'"
check "npm install is, npm test is not" "js 'process.exit(s.isRisky(\"npm install left-pad\") && !s.isRisky(\"npm test\")?0:1)'"
check "npx rimraf and trash are risky"  "js 'process.exit(s.isRisky(\"npx rimraf dist\") && s.isRisky(\"pnpm dlx rimraf dist\") && s.isRisky(\"bunx rimraf dist\") && s.isRisky(\"trash src\")?0:1)'"
check "npx eslint is not risky"         "js 'process.exit(!s.isRisky(\"npx eslint .\") && !s.isRisky(\"pnpm dlx create-vite\")?0:1)'"
check "pnpm add is still risky"         "js 'process.exit(s.isRisky(\"pnpm add left-pad\") && !s.isRisky(\"pnpm test\")?0:1)'"
check "Stripe and GitLab keys redacted" "js 'const k=\"sk_\"+\"live_\"+\"a1B2c3D4e5F6g7H8i9J0\", g=\"glp\"+\"at-\"+\"x1Y2z3A4b5C6d7E8f9G0\"; const r=s.redact(\"echo \"+k+\" \"+g); process.exit(!r.includes(k) && !r.includes(g)?0:1)'"
check "a webhook token is redacted"     "js 'const t=\"Xy7\"+\"Zq9Lm2Np4\"; const r=s.redact(\"curl https://hooks.slack.com/services/T01/B02/\"+t+\" https://discord.com/api/webhooks/123/\"+t); process.exit(!r.includes(t) && r.includes(\"hooks.slack.com/services/T01/B02/\")?0:1)'"
check "a bearer token is redacted"      "js 'const r=s.redact(\"curl -H Authorization:Bearer abcdefgh12345678 x\"); process.exit(!r.includes(\"abcdefgh12345678\") && r.includes(\"[secret:\")?0:1)'"
check "password= is redacted"           "js 'process.exit(!s.redact(\"PGPASSWORD=hunter22 psql\").includes(\"hunter22\")?0:1)'"
# Assembled at run time so the source never holds something shaped like a real key.
check "a cloud key id is redacted"      "js 'const k=\"AK\"+\"IA\"+\"ABCDEFGHIJKLMNOP\"; process.exit(!s.redact(\"aws --key \"+k).includes(k)?0:1)'"
check "a commit id is not a secret"     "js 'const id=\"0123456789abcdef0123456789abcdef01234567\"; process.exit(s.redact(\"git show \"+id).includes(id)?0:1)'"
check "the same secret, the same mark"  "js 'const a=s.redact(\"token=zzzsecretzzz\"), b=s.redact(\"x token=zzzsecretzzz\"); process.exit(a.split(\"=\")[1]===b.split(\"=\")[1]?0:1)'"
check "git push cannot be undone"       "js 'process.exit(s.external(\"git push origin main\").length===1 && s.external(\"git status\").length===0?0:1)'"

echo "== capture through the Claude hook"
DOTGIT_BEFORE=$(dotgit_hash "$P")
TREE0=$(tree_hash "$P")
hook prompt s1 ',"prompt":"tidy up"'
check "a turn makes a point (detached)" "wait_points 1"
check "the snapshot store is private"   "[ \"\$(stat -f %Lp \"$AGENTBAR_HOME/snapshots\" 2>/dev/null || stat -c %a \"$AGENTBAR_HOME/snapshots\")\" = 700 ]"
printf 'one more\n' >> "$P/src/a.txt"; printf 'new\n' > "$P/src/new.txt"
TREE1=$(tree_hash "$P")
ms() { perl -MTime::HiRes=time -e 'printf "%d", time*1000'; }
start=$(ms)
bash_pre s1 'rm -rf src && curl -H "Authorization: Bearer abcdefgh12345678" https://example.invalid'
elapsed=$(( $(ms) - start ))
echo "     pre-shell hook took ${elapsed} ms (node start included)"
check "the pre hook stays within budget" "[ $elapsed -lt 1500 ]"
nuke "$P/src"; printf 'junk\n' > "$P/junk.txt"
TAPE="$(ls "$AGENTBAR_HOME"/snapshots/*.tape)"
check "the tape has the command"        "grep -q 'rm -rf src' \"$TAPE\""
check "the tape never has the token"    "! grep -q abcdefgh12345678 \"$TAPE\""
check "the risky command was protected" "grep -q '\"protected\":true' \"$TAPE\""
check "the project's .git is untouched" "[ \"\$(dotgit_hash \"$P\")\" = \"$DOTGIT_BEFORE\" ]"
bash_pre s1 'ls -la'
check "a plain command adds no point"   "[ \"\$(npoints)\" -eq 2 ]"

echo "== changes this turn"
CH=$(snap changes "$P" s1)
check "changes count the turn's files"  "echo '$CH' | grep -q '\"files\":[1-9]'"

echo "== restore"
PRE=$(snap points "$P" | field 'o.points.find(x=>x.reason==="pre-shell").id')
TURN=$(snap points "$P" | field 'o.points.find(x=>x.reason==="turn").id')
DRY=$(snap restore "$P" "{\"to\":\"$PRE\",\"dryRun\":true}")
check "a dry run changes nothing"       "[ -f \"$P/junk.txt\" ] && [ ! -d \"$P/src\" ]"
check "a dry run lists what it would do" "echo '$DRY' | grep -q 'junk.txt'"
check "a dry run flags the curl"        "echo '$DRY' | grep -q 'Talked to a server'"
printf '{"agent":"claude","state":"working","cwd":"%s"}' "$P" > "$AGENTBAR_HOME/state.d/s1.json"
check "refused while a tool runs"       "printf '{\"agent\":\"claude\",\"state\":\"tool\",\"cwd\":\"%s\"}' \"$P\" > \"$AGENTBAR_HOME/state.d/s1.json\"; snap restore \"$P\" '{\"to\":\"$PRE\"}' | grep -q 'still working'"
check "refused while an agent works"    "snap restore \"$P\" '{\"to\":\"$PRE\"}' | grep -q 'still working'"
nuke "$AGENTBAR_HOME/state.d/s1.json"
OUT=$(snap restore "$P" "{\"to\":\"$PRE\"}")
check "the restore says ok"             "echo '$OUT' | grep -q '\"ok\":true'"
check "byte-identical to before the rm" "[ \"\$(tree_hash \"$P\")\" = \"$TREE1\" ]"
check "the added file is gone"          "[ ! -e \"$P/junk.txt\" ]"
check ".env (ignored) is untouched"     "grep -q SECRET=1 \"$P/.env\""
check "the project's .git still untouched" "[ \"\$(dotgit_hash \"$P\")\" = \"$DOTGIT_BEFORE\" ]"
check "a rewind event for the ledger"   "grep -q '\"kind\":\"rewind\"' \"$AGENTBAR_HOME\"/events.d/*.json"
BEFORE=$(echo "$OUT" | field 'o.before')
snap restore "$P" "{\"to\":\"$BEFORE\"}" >/dev/null
check "the undo of the undo"            "[ -f \"$P/junk.txt\" ] && [ ! -d \"$P/src\" ]"
snap restore "$P" "{\"to\":\"$TURN\"}" >/dev/null
check "back to the turn's start"        "[ \"\$(tree_hash \"$P\")\" = \"$TREE0\" ]"

echo "== a symlink out of the project"
OUTSIDE="$TESTROOT/outside"; mkdir -p "$OUTSIDE"
N=$(npoints); hook prompt s1 ',"prompt":"x"'; wait_points $((N)) >/dev/null
SAFE=$(snap points "$P" | field 'o.points[0].id')
nuke "$P/src/deep"; ln -s "$OUTSIDE" "$P/src/deep"
R=$(snap restore "$P" "{\"to\":\"$SAFE\",\"force\":true}")
check "a write through the link is refused" "echo '$R' | grep -q 'src/deep/c.txt' && [ ! -e \"$OUTSIDE/c.txt\" ]"
nuke "$P/src/deep"; snap restore "$P" "{\"to\":\"$SAFE\",\"force\":true}" >/dev/null
check "and restored once the link is gone" "[ -f \"$P/src/deep/c.txt\" ]"

echo "== two sessions"
N=$(npoints); hook prompt s1 ',"prompt":"a"'; wait_points $((N)) >/dev/null; sleep 0.3
printf 's1 was here\n' >> "$P/src/a.txt"
bash_pre s1 'sed -i.bak s/x/y/ src/a.txt'
BASE=$(snap points "$P" | field 'o.points.find(p=>p.reason==="pre-shell"&&p.session==="s1").id')
N=$(npoints); hook prompt s2 ',"prompt":"b"'; wait_points $((N+1)) >/dev/null
printf 's2 was here\n' >> "$P/src/b.txt"
bash_pre s2 'mv src/b.txt src/b2.txt'; mv "$P/src/b.txt" "$P/src/b2.txt"
bash_pre s2 'rm -f nothing'
DRY=$(snap restore "$P" "{\"to\":\"$BASE\",\"dryRun\":true}")
check "the dry run names the other session" "echo '$DRY' | grep -q '\"id\":\"s2\"'"
snap restore "$P" "{\"to\":\"$BASE\",\"onlySession\":\"s2\",\"force\":true}" >/dev/null
check "--only-session undoes s2 only"   "[ -f \"$P/src/b.txt\" ] && [ ! -e \"$P/src/b2.txt\" ] && grep -q 's1 was here' \"$P/src/a.txt\""

echo "== the lines of one file"
seq 1 40 > "$P/src/long.txt"; seq 1 30 | sed 's/^/row /' > "$P/src/old name.txt"; printf 'a\0b' > "$P/bin.dat"; printf 'gone\n' > "$P/src/gone.txt"
printf 'x\n' > "$P/src/key.txt"; printf 'one' > "$P/src/tail.txt"
N=$(npoints); hook prompt s5 ',"prompt":"e"'; wait_points $((N+1)) >/dev/null
sed -i.bak -e '2s/.*/two/' -e '39s/.*/-- not a header/' "$P/src/long.txt"; mv "$P/src/long.txt.bak" "$P/src/new.txt"
mv "$P/src/old name.txt" "$P/src/new name.txt"; printf 'a\0c' > "$P/bin.dat"; unlink "$P/src/gone.txt"
ssh-keygen -q -t ed25519 -N '' -C test -f "$TESTROOT/k"; cat "$TESTROOT/k" >> "$P/src/key.txt" # made for this test
printf 'two' > "$P/src/tail.txt"; seq 1 2000 > "$P/src/huge.txt"
G0=$(dotgit_hash "$P")
LIST="$TESTROOT/list.json"; ONE="$TESTROOT/one.json"
snap diff "$P" s5 turn > "$LIST"; snap diff "$P" s5 turn src/long.txt > "$ONE"
of() { snap diff "$P" "${3:-s5}" turn "$1" | field "$2"; }
in_list() { field "const f=o.files.find(f=>f.path==='$1');[f.status,f.was||'',f.added,f.removed,f.binary].join()" < "$LIST"; }
check "a moved file is one, with no lines" '[ "$(in_list "src/new name.txt")" = "R,src/old name.txt,0,0,false" ]'
check "new, deleted, changed, binary"      '[ "$(in_list src/new.txt) $(in_list src/gone.txt) $(in_list src/long.txt) $(in_list bin.dat)" = "A,,40,0,false D,,0,1,false M,,2,2,false M,,0,0,true" ]'
check "every count agrees"                 '[ "$(snap session "$P" s5 | field "JSON.stringify(o.turn.total)")" = "$(field "JSON.stringify(o.total)" < "$LIST")" ] && [ "$(snap changes "$P" s5 | field o.files)" = "$(field o.total.files < "$LIST")" ]'
check "one file: where, and what"          '[ "$(field "o.hunks.map(h=>[h.was,h.line,h.lines.filter(l=>l[0]!==\" \").join(\"|\")].join()).join(\";\")" < "$ONE")" = "1,1,-2|+two;36,36,-39|+-- not a header" ]'
check "a missing last newline is no line"  '[ "$(of src/tail.txt "o.hunks[0].lines.join()")" = "-one,+two" ]'
check "a deleted file shows what it was"   '[ "$(of src/gone.txt "o.hunks[0].lines.join()")" = "-gone" ]'
check "a moved file has nothing to show"   '[ "$(of "src/new name.txt" o.hunks.length)" = 0 ]'
check "binary and too long say so"         '[ "$(of bin.dat "o.file.binary+String(o.hunks)") $(of src/huge.txt "o.long+String(o.hunks)")" = "trueundefined trueundefined" ]'
check "a private key in it is marked"      '[ "$(of src/key.txt o.key) $(of src/long.txt o.key)" = "true undefined" ]'
check "a file that did not change is none" '[ "$(of src/a.txt o.gone) $(of ../../etc/hosts o.gone)" = "true true" ]'
check "who took no turn has no changes"    '[ "$(snap diff "$P" nobody turn | field "o.protected+String(o.files)")" = trueundefined ]'
check "the project's .git is untouched"    '[ "$(dotgit_hash "$P")" = "$G0" ]'

echo "== CLI"
check "agentbar rewind --list"          "(cd \"$P\" && node \"$CLI\" rewind --list) | grep -q 'turn'"
check "agentbar rewind --list --json"   "(cd \"$P\" && node \"$CLI\" rewind --list --json) | field 'o.points.length' | grep -qv '^[0-3]$'"
check "--limit takes a value, not a point" "(cd \"$P\" && node \"$CLI\" rewind --list --limit 2) | grep -c '^  [0-9a-f]\\{8\\}' | grep -q '^2$'"
check "agentbar rewind <id> --dry-run"  "(cd \"$P\" && node \"$CLI\" rewind \"\${TURN:0:8}\" --dry-run) | grep -qi 'would'"
check "agentbar rewind off / on"        "node \"$CLI\" rewind off >/dev/null && [ -f \"$AGENTBAR_HOME/rewind-off\" ] && node \"$CLI\" rewind on >/dev/null && [ ! -f \"$AGENTBAR_HOME/rewind-off\" ]"
check "agentbar rewind --purge"         "(cd \"$P\" && node \"$CLI\" rewind --purge --yes) >/dev/null && no_store"

echo "== off, and outside git"
node "$CLI" rewind off >/dev/null
hook prompt s3 ',"prompt":"c"'; sleep 0.6
check "rewind off: no snapshots"        "no_store"
node "$CLI" rewind on >/dev/null
mkdir -p "$TESTROOT/plain"
CWD="$TESTROOT/plain" hook prompt s4 ',"prompt":"d"'; sleep 0.6
check "outside git: no snapshots"       "no_store"

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

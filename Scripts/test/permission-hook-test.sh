#!/bin/bash
# Tests Scripts/hooks/claude/permission.js end-to-end against a throwaway HOME.
# Env knobs the hook honors for tests:
#   AGENTBAR_APPROVAL_TIMEOUT  seconds to wait for an answer (default 600)
#   AGENTBAR_FORCE_APP         "1"/"0" overrides the pgrep AgentBar liveness check
set -uo pipefail
cd "$(dirname "$0")/../.."
HOOK="Scripts/hooks/claude/permission.js"
NODE="${NODE:-node}"

# check, contract, fresh_home, wait_req, ANSWER_TIMEOUT, $TESTROOT and summary.
. Scripts/test/lib/harness.sh

EVENT='{"session_id":"testsess","prompt_id":"p1","tool_name":"Bash","tool_input":{"command":"git push origin main"},"permission_suggestions":[{"type":"rule","rule":"Bash(git push:*)"}]}'

# 1. allow round-trip
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "request file written"        '[ -n "$REQ" ]'
check "request carries display"     'grep -q "Bash: git push origin main" "$HOME/.agentbar/requests.d/$REQ"'
check "state flipped to permission" 'grep -q "\"state\":\"permission\"" "$HOME/.agentbar/state.d/testsess.json"'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "allow decision on stdout"    'grep -q "\"behavior\":\"allow\"" "$HOME/out.json"'
check "request cleaned up"          '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'
check "answer cleaned up"           '[ ! -e "$HOME/.agentbar/answers.d/$REQ" ]'

# 1c. a MultiEdit sends the edits after the first; a Write says whether it makes
# the file or replaces it, and how long each is
fresh_home
printf 'one\ntwo\nthree\n' > "$HOME/existing.txt"
ME_EVENT='{"session_id":"testsess","prompt_id":"p1e","tool_name":"MultiEdit","tool_input":{"file_path":"/x.swift","edits":[{"old_string":"a","new_string":"b"},{"old_string":"c","new_string":"d","replace_all":true}]}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$ME_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "multiedit context carries the rest" 'grep -q "\"rest\":\[{\"old\":\"c\",\"new\":\"d\"}\]" "$HOME/.agentbar/requests.d/$REQ" && grep -q "\"all\":true" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
fresh_home
printf 'one\ntwo\nthree\n' > "$HOME/existing.txt"
W_EVENT='{"session_id":"testsess","prompt_id":"p1f","tool_name":"Write","tool_input":{"file_path":"'"$HOME"'/existing.txt","content":"x\ny"}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$W_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "write over a file says how long it was" 'grep -q "\"lines\":2,\"exists\":true,\"oldLines\":3" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
fresh_home
W_EVENT='{"session_id":"testsess","prompt_id":"p1g","tool_name":"Write","tool_input":{"file_path":"'"$HOME"'/new.txt","content":"x"}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$W_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "write of a new file says so" 'grep -q "\"lines\":1,\"exists\":false" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# 1b. the agent's own description rides along in the bash context; none, none written
fresh_home
DESC_EVENT='{"session_id":"testsess","prompt_id":"p1d","tool_name":"Bash","tool_input":{"command":"swift test","description":"Run the test suite"}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$DESC_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "bash context carries description" 'grep -q "\"description\":\"Run the test suite\"" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "no description, none invented" '! grep -q "\"description\"" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# 2. deny round-trip
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "deny decision on stdout"     'grep -q "\"behavior\":\"deny\"" "$HOME/out.json"'
# The request is gone with the hook, and a denied tool fires no PostToolUse: the
# row must not keep saying "waiting on you" until the agent's next event.
check "deny: row leaves permission"  'grep -q "\"state\":\"thinking\"" "$HOME/.agentbar/state.d/testsess.json"'

# 2b. allow: the row goes back to the tool PreToolUse announced, label and all
fresh_home
mkdir -p "$HOME/.agentbar/state.d"
printf '{"sessionId":"testsess","agent":"claude","state":"tool","label":"Running command","cwd":"/tmp/proj","ts":1}' \
  > "$HOME/.agentbar/state.d/testsess.json"
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "allow: row back to the tool"  'grep -q "\"state\":\"tool\"" "$HOME/.agentbar/state.d/testsess.json" && grep -q "\"label\":\"Running command\"" "$HOME/.agentbar/state.d/testsess.json"'
check "allow: other fields kept"     'grep -q "\"cwd\":\"/tmp/proj\"" "$HOME/.agentbar/state.d/testsess.json"'

# 2c. a newer event already moved the row on: the late settle must not clobber it
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"sessionId":"testsess","agent":"claude","state":"done","label":"Finished","ts":2}' \
  > "$HOME/.agentbar/state.d/testsess.json"
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "deny: newer state not clobbered" 'grep -q "\"state\":\"done\"" "$HOME/.agentbar/state.d/testsess.json"'

# 3. always -> allow + rule passthrough (rule matches the received suggestion verbatim)
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"always","rule":{"type":"rule","rule":"Bash(git push:*)"}}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "always returns allow"        'grep -q "\"behavior\":\"allow\"" "$HOME/out.json"'
check "always carries the rule"     'grep -q "git push:" "$HOME/out.json"'

# 4. defer -> silent exit (terminal prompt takes over)
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"defer"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "defer produces no output"    '[ ! -s "$HOME/out.json" ]'

# 5. timeout -> silent exit within budget, request removed
fresh_home
start=$(date +%s)
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=2 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json"
end=$(date +%s)
check "timeout exits silently"      '[ ! -s "$HOME/out.json" ]'
check "timeout within budget"       '[ $((end-start)) -le 4 ]'
check "timeout cleans request"      '[ -z "$(ls "$HOME/.agentbar/requests.d/" 2>/dev/null)" ]'

# 6. app not running -> instant silent no-op
fresh_home
AGENTBAR_FORCE_APP=0 AGENTBAR_APPROVAL_TIMEOUT=600 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json"
check "no app: no output"           '[ ! -s "$HOME/out.json" ]'
check "no app: no request dir"      '[ ! -d "$HOME/.agentbar/requests.d" ]'
check "no mod: no prompt marker"    '[ ! -d "$HOME/.agentbar/mods.d" ]'
# The Claude Code mod's "did a prompt reach the person" marker: written first, app
# running or not, and only where the mod already keeps its folder.
fresh_home
mkdir -p "$HOME/.agentbar/mods.d"
before=$(($(date +%s) * 1000))
AGENTBAR_FORCE_APP=0 AGENTBAR_APPROVAL_TIMEOUT=600 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json"
check "no app: prompt still marked" '[ "$(cat "$HOME/.agentbar/mods.d/.prompted-testsess")" -ge "$before" ]'
check "marker is all it writes"     '[ "$(ls -A "$HOME/.agentbar/mods.d")" = ".prompted-testsess" ]'

# 7. stdin never closes -> the 1s setTimeout bails without blocking on an unknown request
fresh_home
start=$(date +%s)
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=600 "$NODE" "$HOOK" < <(sleep 3) >"$HOME/out.json"
end=$(date +%s)
check "stdin stall: exits fast, no output, no request" \
  '[ $((end-start)) -le 2 ] && [ ! -s "$HOME/out.json" ] && [ -z "$(ls "$HOME/.agentbar/requests.d/" 2>/dev/null)" ]'

# 8. SIGTERM mid-wait -> signal handler still cleans up the request file
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=30 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
kill -TERM "$hookpid"
wait "$hookpid" 2>/dev/null
check "SIGTERM cleans up request"   '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

# 9. reordered-keys rule (same structure as the suggestion) -> still accepted; the app's
# JSON round trip may reorder keys, so matching must be structural, not byte-wise
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"always","rule":{"rule":"Bash(git push:*)","type":"rule"}}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "reordered rule keys still accepted" 'grep -q "updatedPermissions" "$HOME/out.json"'

# 10. forged rule (doesn't match any received suggestion) -> plain allow, no updatedPermissions
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"always","rule":{"type":"rule","rule":"Bash(*)"}}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "forged rule downgrades to plain allow" \
  'grep -q "\"behavior\":\"allow\"" "$HOME/out.json" && ! grep -q "updatedPermissions" "$HOME/out.json"'

# 11. Edit display relativizes file_path against cwd (file name survives truncation)
fresh_home
EDIT_EVENT='{"session_id":"testsess","prompt_id":"p2","tool_name":"Edit","tool_input":{"file_path":"/tmp/proj/Sources/App/File.swift"},"cwd":"/tmp/proj"}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EDIT_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "edit display is cwd-relative" 'grep -q "Edit: Sources/App/File.swift" "$HOME/.agentbar/requests.d/$REQ"'
# A rule that says "in this repository" cannot be evaluated without knowing which
# one, and joining back through state.d on sessionId to learn it is a lookup the
# hook can spare every reader: it already has the directory in hand.
check "request carries the cwd"      'grep -q "\"cwd\":\"/tmp/proj\"" "$HOME/.agentbar/requests.d/$REQ"'
# The file an edit names, as its own field: toolInputPretty is cut at 4 KB and a
# cut is not JSON, so a large edit's path could not be read back out of it.
check "request carries the file"     'grep -q "\"filePath\":\"/tmp/proj/Sources/App/File.swift\"" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# 11a. A host that sends no cwd leaves the field OUT rather than empty. An empty
# string would compare equal to nothing and be indistinguishable from "/" in a
# prefix test; absent is a state readers already handle.
fresh_home
NOCWD_EVENT='{"session_id":"testsess","prompt_id":"p2b","tool_name":"Bash","tool_input":{"command":"ls"}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$NOCWD_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "no cwd: the field is absent"  '! grep -q "\"cwd\"" "$HOME/.agentbar/requests.d/$REQ"'
check "no file: the field is absent" '! grep -q "\"filePath\"" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# 12. AskUserQuestion with no decodable options -> "question" state, immediate
# exit, no request file (nothing to answer remotely; the wizard owns it)
fresh_home
Q_EVENT='{"session_id":"testsess","prompt_id":"p3","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which direction should we take?","header":"Direction","options":[]}]}}'
start=$(date +%s)
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=600 "$NODE" "$HOOK" <<<"$Q_EVENT" >"$HOME/out.json"
end=$(date +%s)
check "question: exits immediately"  '[ $((end-start)) -le 2 ] && [ ! -s "$HOME/out.json" ]'
check "question: no request file"    '[ -z "$(ls "$HOME/.agentbar/requests.d/" 2>/dev/null)" ]'
check "question: state + label"      'grep -q "\"state\":\"question\"" "$HOME/.agentbar/state.d/testsess.json" && grep -q "Which direction" "$HOME/.agentbar/state.d/testsess.json"'

# 12a. AskUserQuestion with options -> request file with question context, blocks,
# answer round-trips into a deny-with-message the model reads as the answer
fresh_home
QO_EVENT='{"session_id":"testsess","prompt_id":"p4","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color do you prefer?","header":"Color","multiSelect":false,"options":[{"label":"Red","description":"Warm"},{"label":"Blue","description":"Cool"}]}]}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "question: request written"    '[ -n "$REQ" ]'
check "question: context kind"       'grep -q "\"kind\":\"question\"" "$HOME/.agentbar/requests.d/$REQ"'
check "question: options carried"    'grep -q "\"label\":\"Blue\"" "$HOME/.agentbar/requests.d/$REQ"'
check "question: state flipped"      'grep -q "\"state\":\"question\"" "$HOME/.agentbar/state.d/testsess.json"'
printf '{"behavior":"answer","answers":[["Blue"]]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "question: deny decision out"  'grep -q "\"behavior\":\"deny\"" "$HOME/out.json"'
check "question: message has answer" 'grep -q "User answered \\\\\"Blue\\\\\"" "$HOME/out.json"'
check "question: do-not-ask-again"   'grep -q "do not ask again" "$HOME/out.json"'
check "question: state -> thinking"  'grep -q "\"state\":\"thinking\"" "$HOME/.agentbar/state.d/testsess.json"'
check "question: request cleaned"    '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

# 12b. forged answer (label the request never offered) -> silent defer, no output
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"answer","answers":[["Green"]]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "forged answer: silent"        '[ ! -s "$HOME/out.json" ]'
check "forged answer: state stays"   'grep -q "\"state\":\"question\"" "$HOME/.agentbar/state.d/testsess.json"'

# 12b2. the person's own words in place of an option; beside one it is off-shape
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"answer","answers":[[]],"words":["Neither,\\n use teal"]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "own words: reach the model"   'grep -q "User answered \\\\\"Neither, use teal\\\\\"" "$HOME/out.json"'
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"answer","answers":[["Red"]],"words":["and teal"]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "own words: not beside a single choice" '[ ! -s "$HOME/out.json" ]'

# 12b3. an edit says which line it begins on, 0 when the file does not hold it
fresh_home
printf 'one\ntwo\nthree\n' > "$HOME/f.txt"
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<'{"session_id":"testsess","prompt_id":"p1l","tool_name":"MultiEdit","tool_input":{"file_path":"'"$HOME"'/f.txt","edits":[{"old_string":"three","new_string":"3"},{"old_string":"nope","new_string":"x"}]}}' >"$HOME/out.json" &
hookpid=$!
wait_req
check "edit: its lines"              'grep -q "\"at\":\[3,0\]" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# 12c. multiSelect + two questions -> enumerated message, one line per question
fresh_home
QM_EVENT='{"session_id":"testsess","prompt_id":"p5","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which layers?","header":"Layers","multiSelect":true,"options":[{"label":"API"},{"label":"UI"},{"label":"DB"}]},{"question":"Ship now?","header":"","multiSelect":false,"options":[{"label":"Yes"},{"label":"No"}]}]}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QM_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"answer","answers":[["API","DB"],["Yes"]]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "multi: deny decision out"     'grep -q "\"behavior\":\"deny\"" "$HOME/out.json"'
check "multi: first answer listed"   'grep -q "Layers: API, DB" "$HOME/out.json"'
check "multi: headerless falls back" 'grep -q "Ship now?: Yes" "$HOME/out.json"'

# 12d. single-select answered with two labels -> off-shape, silent defer
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"answer","answers":[["Red","Blue"]]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "overfull answer: silent"      '[ ! -s "$HOME/out.json" ]'

# 12e. defer on a question -> silent exit (wizard already on screen)
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"defer"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "question defer: silent"       '[ ! -s "$HOME/out.json" ]'

# 12g. a pre-question frontend pressing allow at a question -> the verdict is
# swallowed and the hook KEEPS WAITING; a proper answer afterwards still lands
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=10 "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
sleep 1
check "legacy verb: swallowed"        '[ ! -e "$HOME/.agentbar/answers.d/$REQ" ]'
check "legacy verb: still waiting"    'kill -0 "$hookpid" 2>/dev/null && [ -e "$HOME/.agentbar/requests.d/$REQ" ]'
printf '{"behavior":"answer","answers":[["Red"]]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "legacy verb: real answer lands" 'grep -q "User answered \\\\\"Red\\\\\"" "$HOME/out.json"'

# 12h. a stale answer file left under the same name must not be mistaken for
# the user's decision on a fresh request. This is also what guards the ordering:
# the clear happens BEFORE the request is published, so a frontend answering the
# instant it appears cannot have its answer swept away by this cleanup.
fresh_home
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/testsess-p4.json"
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
sleep 1
check "stale answer: not consumed"    'kill -0 "$hookpid" 2>/dev/null && [ ! -s "$HOME/out.json" ]'
printf '{"behavior":"answer","answers":[["Blue"]]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "stale answer: fresh one lands" 'grep -q "User answered \\\\\"Blue\\\\\"" "$HOME/out.json"'

# 12f. question answered in the terminal wizard (PostToolUse moves the state off
# "question") -> the waiting hook retires its request within ~2s, silently
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=30 "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
start=$(date +%s)
printf '{"session_id":"testsess","tool_name":"AskUserQuestion"}' | "$NODE" Scripts/hooks/claude/update.js post
wait "$hookpid"
end=$(date +%s)
check "wizard answer: hook retires fast" '[ $((end-start)) -le 4 ]'
check "wizard answer: silent"            '[ ! -s "$HOME/out.json" ]'
check "wizard answer: request cleaned"   '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

# 13. update.js prompt event: stamps started_at, one-lines the prompt, keeps model
fresh_home
STATE="$HOME/.agentbar/state.d/testsess.json"
UPDATE="Scripts/hooks/claude/update.js"
printf '{"session_id":"testsess","cwd":"/tmp/proj","prompt":"fix the   auth\\n bug","model":"claude-opus-5"}' | "$NODE" "$UPDATE" prompt
check "update: started_at stamped"   'grep -q "\"started_at\":" "$STATE"'
check "update: prompt one-lined"     'grep -q "\"prompt\":\"fix the auth bug\"" "$STATE"'
check "update: model captured"       'grep -q "\"model\":\"claude-opus-5\"" "$STATE"'

# 14. later events must PRESERVE started_at and carry prompt/model along —
# elapsed time in the frontends depends on started_at never moving
"$NODE" -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f));j.started_at=1111;fs.writeFileSync(f,JSON.stringify(j))' "$STATE"
printf '{"session_id":"testsess","tool_name":"Bash"}' | "$NODE" "$UPDATE" pre
check "update: started_at preserved" 'grep -q "\"started_at\":1111" "$STATE"'
check "update: prompt survives tool events" 'grep -q "\"prompt\":\"fix the auth bug\"" "$STATE"'
check "update: model survives tool events"  'grep -q "\"model\":\"claude-opus-5\"" "$STATE"'

# 15. system-injected turns and slash commands must not rename the task —
# the harness feeds them through the same prompt event as real input
printf '{"session_id":"testsess","prompt":"<task-notification>noise</task-notification>"}' | "$NODE" "$UPDATE" prompt
check "update: injected turn keeps task"  'grep -q "\"prompt\":\"fix the auth bug\"" "$STATE"'
printf '{"session_id":"testsess","prompt":"/compact"}' | "$NODE" "$UPDATE" prompt
check "update: slash command keeps task"  'grep -q "\"prompt\":\"fix the auth bug\"" "$STATE"'

# 15b. stop event extracts a recap from the transcript tail: skips tool_use-only
# assistant entries and sidechains, strips markdown, one-lines and caps the text
FIXTURE="$HOME/transcript.jsonl"
{
  printf '%s\n' '{"type":"user","message":{"role":"user","content":"do the thing"}}'
  printf '%s\n' '{"type":"assistant","isSidechain":true,"message":{"role":"assistant","content":[{"type":"text","text":"subagent noise, must not surface"}]}}'
  printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"## Done\n\n- Fixed the `auth` bug\n- Added **3** regression tests\n\n```js\nconsole.log(1)\n```"}]}}'
  printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{}}]}}'
} > "$FIXTURE"
printf '{"session_id":"testsess","cwd":"/tmp/proj","transcript_path":"%s"}' "$FIXTURE" | "$NODE" "$UPDATE" stop
check "recap: extracted from tail"    'grep -q "\"recap\":\"Done Fixed the auth bug Added 3 regression tests\"" "$STATE"'
check "recap: state done"             'grep -q "\"state\":\"done\"" "$STATE"'

# 15c. the next prompt clears the recap (built fresh, never carried forward)
printf '{"session_id":"testsess","prompt":"next task"}' | "$NODE" "$UPDATE" prompt
check "recap: cleared on new prompt"  '! grep -q "\"recap\"" "$STATE"'

# 15d. a tool event from inside a subagent puts it on the session's list; the
# main thread's own events keep it; the turn's end clears it
printf '{"session_id":"testsess","tool_name":"Read","agent_id":"a-1","agent_type":"code-reviewer"}' | "$NODE" "$UPDATE" pre
check "subagents: listed by type"     'grep -q "\"type\":\"code-reviewer\"" "$STATE"'
printf '{"session_id":"testsess","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
check "subagents: kept across main-thread tools" 'grep -q "\"id\":\"a-1\"" "$STATE"'
# A tool of its own that runs for minutes keeps it listed; silence after one does not
AGE='const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f));for(const r of j.subagentRuns)r.ts-=600;fs.writeFileSync(f,JSON.stringify(j))'
"$NODE" -e "$AGE" "$STATE"
printf '{"session_id":"testsess","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
check "subagents: kept while a long tool runs" 'grep -q "\"id\":\"a-1\"" "$STATE"'
printf '{"session_id":"testsess","tool_name":"Read","agent_id":"a-1","agent_type":"code-reviewer"}' | "$NODE" "$UPDATE" post
check "subagents: not busy after its tool"     'grep -q "\"id\":\"a-1\"" "$STATE" && ! grep -q "\"busy\"" "$STATE"'
"$NODE" -e "$AGE" "$STATE"
printf '{"session_id":"testsess","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
check "subagents: a silent one is dropped"     '! grep -q "\"id\":\"a-1\"" "$STATE"'
printf '{"session_id":"testsess","tool_name":"Read","agent_id":"a-1","agent_type":"code-reviewer"}' | "$NODE" "$UPDATE" pre
printf '{"session_id":"testsess","cwd":"/tmp/proj"}' | "$NODE" "$UPDATE" stop
check "subagents: cleared at the turn end" '! grep -q "subagentRuns" "$STATE"'

# 15e. TodoWrite is counted into the row and carried until the next prompt
printf '%s' '{"session_id":"testsess","tool_name":"TodoWrite","tool_input":{"todos":[{"content":"a","status":"completed","activeForm":"Doing a"},{"content":"b","status":"in_progress","activeForm":"Running tests"},{"content":"c","status":"pending","activeForm":"c"}]}}' | "$NODE" "$UPDATE" pre
check "todo: counted"                 'grep -q "\"todo\":{\"done\":1,\"total\":3,\"now\":\"Running tests\"}" "$STATE"'
printf '{"session_id":"testsess","tool_name":"Bash"}' | "$NODE" "$UPDATE" post
check "todo: carried across tools"    'grep -q "\"total\":3" "$STATE"'
printf '{"session_id":"testsess","prompt":"another task"}' | "$NODE" "$UPDATE" prompt
check "todo: dropped by a new prompt" '! grep -q "\"todo\"" "$STATE"'

# 15f. TaskCreate / TaskUpdate (TodoWrite's successor, on by default since 2.1.233):
# the list is rebuilt from each call's result, and outlives a turn until it is done
printf '%s' '{"session_id":"testsess","tool_name":"TaskCreate","tool_input":{"subject":"Write tests","description":"x","activeForm":"Writing tests"},"tool_response":{"task":{"id":"1","subject":"Write tests"}}}' | "$NODE" "$UPDATE" post
printf '%s' '{"session_id":"testsess","tool_name":"TaskCreate","tool_input":{"subject":"Ship it","description":"x"},"tool_response":{"task":{"id":"2","subject":"Ship it"}}}' | "$NODE" "$UPDATE" post
check "tasks: counted from creates"   'grep -q "\"todo\":{\"done\":0,\"total\":2}" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"TaskUpdate","tool_input":{"taskId":"1","status":"in_progress"},"tool_response":{"success":true,"taskId":"1","updatedFields":["status"]}}' | "$NODE" "$UPDATE" post
check "tasks: the one in progress says what it does" 'grep -q "\"now\":\"Writing tests\"" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"TaskUpdate","tool_input":{"taskId":"1","status":"completed"},"tool_response":{"success":false,"taskId":"1","updatedFields":[]}}' | "$NODE" "$UPDATE" post
check "tasks: a failed update changes nothing" 'grep -q "\"done\":0" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"TaskUpdate","tool_input":{"taskId":"1","status":"completed"},"tool_response":{"success":true,"taskId":"1","updatedFields":["status"]}}' | "$NODE" "$UPDATE" post
printf '{"session_id":"testsess","prompt":"keep going"}' | "$NODE" "$UPDATE" prompt
check "tasks: an unfinished list outlives the prompt" 'grep -q "\"done\":1,\"total\":2" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"TaskUpdate","tool_input":{"taskId":"2","status":"deleted"},"tool_response":{"success":true,"taskId":"2","updatedFields":["status"]}}' | "$NODE" "$UPDATE" post
check "tasks: a deleted task leaves the count" 'grep -q "\"done\":1,\"total\":1" "$STATE"'
printf '{"session_id":"testsess","prompt":"next thing"}' | "$NODE" "$UPDATE" prompt
check "tasks: a finished list is dropped by the next prompt" '! grep -q "\"tasks\"\|\"todo\"" "$STATE"'

# 15g. a turn that ends with work still running in the background says so on Stop
printf '%s' '{"session_id":"testsess","cwd":"/tmp/proj","last_assistant_message":"ok","background_tasks":[{"id":"b1","type":"shell","status":"running","description":"dev server","command":"npm run dev"},{"id":"b2","type":"subagent","status":"running","description":"","agent_type":"Explore"}],"session_crons":[{"id":"c","schedule":"0 9 * * *","recurring":true,"prompt":"x"}]}' | "$NODE" "$UPDATE" stop
check "background: listed on stop"    'grep -q "\"background\":\[{\"type\":\"shell\",\"what\":\"dev server\"},{\"type\":\"subagent\",\"what\":\"Explore\"}\]" "$STATE"'
check "background: wakeups counted"   'grep -q "\"wakeups\":1" "$STATE"'
printf '{"session_id":"testsess","prompt":"go on"}' | "$NODE" "$UPDATE" prompt
check "background: gone with the next prompt" '! grep -q "\"background\"\|\"wakeups\"" "$STATE"'

# 15j. pasted text is not the task: the words typed around it are
printf '%s' '{"session_id":"testsess","prompt":"do all of it <pasted_content id=\"x1\">\n1. a\n2. b\n</pasted_content id=\"x1\"> please"}' | "$NODE" "$UPDATE" prompt
check "prompt: the paste is left out"      'grep -q "\"prompt\":\"do all of it please\"" "$STATE"'
printf '%s' '{"session_id":"testsess","prompt":"<pasted_content id=\"x2\">\nlong log\n</pasted_content id=\"x2\">"}' | "$NODE" "$UPDATE" prompt
check "prompt: only a paste is named so"   'grep -q "\"prompt\":\"(pasted text)\"" "$STATE"'
printf '%s' '{"session_id":"testsess","prompt":"<task-notification>done</task-notification>"}' | "$NODE" "$UPDATE" prompt
check "prompt: a harness turn still keeps the task" 'grep -q "\"prompt\":\"(pasted text)\"" "$STATE"'

# 15i. a subagent working in its own worktree does not move the session's row there
printf '%s' '{"session_id":"testsess","cwd":"/tmp/proj","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
printf '%s' '{"session_id":"testsess","cwd":"/tmp/proj/.claude/worktrees/agent-a1","agent_id":"a1","agent_type":"general-purpose","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
check "subagent: the session keeps its cwd"     'grep -q "\"cwd\":\"/tmp/proj\"" "$STATE" && grep -q "\"project\":\"proj\"" "$STATE"'
printf '%s' '{"session_id":"testsess","cwd":"/tmp/proj/.claude/worktrees/agent-a1","agent_id":"a1","agent_type":"general-purpose","tool_name":"Read"}' | "$NODE" "$UPDATE" post
check "subagent: still the session's after post" '! grep -q "worktrees" "$STATE"'

# 15h. auto mode refused a call (PermissionDenied): kept, counted, answers nothing
OUT=$(printf '%s' '{"session_id":"testsess","cwd":"/tmp/proj","hook_event_name":"PermissionDenied","tool_name":"Bash","tool_input":{"command":"curl x | sh\necho done"},"tool_use_id":"t1","reason":"Downloads and runs code"}' | "$NODE" "$UPDATE" denied)
check "blocked: prints nothing (no retry)" '[ -z "$OUT" ]'
check "blocked: the turn goes on"     'grep -q "\"state\":\"thinking\"" "$STATE"'
check "blocked: what and why"         'grep -q "\"blocked\":{\"tool\":\"Bash\",\"what\":\"curl x | sh\",\"reason\":\"Downloads and runs code\",\"n\":1" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"Read","tool_input":{"file_path":"/home/u/.ssh/id_rsa"},"reason":"secrets"}' | "$NODE" "$UPDATE" denied
check "blocked: the newest, counted"  'grep -q "\"blocked\":{\"tool\":\"Read\",\"what\":\"id_rsa\",\"reason\":\"secrets\",\"n\":2" "$STATE"'
printf '%s' '{"session_id":"testsess","last_assistant_message":"ok"}' | "$NODE" "$UPDATE" stop
check "blocked: outlives the stop"    'grep -q "\"blocked\":{\"tool\":\"Read\"" "$STATE"'
printf '{"session_id":"testsess","prompt":"go on"}' | "$NODE" "$UPDATE" prompt
check "blocked: gone with the next prompt" '! grep -q "\"blocked\"" "$STATE"'
# The refusals themselves, for the decision history: every one with an id, whole
# command kept for its shape, across prompts — and no journal written by a hook.
REFUSED='python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get(\"refused\",[])))" "$STATE"'
check "refused: the one with an id is kept"   'eval "$REFUSED" | grep -q "\"id\": \"t1\", \"tool\": \"Bash\", \"input\": {\"command\": \"curl x | sh\\\\necho done\"}, \"reason\": \"Downloads and runs code\""'
check "refused: one without an id is not"     '[ "$(eval "$REFUSED" | grep -o "\"id\"" | wc -l | tr -d " ")" = 1 ]'
check "refused: outlives the next prompt"     'grep -q "\"refused\"" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"Bash","tool_input":{"command":"curl x | sh"},"tool_use_id":"t1","reason":"again"}' | "$NODE" "$UPDATE" denied
check "refused: an id is listed once"         '[ "$(eval "$REFUSED" | grep -o "\"id\"" | wc -l | tr -d " ")" = 1 ]'
printf '%s' '{"session_id":"testsess","tool_name":"NotebookEdit","tool_input":{"notebook_path":"/tmp/proj/a.ipynb"},"tool_use_id":"t2","reason":"r"}' | "$NODE" "$UPDATE" denied
check "refused: a notebook path is a file_path" 'eval "$REFUSED" | grep -q "\"file_path\": \"/tmp/proj/a.ipynb\""'
printf '%s' '{"session_id":"testsess","tool_name":"Bash","tool_input":{"command":"x"},"tool_use_id":"bad id","reason":"r"}' | "$NODE" "$UPDATE" denied
check "refused: an id with a space is not one" '! eval "$REFUSED" | grep -q "bad id"'
for i in $(seq 3 25); do
  printf '{"session_id":"testsess","tool_name":"Bash","tool_input":{"command":"x"},"tool_use_id":"t%s"}' "$i" | "$NODE" "$UPDATE" denied
done
check "refused: the newest 20"                '[ "$(eval "$REFUSED" | grep -o "\"id\"" | wc -l | tr -d " ")" = 20 ] && eval "$REFUSED" | grep -q "\"t25\"" && ! eval "$REFUSED" | grep -q "\"t1\""'
check "refused: no hook writes the ledger"    '[ ! -e "$HOME/.agentbar/decisions.jsonl" ]'
printf '{"session_id":"testsess","prompt":"go on"}' | "$NODE" "$UPDATE" prompt

# 15l. an MCP server asks for input (Elicitation): a question with its message,
# nothing printed, and the call it interrupted comes back with ElicitationResult
printf '%s' '{"session_id":"testsess","cwd":"/tmp/proj","tool_name":"mcp__gh__login"}' | "$NODE" "$UPDATE" pre
OUT=$(printf '%s' '{"session_id":"testsess","hook_event_name":"Elicitation","mcp_server_name":"github","message":"Sign in to GitHub\nto continue","mode":"url"}' | "$NODE" "$UPDATE" elicit)
check "elicit: prints nothing (answers nothing)" '[ -z "$OUT" ]'
check "elicit: a question"            'grep -q "\"state\":\"question\"" "$STATE"'
check "elicit: its message, one line" 'grep -q "\"label\":\"Sign in to GitHub to continue\"" "$STATE"'
printf '%s' '{"session_id":"testsess","hook_event_name":"Elicitation","mcp_server_name":"github"}' | "$NODE" "$UPDATE" elicit
check "elicit: no message names the server" 'grep -q "\"label\":\"github asks for input\"" "$STATE"'
printf '%s' '{"session_id":"testsess","hook_event_name":"ElicitationResult","mcp_server_name":"github","action":"accept"}' | "$NODE" "$UPDATE" elicited
check "elicited: back to the call"    'grep -q "\"state\":\"tool\"" "$STATE" && grep -q "\"label\":\"Using tool\"" "$STATE"'
check "elicited: no resume left"      '! grep -q "\"resume\"" "$STATE"'
printf '%s' '{"session_id":"testsess","action":"cancel"}' | "$NODE" "$UPDATE" elicited
check "elicited: without a question, thinking" 'grep -q "\"state\":\"thinking\"" "$STATE"'

# 15m. SubagentStart / SubagentStop: announced and taken off, the row's own state
# and fields untouched; a stop for one the row does not list writes nothing
printf '%s' '{"session_id":"testsess","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
printf '%s' '{"session_id":"testsess","agent_id":"s-1","agent_type":"Explore"}' | "$NODE" "$UPDATE" substart
check "substart: listed before its first tool" 'grep -q "\"id\":\"s-1\",\"type\":\"Explore\"" "$STATE"'
check "substart: the row keeps its state"      'grep -q "\"state\":\"tool\"" "$STATE" && grep -q "\"label\":\"Reading\"" "$STATE"'
"$NODE" -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f));j.subagentRuns[0].ts-=600;fs.writeFileSync(f,JSON.stringify(j))' "$STATE"
printf '%s' '{"session_id":"testsess","tool_name":"Grep"}' | "$NODE" "$UPDATE" pre
check "substart: a quiet announced one stays"  'grep -q "\"id\":\"s-1\"" "$STATE"'
printf '%s' '{"session_id":"testsess","agent_id":"s-1"}' | "$NODE" "$UPDATE" substop
check "substop: taken off"            '! grep -q "subagentRuns" "$STATE"'
check "substop: the row keeps its state" 'grep -q "\"label\":\"Searching\"" "$STATE"'
BEFORE=$(cat "$STATE")
printf '%s' '{"session_id":"testsess","agent_id":"nobody"}' | "$NODE" "$UPDATE" substop
check "substop: unknown one writes nothing" '[ "$(cat "$STATE")" = "$BEFORE" ]'
printf '%s' '{"session_id":"testsess","last_assistant_message":"ok"}' | "$NODE" "$UPDATE" stop
printf '%s' '{"session_id":"testsess","agent_id":"late","agent_type":"x"}' | "$NODE" "$UPDATE" substart
check "substart: not on a finished turn" '! grep -q "subagentRuns" "$STATE" && grep -q "\"recap\":\"ok\"" "$STATE"'
printf '{"session_id":"testsess","prompt":"go on"}' | "$NODE" "$UPDATE" prompt

# 15k. tests, failures and the comeback: a test command is labelled as one; a failed
# call (PostToolUseFailure, on the "post" verb) counts a streak a success resets;
# a test run going green after a red one, or a pull request opened, is a comeback.
FIELD='python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get(sys.argv[2])))" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"Bash","tool_input":{"command":"swift test --filter X"}}' | "$NODE" "$UPDATE" pre
check "tests: labelled Running tests"         'grep -q "\"label\":\"Running tests\"" "$STATE"'
printf '%s' '{"session_id":"testsess","tool_name":"Bash","tool_input":{"command":"git status"}}' | "$NODE" "$UPDATE" pre
check "tests: any other command is not"       'grep -q "\"label\":\"Running command\"" "$STATE"'
for _ in 1 2 3; do
  printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"swift test"},"error":"Exit code 1","is_interrupt":false}' | "$NODE" "$UPDATE" post
done
check "fails: three failures, a streak of 3"  'eval "$FIELD fails" | grep -q "\"streak\": 3"'
check "fails: the turn goes on"               'grep -q "\"state\":\"thinking\"" "$STATE"'
check "tests: a failed run is red"            'eval "$FIELD tests" | grep -q "\"last\": \"red\""'
check "comeback: not yet"                     '[ "$(eval "$FIELD comeback")" = null ]'
check "comebacks: none yet"                   '[ "$(eval "$FIELD comebacks")" = null ]'
printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"sleep 99"},"error":"Interrupted","is_interrupt":true}' | "$NODE" "$UPDATE" post
check "fails: an interrupt counts neither way" 'eval "$FIELD fails" | grep -q "\"streak\": 3"'
printf '{"session_id":"testsess","prompt":"try again"}' | "$NODE" "$UPDATE" prompt
check "fails: outlives the next prompt"       'eval "$FIELD fails" | grep -q "\"streak\": 3"'
check "tests: outlive the next prompt"        'eval "$FIELD tests" | grep -q "\"last\": \"red\""'
printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"swift test"}}' | "$NODE" "$UPDATE" post
check "fails: a success resets the streak"    '[ "$(eval "$FIELD fails")" = null ]'
check "tests: green again"                    'eval "$FIELD tests" | grep -q "\"last\": \"green\""'
check "comeback: red to green is one"         '[ "$(eval "$FIELD comeback")" -gt 0 ]'
COMEBACK=$(eval "$FIELD comeback")
sleep 1
printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"swift test"}}' | "$NODE" "$UPDATE" post
check "comeback: green after green is not"    '[ "$(eval "$FIELD comeback")" = "$COMEBACK" ]'
printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"git push && gh pr create --fill"}}' | "$NODE" "$UPDATE" post
check "comeback: a pull request opened is one" '[ "$(eval "$FIELD comeback")" -gt "$COMEBACK" ]'
COMEBACK=$(eval "$FIELD comeback")
sleep 1
printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"gh pr create --fill"},"error":"Exit code 1"}' | "$NODE" "$UPDATE" post
check "comeback: a failed one is not"         '[ "$(eval "$FIELD comeback")" = "$COMEBACK" ]'
check "comebacks: counted, two so far"        '[ "$(eval "$FIELD comebacks")" = 2 ]'
printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/tmp/proj/a"}}' | "$NODE" "$UPDATE" post
# The edits ring: absolute paths of edits that went through, newest last, one per path.
printf '%s' '{"session_id":"testsess","tool_name":"Edit","tool_input":{"file_path":"/tmp/proj/a.swift"}}' | "$NODE" "$UPDATE" post
printf '%s' '{"session_id":"testsess","tool_name":"NotebookEdit","tool_input":{"notebook_path":"/tmp/proj/n.ipynb"}}' | "$NODE" "$UPDATE" post
printf '%s' '{"session_id":"testsess","tool_name":"Write","tool_input":{"file_path":"rel/b.swift"}}' | "$NODE" "$UPDATE" post
printf '%s' '{"session_id":"testsess","hook_event_name":"PostToolUseFailure","tool_name":"Edit","tool_input":{"file_path":"/tmp/proj/failed.swift"},"error":"x"}' | "$NODE" "$UPDATE" post
printf '%s' '{"session_id":"testsess","tool_name":"Read","tool_input":{"file_path":"/tmp/proj/read.swift"}}' | "$NODE" "$UPDATE" post
printf '%s' '{"session_id":"testsess","tool_name":"Edit","tool_input":{"file_path":"/tmp/proj/a.swift"}}' | "$NODE" "$UPDATE" pre
EDITS='python3 -c "import json,sys; print(\" \".join(e[\"path\"] for e in json.load(open(sys.argv[1])).get(\"edits\",[])))" "$STATE"'
check "edits: edits that went through, newest last" '[ "$(eval "$EDITS")" = "/tmp/proj/a.swift /tmp/proj/n.ipynb" ]'
printf '%s' '{"session_id":"testsess","tool_name":"MultiEdit","tool_input":{"file_path":"/tmp/proj/a.swift"}}' | "$NODE" "$UPDATE" post
check "edits: one entry per path, moved to the end" '[ "$(eval "$EDITS")" = "/tmp/proj/n.ipynb /tmp/proj/a.swift" ]'
for i in $(seq 1 25); do
  printf '{"session_id":"testsess","tool_name":"Write","tool_input":{"file_path":"/tmp/proj/f%s"}}' "$i" | "$NODE" "$UPDATE" post
done
check "edits: the newest 20"                  '[ "$(eval "$EDITS" | wc -w | tr -d " ")" = 20 ] && eval "$EDITS" | grep -q "/tmp/proj/f25$"'
printf '{"session_id":"testsess","prompt":"next"}' | "$NODE" "$UPDATE" prompt
check "edits: outlive the next prompt"        'eval "$EDITS" | grep -q "/tmp/proj/f25"'

# 15d. missing/unreadable transcript: stop still lands, just without a recap
printf '{"session_id":"testsess","cwd":"/tmp/proj","transcript_path":"/nonexistent/x.jsonl"}' | "$NODE" "$UPDATE" stop
check "recap: missing transcript ok"  'grep -q "\"state\":\"done\"" "$STATE" && ! grep -q "\"recap\"" "$STATE"'

# 15e. the walk-back stops at the turn boundary: a turn that ended without any
# assistant text must NOT surface the previous turn's text as its recap
{
  printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"previous turn result, stale"}]}}'
  printf '%s\n' '{"type":"user","message":{"role":"user","content":"new prompt"}}'
  printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{}}]}}'
  printf '%s\n' '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"ran"}]}}'
} > "$FIXTURE"
printf '{"session_id":"testsess","cwd":"/tmp/proj","transcript_path":"%s"}' "$FIXTURE" | "$NODE" "$UPDATE" stop
check "recap: stops at turn boundary" '! grep -q "\"recap\"" "$STATE"'

# 15f. the Stop payload's last_assistant_message is the PRIMARY recap source —
# the transcript flushes the final text only at session end (verified live on
# Claude Code 2.1.234), so payload-first is what makes recaps exist at all.
# Markdown cleaning applies; a missing/empty transcript doesn't matter.
printf '{"session_id":"testsess","cwd":"/tmp/proj","transcript_path":"/nonexistent/x.jsonl","last_assistant_message":"## Done\\n\\n- Fixed the `late` bug — **all green**"}' | "$NODE" "$UPDATE" stop
check "recap: payload is primary source" 'grep -q "\"recap\":\"Done Fixed the late bug — all green\"" "$STATE"'

# 15g. when the payload carries the message, the transcript tail is not consulted
printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"stale transcript text"}]}}' > "$FIXTURE"
printf '{"session_id":"testsess","cwd":"/tmp/proj","transcript_path":"%s","last_assistant_message":"fresh payload text"}' "$FIXTURE" | "$NODE" "$UPDATE" stop
check "recap: payload beats transcript"  'grep -q "\"recap\":\"fresh payload text\"" "$STATE"'

# 15h. the activity ring: tool steps accumulate oldest → newest, consecutive
# duplicates collapse, the ring caps at 5, it rides through post/stop — and a
# new prompt starts it clean, same reset rule the recap follows
ACT="$HOME/.agentbar/state.d/actsess.json"
printf '{"session_id":"actsess","prompt":"task"}' | "$NODE" "$UPDATE" prompt
check "activity: none before tools"     '! grep -q "\"activity\"" "$ACT"'
printf '{"session_id":"actsess","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
printf '{"session_id":"actsess","tool_name":"Read"}' | "$NODE" "$UPDATE" pre
printf '{"session_id":"actsess","tool_name":"Grep"}' | "$NODE" "$UPDATE" pre
check "activity: accumulates, deduped"  'grep -q "\"activity\":\[\"Reading\",\"Searching\"\]" "$ACT"'
printf '{"session_id":"actsess","tool_name":"Grep"}' | "$NODE" "$UPDATE" post
check "activity: survives post"         'grep -q "\"activity\":\[\"Reading\",\"Searching\"\]" "$ACT"'
for t in Bash Edit Write WebFetch; do
  printf '{"session_id":"actsess","tool_name":"%s"}' "$t" | "$NODE" "$UPDATE" pre
done
check "activity: ring capped at 5"      'grep -q "\"activity\":\[\"Searching\",\"Running command\",\"Editing\",\"Writing\",\"Browsing web\"\]" "$ACT"'
printf '{"session_id":"actsess","prompt":"next"}' | "$NODE" "$UPDATE" prompt
check "activity: cleared on new prompt" '! grep -q "\"activity\"" "$ACT"'

# 16. lifecycle start seeds started_at (fake `open` first in PATH so the test
# can't launch a real AgentBar out of nowhere)
fresh_home
FAKEBIN="$HOME/fakebin"; mkdir -p "$FAKEBIN"
printf '#!/bin/sh\necho "$@" > "$FAKEOPEN_MARK"\nexit 0\n' > "$FAKEBIN/open"; chmod +x "$FAKEBIN/open"
export FAKEOPEN_MARK="$HOME/open-called"
printf '{"session_id":"lcsess","cwd":"/tmp/proj"}' | PATH="$FAKEBIN:$PATH" AGENTBAR_FORCE_APP=0 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "lifecycle: started_at seeded" 'grep -q "\"started_at\":" "$HOME/.agentbar/state.d/lcsess.json"'
check "lifecycle: still started:false" 'grep -q "\"started\":false" "$HOME/.agentbar/state.d/lcsess.json"'

# 16a. app not running -> lifecycle launches it; app running -> it must NOT
# start a second copy (two copies on disk = LaunchServices roulette).
# The launch is a detached spawn, so give the fake `open` a beat to land.
sleep 1
check "lifecycle: launches when down"  '[ "$(uname)" != "Darwin" ] || [ -e "$FAKEOPEN_MARK" ]'
# A launch nobody made by hand says so — the app then opens no window (the
# welcome window used to appear after a /compact) — and names the installed copy
# by path when there is one, never a dev build LaunchServices might prefer.
check "lifecycle: launch is --background" '[ "$(uname)" != "Darwin" ] || grep -q -- "--args --background" "$FAKEOPEN_MARK"'
check "lifecycle: launch names /Applications" '[ "$(uname)" != "Darwin" ] || [ ! -d /Applications/AgentBar.app ] || grep -q -- "-a /Applications/AgentBar.app" "$FAKEOPEN_MARK"'
rm -f "$FAKEOPEN_MARK"
printf '{"session_id":"lcsess","cwd":"/tmp/proj"}' | PATH="$FAKEBIN:$PATH" AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
sleep 1
check "lifecycle: no relaunch when up" '[ ! -e "$FAKEOPEN_MARK" ]'
unset FAKEOPEN_MARK

# 16b. SessionStart also fires mid-life (resume, /clear, auto-compact) on the
# SAME session id — it must MERGE, not reset: started_at is load-bearing for
# elapsed time, prompt/model name the task, and a compact mid-turn must not
# hide (started:false) or idle a session that is still working.
fresh_home
LC_STATE="$HOME/.agentbar/state.d/mgsess.json"
printf '{"session_id":"mgsess","cwd":"/tmp/proj","prompt":"fix the auth bug","model":"claude-opus-5"}' | "$NODE" Scripts/hooks/claude/update.js prompt
"$NODE" -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f));j.started_at=4444;fs.writeFileSync(f,JSON.stringify(j))' "$LC_STATE"
printf '{"session_id":"mgsess","cwd":"/tmp/proj","source":"compact"}' | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "compact: started_at preserved" 'grep -q "\"started_at\":4444" "$LC_STATE"'
check "compact: prompt survives"      'grep -q "\"prompt\":\"fix the auth bug\"" "$LC_STATE"'
check "compact: model survives"       'grep -q "\"model\":\"claude-opus-5\"" "$LC_STATE"'
check "compact: stays visible"        'grep -q "\"started\":true" "$LC_STATE"'
check "compact: state preserved"      'grep -q "\"state\":\"thinking\"" "$LC_STATE"'
printf '{"session_id":"mgsess","cwd":"/tmp/proj","source":"resume"}' | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "resume: back at the prompt"    'grep -q "\"state\":\"idle\"" "$LC_STATE"'
check "resume: history stays visible" 'grep -q "\"started\":true" "$LC_STATE"'
check "resume: started_at preserved"  'grep -q "\"started_at\":4444" "$LC_STATE"'
printf '{"session_id":"mgsess","cwd":"/tmp/proj","source":"clear"}' | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "clear: hidden until activity"  'grep -q "\"started\":false" "$LC_STATE"'

# 16c. PreCompact says "Compacting…", and the SessionStart that ends the
# compaction puts back what the row said before it. A manual /compact after a
# finished turn must land on done again — with its recap — not stay "Compacting…"
# until the next prompt.
fresh_home
LC_STATE="$HOME/.agentbar/state.d/cpsess.json"
printf '{"session_id":"cpsess","cwd":"/tmp/proj","prompt":"ship it"}' | "$NODE" Scripts/hooks/claude/update.js prompt
printf '{"session_id":"cpsess","cwd":"/tmp/proj","last_assistant_message":"Shipped the fix."}' | "$NODE" Scripts/hooks/claude/update.js stop
printf '{"session_id":"cpsess","cwd":"/tmp/proj","trigger":"manual"}' | "$NODE" Scripts/hooks/claude/update.js compact
check "compact: says Compacting…"       'grep -q "\"label\":\"Compacting…\"" "$LC_STATE"'
check "compact: is working"             'grep -q "\"state\":\"thinking\"" "$LC_STATE"'
check "compact: remembers done"         'grep -q "\"resume\":{\"state\":\"done\"" "$LC_STATE"'
check "compact: task survives"          'grep -q "\"prompt\":\"ship it\"" "$LC_STATE"'
# A second PreCompact before the end must not remember "Compacting…".
printf '{"session_id":"cpsess","cwd":"/tmp/proj","trigger":"auto"}' | "$NODE" Scripts/hooks/claude/update.js compact
check "compact twice: still remembers done" 'grep -q "\"resume\":{\"state\":\"done\"" "$LC_STATE"'
printf '{"session_id":"cpsess","cwd":"/tmp/proj","source":"compact"}' | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "compacted: back to done"         'grep -q "\"state\":\"done\"" "$LC_STATE"'
check "compacted: label cleared"        'grep -q "\"label\":\"\"" "$LC_STATE"'
check "compacted: recap back"           'grep -q "\"recap\":\"Shipped the fix.\"" "$LC_STATE"'
check "compacted: record dropped"       '! grep -q "\"resume\"" "$LC_STATE"'
check "compacted: still visible"        'grep -q "\"started\":true" "$LC_STATE"'
# Mid-turn (auto-compact while a tool runs): back to what it was doing.
printf '{"session_id":"cpsess","cwd":"/tmp/proj","prompt":"next"}' | "$NODE" Scripts/hooks/claude/update.js prompt
printf '{"session_id":"cpsess","cwd":"/tmp/proj","trigger":"auto"}' | "$NODE" Scripts/hooks/claude/update.js compact
printf '{"session_id":"cpsess","cwd":"/tmp/proj","source":"compact"}' | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "auto-compact: back to thinking"  'grep -q "\"state\":\"thinking\"" "$LC_STATE" && grep -q "\"label\":\"Thinking…\"" "$LC_STATE"'
# Any real event after a compaction replaces the record with a fresh row.
printf '{"session_id":"cpsess","cwd":"/tmp/proj","trigger":"auto"}' | "$NODE" Scripts/hooks/claude/update.js compact
printf '{"session_id":"cpsess","cwd":"/tmp/proj","tool_name":"Bash"}' | "$NODE" Scripts/hooks/claude/update.js post
check "event after compact: record gone" '! grep -q "\"resume\"" "$LC_STATE" && grep -q "\"label\":\"Thinking…\"" "$LC_STATE"'

# 17. the permission hook's own state write must carry the optional task fields
# through — its {...prev} merge is exactly what the protocol relies on
fresh_home
mkdir -p "$HOME/.agentbar/state.d"
printf '{"agent":"claude","state":"tool","label":"x","prompt":"fix the auth bug","started_at":2222,"model":"claude-opus-5","started":true,"ts":1}' > "$HOME/.agentbar/state.d/testsess.json"
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "permission: task fields survive" \
  'grep -q "\"prompt\":\"fix the auth bug\"" "$HOME/.agentbar/state.d/testsess.json" && grep -q "\"started_at\":2222" "$HOME/.agentbar/state.d/testsess.json" && grep -q "\"model\":\"claude-opus-5\"" "$HOME/.agentbar/state.d/testsess.json"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# 18. ExitPlanMode -> plan context carried whole; deny = keep-planning message.
# (Verified live on 2.1.234: the plan dialog renders alongside the hook; deny
# dismisses it, a bare denial ends the turn — hence the explicit message.)
fresh_home
PLAN_EVENT='{"session_id":"testsess","prompt_id":"p9","tool_name":"ExitPlanMode","tool_input":{"plan":"## Plan\n1. Edit `auth.ts`\n2. Run tests"}}'
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$PLAN_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "plan: request written"       '[ -n "$REQ" ]'
check "plan: context kind"          'grep -q "\"kind\":\"plan\"" "$HOME/.agentbar/requests.d/$REQ"'
check "plan: markdown carried"      'grep -q "Edit \`auth.ts\`" "$HOME/.agentbar/requests.d/$REQ"'
check "plan: display line"          'grep -q "Plan ready for review" "$HOME/.agentbar/requests.d/$REQ"'
check "plan: state is permission"   'grep -q "\"state\":\"permission\"" "$HOME/.agentbar/state.d/testsess.json"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "plan: deny -> deny decision" 'grep -q "\"behavior\":\"deny\"" "$HOME/out.json"'
check "plan: keep-planning message" 'grep -q "keep planning" "$HOME/out.json"'

# 18a. a hook allow cannot approve a plan -> swallowed, hook keeps waiting and
# times out silently instead of pretending it worked
fresh_home
start=$(date +%s)
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=3 "$NODE" "$HOOK" <<<"$PLAN_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"; end=$(date +%s)
check "plan: allow swallowed"       '[ ! -s "$HOME/out.json" ]'
check "plan: waited out the clock"  '[ $((end-start)) -ge 2 ]'
check "plan: request cleaned"       '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

# 18b. dialog answered in the terminal -> state leaves "permission" and the
# hook retires on its own (same elsewhere-retire questions have)
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=30 "$NODE" "$HOOK" <<<"$PLAN_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
python3 - "$HOME/.agentbar/state.d/testsess.json" <<'PYEOF'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
s["state"] = "tool"
json.dump(s, open(p, "w"))
PYEOF
start=$(date +%s)
wait "$hookpid"; end=$(date +%s)
check "plan: retires when answered elsewhere" '[ $((end-start)) -le 10 ] && [ ! -s "$HOME/out.json" ]'
check "plan: elsewhere-retire cleans request" '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

# 19. Qwen identity: AGENTBAR_AGENT renames the state writer's agent field
fresh_home
printf '{"session_id":"qwsess","cwd":"/tmp/proj","prompt":"add tests"}' \
  | AGENTBAR_AGENT=qwen "$NODE" Scripts/hooks/claude/update.js prompt
check "qwen: agent id in state"     'grep -q "\"agent\":\"qwen\"" "$HOME/.agentbar/state.d/qwsess.json"'
check "qwen: state thinking"        'grep -q "\"state\":\"thinking\"" "$HOME/.agentbar/state.d/qwsess.json"'
printf '{"session_id":"qwsess","tool_name":"run_shell_command"}' \
  | AGENTBAR_AGENT=qwen "$NODE" Scripts/hooks/claude/update.js pre
check "qwen: tool label mapped"     'grep -q "\"label\":\"Running command\"" "$HOME/.agentbar/state.d/qwsess.json"'
# junk in the env var must not fabricate an agent id the app never heard of
printf '{"session_id":"qwsess"}' \
  | AGENTBAR_AGENT='Qw3n!/..' "$NODE" Scripts/hooks/claude/update.js post
check "qwen: junk env sanitized"    'grep -q "\"agent\":\"wn\"" "$HOME/.agentbar/state.d/qwsess.json"'

# 19a. a failed turn is its own state — never a green "done"
fresh_home
printf '{"session_id":"failsess","cwd":"/tmp/proj"}' \
  | AGENTBAR_AGENT=qwen "$NODE" Scripts/hooks/claude/update.js fail
check "fail: error state"           'grep -q "\"state\":\"error\"" "$HOME/.agentbar/state.d/failsess.json"'
check "fail: not done"              '! grep -q "\"state\":\"done\"" "$HOME/.agentbar/state.d/failsess.json"'

# 19a'. Claude Code's StopFailure says why: the reason is the label, the turn's
# subagents are cleared like on Stop, and an unknown reason is no label at all
printf '{"session_id":"cfail","cwd":"/tmp/proj","agent_id":"a","agent_type":"x","tool_name":"Read"}' \
  | "$NODE" Scripts/hooks/claude/update.js pre
printf '{"session_id":"cfail","hook_event_name":"StopFailure","error":"rate_limit","error_details":"429"}' \
  | "$NODE" Scripts/hooks/claude/update.js fail
check "stopfailure: error state"    'grep -q "\"state\":\"error\"" "$HOME/.agentbar/state.d/cfail.json"'
check "stopfailure: why, as label"  'grep -q "\"label\":\"Rate limited\"" "$HOME/.agentbar/state.d/cfail.json"'
check "stopfailure: subagents gone" '! grep -q "subagentRuns" "$HOME/.agentbar/state.d/cfail.json"'
printf '{"session_id":"cfail","error":"something_new"}' | "$NODE" Scripts/hooks/claude/update.js fail
check "stopfailure: unknown, no label" 'grep -q "\"label\":\"\"" "$HOME/.agentbar/state.d/cfail.json"'
# A used-up plan limit names itself and its reset, and is marked as one; a passing 429
# is not, and the next turn drops the mark.
limit_fail() {
  printf '{"session_id":"limsess","cwd":"/tmp/proj","prompt":"go"}' | "$NODE" Scripts/hooks/claude/update.js prompt
  printf '{"session_id":"limsess","error":"rate_limit","last_assistant_message":"%s"}' "$1" | "$NODE" Scripts/hooks/claude/update.js fail
}
LIM="$HOME/.agentbar/state.d/limsess.json"
limit_fail "You've hit your weekly limit · resets Jan 2, 2027 at 6am (Europe/Prague) · out of usage credits"
check "limit: which one, and until when" 'grep -q "\"label\":\"Weekly limit, resets Jan 2 at 6am\"" "$LIM"'
check "limit: marked, still an error" 'grep -q "\"failure\":\"limit\"" "$LIM" && grep -q "\"state\":\"error\"" "$LIM"'
printf '{"session_id":"limsess","cwd":"/tmp/proj","prompt":"again"}' | "$NODE" Scripts/hooks/claude/update.js prompt
check "limit: the next turn drops the mark" '! grep -q "\"failure\"" "$LIM"'
limit_fail "You've hit your 5-hour limit · resets 1:20pm (Europe/Prague)"
check "limit: the five hours" 'grep -q "\"label\":\"5-hour limit, resets 1:20pm\"" "$LIM"'
limit_fail "You've hit your weekly limit"
check "limit: no reset said" 'grep -q "\"label\":\"Weekly limit\"" "$LIM"'
limit_fail "API Error: Rate limit reached"
check "limit: a passing 429 is no limit" 'grep -q "\"label\":\"Rate limited\"" "$LIM" && ! grep -q "\"failure\"" "$LIM"'
# A StopFailure with no turn running (one came an hour after a clean Stop) must
# not turn a finished row into a failed one.
printf '{"session_id":"idlefail","cwd":"/tmp/proj"}' | "$NODE" Scripts/hooks/claude/update.js prompt
printf '{"session_id":"idlefail"}' | "$NODE" Scripts/hooks/claude/update.js stop
printf '{"session_id":"idlefail","error":"server_error"}' | "$NODE" Scripts/hooks/claude/update.js fail
check "stopfailure: after stop, still done" 'grep -q "\"state\":\"done\"" "$HOME/.agentbar/state.d/idlefail.json"'

# 19b. Copilot's ErrorOccurred carries `recoverable`: an error the CLI intends to
# retry is mid-turn noise, not the end of the turn. Qwen's StopFailure has no such
# field, so the case above must keep behaving exactly as it did.
fresh_home
printf '{"session_id":"recsess","cwd":"/tmp/proj","recoverable":true}' \
  | AGENTBAR_AGENT=copilot "$NODE" Scripts/hooks/claude/update.js fail
check "recoverable: stays working"  'grep -q "\"state\":\"thinking\"" "$HOME/.agentbar/state.d/recsess.json"'
check "recoverable: not error"      '! grep -q "\"state\":\"error\"" "$HOME/.agentbar/state.d/recsess.json"'
printf '{"session_id":"recsess","cwd":"/tmp/proj","recoverable":false}' \
  | AGENTBAR_AGENT=copilot "$NODE" Scripts/hooks/claude/update.js fail
check "unrecoverable: error state"  'grep -q "\"state\":\"error\"" "$HOME/.agentbar/state.d/recsess.json"'
check "copilot: agent id in state"  'grep -q "\"agent\":\"copilot\"" "$HOME/.agentbar/state.d/recsess.json"'
# The PascalCase dialect remaps Copilot's tool ids to Claude's, so TOOL_LABELS hits.
printf '{"session_id":"recsess","tool_name":"Bash"}' \
  | AGENTBAR_AGENT=copilot "$NODE" Scripts/hooks/claude/update.js pre
check "copilot: tool label mapped"  'grep -q "\"label\":\"Running command\"" "$HOME/.agentbar/state.d/recsess.json"'

# 19c. A session that opens with a prompt already in flight is working at once.
# Copilot fires SessionStart and UserPromptSubmit concurrently and SessionStart
# can land second, so a seed that ignored initial_prompt dragged a working row
# back to idle/started:false — which hides it from every frontend.
fresh_home
printf '{"session_id":"racesess","cwd":"/tmp/proj","prompt":"do the thing"}' \
  | AGENTBAR_AGENT=copilot AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/update.js prompt
printf '{"session_id":"racesess","cwd":"/tmp/proj","source":"new","initial_prompt":"do the thing"}' \
  | AGENTBAR_AGENT=copilot AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "late seed keeps started"     'grep -q "\"started\":true" "$HOME/.agentbar/state.d/racesess.json"'
check "late seed keeps working"     'grep -q "\"state\":\"thinking\"" "$HOME/.agentbar/state.d/racesess.json"'
# Without initial_prompt it is an ordinary fresh session and still seeds hidden.
fresh_home
printf '{"session_id":"seedsess","cwd":"/tmp/proj","source":"startup"}' \
  | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "plain seed stays hidden"     'grep -q "\"started\":false" "$HOME/.agentbar/state.d/seedsess.json"'

# 20. the OpenCode plugin is loadable and maps the bus to protocol states
fresh_home
check "opencode: plugin parses"     '"$NODE" --input-type=module --check < Scripts/hooks/opencode/agentbar.js'
check "opencode: error not done"    'grep -q "state: \"error\"" Scripts/hooks/opencode/agentbar.js'
check "opencode: retires finished"  'grep -q "retireLater" Scripts/hooks/opencode/agentbar.js'

# 21. update.js must never park on a stdin that has no EOF — its whole job runs
# in the stdin handler, so without a self-timeout a stalled pipe froze the tool
# call until Claude Code's 60s hook timeout.
fresh_home
mkfifo "$HOME/stall"
# A writer that holds the pipe open without ever sending EOF.
( exec 3>"$HOME/stall"; sleep 8; exec 3>&- ) &
stallpid=$!
start=$(date +%s)
"$NODE" Scripts/hooks/claude/update.js prompt < "$HOME/stall" >/dev/null 2>&1
end=$(date +%s)
kill "$stallpid" 2>/dev/null; wait "$stallpid" 2>/dev/null
check "update: self-timeout on stalled stdin" '[ $((end-start)) -le 4 ]'

# 22. a lingering hook must not delete (or answer) a SUCCESSOR request that took
# its file name over — request names repeat across the tools of one turn.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=20 "$NODE" "$HOOK" <<<"$PLAN_EVENT" >"$HOME/out.json" &
lingering=$!
wait_req
# Simulate the next tool of the same turn rewriting the same path.
python3 - "$HOME/.agentbar/requests.d/$REQ" <<'PYEOF'
import json, sys
p = sys.argv[1]
r = json.load(open(p))
r.update({"toolName": "Bash", "display": "Bash: echo successor", "hookPid": 999999,
          "context": {"kind": "bash", "command": "echo successor"}})
json.dump(r, open(p, "w"))
PYEOF
# The answer now belongs to the successor; the lingering hook must not eat it.
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$lingering"
check "successor request survives"  '[ -e "$HOME/.agentbar/requests.d/$REQ" ]'
check "successor answer survives"   '[ -e "$HOME/.agentbar/answers.d/$REQ" ]'
check "lingering hook stays silent" '[ ! -s "$HOME/out.json" ]'

# 22a. the mirror image: an answer that NAMES a different hook (frontends stamp
# the hookPid from the request they displayed) was aimed at a predecessor of
# this request — swallowed, the wait continues; one naming this hook lands.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=10 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"allow","hookPid":999999}' > "$HOME/.agentbar/answers.d/$REQ"
sleep 1
check "foreign hookPid: swallowed, still waiting" \
  '[ ! -e "$HOME/.agentbar/answers.d/$REQ" ] && kill -0 "$hookpid" 2>/dev/null'
printf '{"behavior":"allow","hookPid":%s}' "$hookpid" > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "own hookPid: answer lands"   'grep -q "\"behavior\":\"allow\"" "$HOME/out.json"'

# 23. lifecycle's stale sweep may only remove state files whose agent is gone
fresh_home
mkdir -p "$HOME/.agentbar/state.d"
printf '{"agent":"codex","state":"tool","label":"x","pid":%d,"started":true,"ts":1}' $$ \
  > "$HOME/.agentbar/state.d/livesess.json"
printf '{"agent":"claude","state":"tool","label":"x","pid":999999,"started":true,"ts":1}' \
  > "$HOME/.agentbar/state.d/deadsess.json"
printf '{"session_id":"newsess","cwd":"/tmp/proj"}' \
  | PATH="$TESTROOT/nobin:$PATH" AGENTBAR_FORCE_APP=0 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "sweep keeps live session"    '[ -e "$HOME/.agentbar/state.d/livesess.json" ]'
check "sweep drops dead session"    '[ ! -e "$HOME/.agentbar/state.d/deadsess.json" ]'

# 24. the 4KB toolInputPretty cut must never split a surrogate pair: Swift's
# JSONSerialization rejects the whole file over one lone half, which blocks the
# approval while the hook waits for an answer no frontend can render. The
# payload is sized so the cut lands exactly on an emoji's high surrogate.
fresh_home
"$NODE" -e 'const e={session_id:"testsess",prompt_id:"p9",tool_name:"Bash",tool_input:{command:"a".repeat(3999)+"\u{1F41B}".repeat(100)}};process.stdout.write(JSON.stringify(e))' \
  | AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" >"$HOME/out.json" &
hookpid=$!
wait_req
check "pretty cut: utf16-clean" \
  'python3 -c "import json,sys;json.load(open(sys.argv[1]))[\"toolInputPretty\"].encode(\"utf-8\")" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"


# 25. lifecycle end deletes the row — the protocol never writes state "end".
fresh_home
printf '{"session_id":"endsess","cwd":"/tmp/proj"}' | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
check "lifecycle: start seeds the row"   '[ -e "$HOME/.agentbar/state.d/endsess.json" ]'
printf '{"session_id":"endsess"}' | AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js end
check "lifecycle: end removes the row"   '[ ! -e "$HOME/.agentbar/state.d/endsess.json" ]'

# 26. the hookPid guard applies to question answers too: a stale answer aimed at
# a predecessor is swallowed, the wizard stays answerable, the right one lands.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=10 "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"answer","answers":[["Red"]],"hookPid":999999}' > "$HOME/.agentbar/answers.d/$REQ"
sleep 1
check "question: foreign hookPid swallowed" '[ ! -e "$HOME/.agentbar/answers.d/$REQ" ] && kill -0 "$hookpid" 2>/dev/null && grep -q "\"state\":\"question\"" "$HOME/.agentbar/state.d/testsess.json"'
printf '{"behavior":"answer","answers":[["Blue"]],"hookPid":%s}' "$hookpid" > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "question: own hookPid answer lands"  'grep -q "User answered \\\\\"Blue\\\\\"" "$HOME/out.json"'

# 27. junk answer files must not crash the poll loop or count as decisions
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=6 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf 'not json at all' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "junk answer: silent defer"        '[ ! -s "$HOME/out.json" ]'
check "junk answer: request cleaned"     '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

# 28. GitHub Copilot CLI's permissionRequest — the same hook, the other dialect.
# This event alone speaks camelCase and carries RAW tool ids, so a handler that
# assumes the snake_case shape every other Copilot event uses reads undefined
# throughout; and Copilot reads the decision bare rather than wrapped in
# hookSpecificOutput.
COPILOT_EVENT='{"hookName":"permissionRequest","sessionId":"copsess","timestamp":1789563619837,"cwd":"/tmp/x","toolName":"bash","toolInput":{"command":"echo hello-agentbar"},"permissionSuggestions":[]}'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_AGENT=copilot AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT \
  "$NODE" "$HOOK" <<<"$COPILOT_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "copilot: camelCase payload decoded" 'grep -q "Bash: echo hello-agentbar" "$HOME/.agentbar/requests.d/$REQ"'
# The row must be filed under Copilot, or an approval shows up on a Claude session.
check "copilot: request names the agent"   'grep -q "\"agent\":\"copilot\"" "$HOME/.agentbar/requests.d/$REQ"'
check "copilot: session id from sessionId" '[ -f "$HOME/.agentbar/state.d/copsess.json" ]'
check "copilot: state row is copilot"      'grep -q "\"agent\":\"copilot\"" "$HOME/.agentbar/state.d/copsess.json"'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
# Bare {behavior}, NOT Claude's hookSpecificOutput wrapper.
check "copilot: bare allow on stdout"      '[ "$(cat "$HOME/out.json")" = "{\"behavior\":\"allow\"}" ]'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_AGENT=copilot AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT \
  "$NODE" "$HOOK" <<<"$COPILOT_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "copilot: bare deny on stdout"       '[ "$(cat "$HOME/out.json")" = "{\"behavior\":\"deny\"}" ]'

# "Always" has nowhere to go: GitHub documents the output contract as
# {behavior, message, interrupt} — no channel for a standing rule at all — so it
# must degrade to a one-shot allow rather than inventing an updatedPermissions
# field Copilot would ignore, or worse, misread.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_AGENT=copilot AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT \
  "$NODE" "$HOOK" <<<"$COPILOT_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"always","rule":{"type":"rule","rule":"Bash(echo:*)"}}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "copilot: always is a one-shot allow" '[ "$(cat "$HOME/out.json")" = "{\"behavior\":\"allow\"}" ]'

# Rule 3: the blocking hook must ALWAYS time out silently to the terminal prompt.
# Copilot's own hook timeouts fail open since 1.0.67, so even that path is safe —
# but the hook has to give up first, which is why its timeoutSec is set above this.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_AGENT=copilot AGENTBAR_APPROVAL_TIMEOUT=2 \
  "$NODE" "$HOOK" <<<"$COPILOT_EVENT" >"$HOME/out.json"
check "copilot: timeout says nothing"      '[ ! -s "$HOME/out.json" ]'

# Nobody able to answer -> straight through, no blocking, no row.
fresh_home
AGENTBAR_FORCE_APP=0 AGENTBAR_AGENT=copilot "$NODE" "$HOOK" <<<"$COPILOT_EVENT" >"$HOME/out.json"
check "copilot: no frontend, no block"     '[ ! -s "$HOME/out.json" ] && [ ! -d "$HOME/.agentbar/requests.d" ]'

# A tool id with no mapping keeps Copilot's own name rather than being renamed into
# a Claude tool whose input shape it may not share — and still says something useful.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_AGENT=copilot AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" \
  <<<'{"hookName":"permissionRequest","sessionId":"copsess","cwd":"/tmp/x","toolName":"view","toolInput":{"path":"/tmp/x/README.md"}}' \
  >"$HOME/out.json" &
hookpid=$!
wait_req
check "copilot: unmapped tool keeps its id" 'grep -q "\"toolName\":\"view\"" "$HOME/.agentbar/requests.d/$REQ"'
check "copilot: unmapped tool still reads"  'grep -q "view: /tmp/x/README.md" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# And the Claude dialect must be untouched by all of the above: still wrapped.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "claude: still wrapped in hookSpecificOutput" 'grep -q "hookSpecificOutput" "$HOME/out.json"'
check "claude: still files under claude"   'grep -q "\"agent\":\"claude\"" "$HOME/.agentbar/state.d/testsess.json"'

# --- 29. Codex CLI's PermissionRequest — the same hook, the same dialect --------
# Codex copied Claude's hook contract: the same event names, the same snake_case
# payload, the same hookSpecificOutput envelope. What it has no channel for is a
# permission suggestion, so every "Always" has to degrade to a one-shot allow —
# and its rows are named `codex-<id>`, because its notify bridge already named
# them that and the token weight is found by stripping that prefix back off.
CODEX_EVENT='{"hook_event_name":"PermissionRequest","session_id":"cdx1","turn_id":"trn1","cwd":"/repo","tool_name":"Bash","tool_input":{"command":"git push origin main"},"model":"gpt-6","permission_mode":"default","transcript_path":null}'
CODEX_ENV=(AGENTBAR_AGENT=codex AGENTBAR_ID_PREFIX=codex-)

fresh_home
env "${CODEX_ENV[@]}" AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$CODEX_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "codex: request is prefixed"     '[ "$REQ" = "codex-cdx1-trn1.json" ]'
check "codex: row is prefixed too"     '[ -f "$HOME/.agentbar/state.d/codex-cdx1.json" ]'
check "codex: filed under codex"       'grep -q "\"agent\":\"codex\"" "$HOME/.agentbar/requests.d/$REQ"'
check "codex: carries the command"     'grep -q "Bash: git push origin main" "$HOME/.agentbar/requests.d/$REQ"'
check "codex: carries its cwd"         'grep -q "\"cwd\":\"/repo\"" "$HOME/.agentbar/requests.d/$REQ"'
# No suggestion channel upstream, so the frontend must not offer an Always.
check "codex: no rule suggestion"      'grep -q "\"ruleSuggestion\":null" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "codex: allow in claude envelope" 'grep -q "\"hookEventName\":\"PermissionRequest\"" "$HOME/out.json" && grep -q "\"behavior\":\"allow\"" "$HOME/out.json"'
check "codex: request cleaned up"      '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

fresh_home
env "${CODEX_ENV[@]}" AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$CODEX_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "codex: deny answered"           'grep -q "\"behavior\":\"deny\"" "$HOME/out.json"'

# "Always" with nothing to pin it to is a one-shot allow, never an invented rule.
fresh_home
env "${CODEX_ENV[@]}" AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$CODEX_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"always","rule":{"type":"rule","rule":"Bash(git push:*)"}}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "codex: always degrades to allow" 'grep -q "\"behavior\":\"allow\"" "$HOME/out.json" && ! grep -q "updatedPermissions" "$HOME/out.json"'

# Every failure path is the same one: say nothing, and Codex asks at the terminal.
fresh_home
start=$(date +%s)
env "${CODEX_ENV[@]}" AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=2 "$NODE" "$HOOK" <<<"$CODEX_EVENT" >"$HOME/out.json"
end=$(date +%s)
check "codex: timeout says nothing"    '[ ! -s "$HOME/out.json" ]'
check "codex: timeout within budget"   '[ $((end-start)) -le 4 ]'
check "codex: timeout cleans request"  '[ -z "$(ls "$HOME/.agentbar/requests.d/" 2>/dev/null)" ]'

fresh_home
env "${CODEX_ENV[@]}" AGENTBAR_FORCE_APP=0 "$NODE" "$HOOK" <<<"$CODEX_EVENT" >"$HOME/out.json"
check "codex: no frontend, no output"  '[ ! -s "$HOME/out.json" ]'
check "codex: no frontend, no request" '[ -z "$(ls "$HOME/.agentbar/requests.d/" 2>/dev/null)" ]'

# The prefix is opt-in: every other agent's rows keep the names they always had.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "claude: name still unprefixed"  '[ "$REQ" = "testsess-p1.json" ]'
check "claude: row still unprefixed"   '[ -f "$HOME/.agentbar/state.d/testsess.json" ]'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "claude: still wrapped as before" 'grep -q "hookSpecificOutput" "$HOME/out.json"'

# --- the fall-through contract, clause by clause ---------------------------------
# SECURITY.md publishes these as F1..F23: every way this hook can fail must write
# nothing to stdout, because writing nothing is what sends the question back to the
# agent's own terminal. Several are asserted elsewhere in this file already; they
# are gathered here under their numbers so that a clause nobody checks is visible
# as a gap rather than hidden in a scenario. F15-F18, F21 and F22 are the rules engine's, in
# RuleEngineTests and RulesStoreTests.

fresh_home
AGENTBAR_FORCE_APP=0 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json"
contract "F1 no frontend"          '[ ! -s "$HOME/out.json" ]'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=30 "$NODE" "$HOOK" >"$HOME/out.json" < <(sleep 3)
contract "F2 stdin never closes"   '[ ! -s "$HOME/out.json" ]'

fresh_home
AGENTBAR_FORCE_APP=1 "$NODE" "$HOOK" </dev/null >"$HOME/out.json"
contract "F3 empty stdin"          '[ ! -s "$HOME/out.json" ]'

fresh_home
AGENTBAR_FORCE_APP=1 "$NODE" "$HOOK" <<<'not json at all' >"$HOME/out.json"
contract "F4 stdin is not JSON"    '[ ! -s "$HOME/out.json" ]'

fresh_home
AGENTBAR_FORCE_APP=1 "$NODE" "$HOOK" <<<'[1,2,3]' >"$HOME/out.json"
contract "F5 payload is an array"  '[ ! -s "$HOME/out.json" ]'

# F6: anything that throws. ~/.agentbar as a FILE makes the very first mkdir fail,
# which is the same catch that guards a poll tick.
fresh_home
rmdir "$HOME/.agentbar/answers.d" "$HOME/.agentbar" 2>/dev/null
printf 'not a directory' > "$HOME/.agentbar"
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=5 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" 2>/dev/null
contract "F6 setup throws"         '[ ! -s "$HOME/out.json" ]'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf 'junk not json' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
contract "F7 junk answer"          '[ ! -s "$HOME/out.json" ]'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"defer"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
contract "F8 defer"                '[ ! -s "$HOME/out.json" ]'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"allow","hookPid":999999}' > "$HOME/.agentbar/answers.d/$REQ"
sleep 1
contract "F9 another hook's answer" 'kill -0 "$hookpid" 2>/dev/null && [ ! -s "$HOME/out.json" ]'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
python3 - "$HOME/.agentbar/requests.d/$REQ" <<'PY'
import json, sys
f = sys.argv[1]
d = json.load(open(f))
d["hookPid"] = 999999          # a successor claimed it
json.dump(d, open(f, "w"))
PY
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
contract "F10 request is not ours" '[ ! -s "$HOME/out.json" ]'

# F11: the frontend goes away mid-wait. Not under AGENTBAR_FORCE_APP — that pins
# "somebody can answer" to true and the hook would only ever fall through by its
# timeout. The real liveness check runs instead: a pgrep that never finds the app
# (so a copy of AgentBar running on this machine cannot answer for the test) and a
# CLI heartbeat that is fresh when the hook starts and gone halfway through. The
# hook must notice on its ~2s sweep, well inside the 30s it would otherwise wait.
fresh_home
mkdir -p "$TESTROOT/nopgrep"
printf '#!/bin/sh\nexit 1\n' > "$TESTROOT/nopgrep/pgrep"; chmod +x "$TESTROOT/nopgrep/pgrep"
printf '{"ts":%s}' "$(date +%s)" > "$HOME/.agentbar/watcher.json"
PATH="$TESTROOT/nopgrep:$PATH" AGENTBAR_APPROVAL_TIMEOUT=30 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
sleep 2.5
check "F11 waits while the heartbeat is fresh" 'kill -0 "$hookpid" 2>/dev/null'
rm -f "$HOME/.agentbar/watcher.json"
start=$(date +%s)
wait "$hookpid" 2>/dev/null || true
end=$(date +%s)
contract "F11 frontend quit"       '[ ! -s "$HOME/out.json" ]'
check "F11 notices within the sweep"  '[ $((end-start)) -le 5 ]'
check "F11 takes its request with it" '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

# The same quit, as a heartbeat that went stale rather than one that was removed:
# a CLI killed with SIGKILL leaves its last watcher.json behind.
fresh_home
printf '{"ts":%s}' "$(date +%s)" > "$HOME/.agentbar/watcher.json"
PATH="$TESTROOT/nopgrep:$PATH" AGENTBAR_APPROVAL_TIMEOUT=30 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"ts":%s}' "$(( $(date +%s) - 120 ))" > "$HOME/.agentbar/watcher.json"
start=$(date +%s)
wait "$hookpid" 2>/dev/null || true
end=$(date +%s)
contract "F11 stale heartbeat"     '[ ! -s "$HOME/out.json" ]'
check "F11 stale: notices within the sweep" '[ $((end-start)) -le 5 ]'

fresh_home
start=$(date +%s)
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=2 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json"
end=$(date +%s)
contract "F12 timeout"             '[ ! -s "$HOME/out.json" ]'
check "F12 gives up on time"       '[ $((end-start)) -le 4 ]'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
kill -TERM "$hookpid"
wait "$hookpid" 2>/dev/null
contract "F13 SIGTERM"             '[ ! -s "$HOME/out.json" ]'
check "F13 takes its request with it" '[ ! -e "$HOME/.agentbar/requests.d/$REQ" ]'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$QO_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"answer","answers":[["NotAnOption"]]}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
contract "F14 an answer nobody offered" '[ ! -s "$HOME/out.json" ]'

# F23: a leftover answer the hook cannot clear. Before the fix the removal failed
# quietly in a read-only answers.d and the stale `allow` approved a request that was
# published a moment later and never shown to anyone. (Root ignores the mode bits,
# so the case only means something for an ordinary user.)
if [ "$(id -u)" != 0 ]; then
  fresh_home
  printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/testsess-p1.json"
  chmod 555 "$HOME/.agentbar/answers.d"
  AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=3 "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json"
  chmod 755 "$HOME/.agentbar/answers.d"
  contract "F23 a leftover answer that cannot be cleared" '[ ! -s "$HOME/out.json" ]'
  check "F23 publishes no request it cannot keep apart" '[ -z "$(ls "$HOME/.agentbar/requests.d" 2>/dev/null)" ]'
fi

# --- 31. A row's id and the name of the file it lives in are the same thing ----
# The app takes a session's id from the state file's NAME; the Linux CLI matches a
# request against the `sessionId` written INSIDE it. This hook wrote the raw id
# into a row whose file name carried the prefix, so for any agent that has one the
# two disagreed — invisible while every prefix was empty, and a session that reads
# as two the moment one is not. Every other writer of this row already used the
# prefixed form.
fresh_home
env "${CODEX_ENV[@]}" AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$CODEX_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "codex: the row names itself"    'grep -q "\"sessionId\":\"codex-cdx1\"" "$HOME/.agentbar/state.d/codex-cdx1.json"'
check "codex: and the request agrees"  'grep -q "\"sessionId\":\"codex-cdx1\"" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# An agent with no prefix is byte-unchanged: the id is the id.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
check "claude: the row still names itself" 'grep -q "\"sessionId\":\"testsess\"" "$HOME/.agentbar/state.d/testsess.json"'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# --- 32. Payloads nobody sane would send ---------------------------------------
# The blocking hook reads whatever its host hands it. Every case below must end
# the same way: exit 0, nothing on stdout, and nothing written outside
# ~/.agentbar. Writing nothing is the contract; crashing is not a way of writing
# nothing, because a host that treats a crash as a refusal (agy does) would turn
# a malformed payload into a denial nobody made.
hostile() {   # hostile <name> <json>
  fresh_home
  printf 'not pwned\n' > "$TESTROOT/canary"
  local code=0
  AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=1 "$NODE" "$HOOK" \
    <<<"$2" >"$HOME/out.json" 2>"$HOME/err.txt" || code=$?
  check "hostile: $1 exits 0"        "[ $code -eq 0 ]"
  check "hostile: $1 says nothing"   '[ ! -s "$HOME/out.json" ]'
  # Everything it wrote is under ~/.agentbar. `safeId` drops the separators, and
  # this is the check that says so about the result rather than about the regex.
  check "hostile: $1 stays put" \
    '[ "$(cat "$TESTROOT/canary")" = "not pwned" ] && [ ! -e /tmp/pwned ] &&
     [ -z "$(find "$HOME" -type f -not -path "$HOME/.agentbar/*" -not -name out.json -not -name err.txt)" ]'
}

BIG=$("$NODE" -e 'process.stdout.write("A".repeat(300000))')
hostile "a command longer than any screen" \
  "{\"hook_event_name\":\"PermissionRequest\",\"session_id\":\"h1\",\"prompt_id\":\"p1\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"$BIG\"}}"

DEEP=$("$NODE" -e 'let s="{\"a\":".repeat(2000)+"1"+"}".repeat(2000);process.stdout.write(s)')
hostile "a tool input nested 2000 deep" \
  "{\"hook_event_name\":\"PermissionRequest\",\"session_id\":\"h2\",\"prompt_id\":\"p2\",\"tool_name\":\"Bash\",\"tool_input\":$DEEP}"

# A session id that looks like a path. `safeId` drops the separators, which is
# what stops it from being one — the dots survive and must not be enough.
hostile "a session id shaped like a path" \
  '{"hook_event_name":"PermissionRequest","session_id":"../../../../tmp/pwned","prompt_id":"p3","tool_name":"Bash","tool_input":{"command":"echo hi"}}'

# A lone high surrogate: JSON.stringify escapes it happily and Swift refuses the
# whole file, which would hide the session from every frontend.
hostile "a lone surrogate in the command" \
  '{"hook_event_name":"PermissionRequest","session_id":"h4","prompt_id":"p4","tool_name":"Bash","tool_input":{"command":"echo \ud800"}}'

hostile "a tool input that is an array" \
  '{"hook_event_name":"PermissionRequest","session_id":"h5","prompt_id":"p5","tool_name":"Bash","tool_input":[1,2,3]}'

hostile "a tool name that is a number" \
  '{"hook_event_name":"PermissionRequest","session_id":"h6","prompt_id":"p6","tool_name":7,"tool_input":{"command":"echo hi"}}'

hostile "every field null" \
  '{"hook_event_name":"PermissionRequest","session_id":null,"prompt_id":null,"tool_name":null,"tool_input":null,"cwd":null}'

# The state row is what the app reads; after all of that it must still parse.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=1 "$NODE" "$HOOK" \
  <<<'{"hook_event_name":"PermissionRequest","session_id":"h7","prompt_id":"p7","tool_name":"Bash","tool_input":{"command":"echo \ud800 done"}}' >/dev/null 2>&1
check "hostile: the row it leaves still parses" \
  '"$NODE" -e "JSON.parse(require(\"fs\").readFileSync(process.env.HOME + \"/.agentbar/state.d/h7.json\", \"utf8\"))"'

# --- 33. The quiet hooks, handed the same nonsense --------------------------------
# update.js and lifecycle.js never block anybody, so their failure is silent: a row
# that does not appear, or — worse — a state file Swift refuses to decode, which
# hides the session from every frontend until the next clean write. A lone high
# surrogate does exactly that: JSON.stringify escapes one happily and
# JSONSerialization rejects the whole file, which is why sliceSafe exists.
LIFECYCLE="Scripts/hooks/claude/lifecycle.js"
# A state file nothing can read is the failure being hunted, so the check is the
# decoded string, not the bytes: the file is valid UTF-8 either way.
# Every string in a written file must survive a UTF-8 encode: python refuses a lone
# surrogate, which is the same refusal Swift's JSONSerialization makes — and an
# unreadable file is the failure being hunted. Same idiom as the request check
# further up, and as `utf16_clean` in the bridge suite.
utf8_clean() {
  python3 -c '
import json, sys, os
def walk(v):
    if isinstance(v, str): v.encode("utf-8")
    elif isinstance(v, dict):
        for x in v.values(): walk(x)
    elif isinstance(v, list):
        for x in v: walk(x)
d = sys.argv[1]
if not os.path.isdir(d): sys.exit(0)   # nothing written is readable too
for name in os.listdir(d):
    with open(os.path.join(d, name)) as fh: walk(json.load(fh))
' "$1"
}
readable='utf8_clean "$HOME/.agentbar/state.d"'

quiet() {   # quiet <name> <script> <verb> <json>
  fresh_home
  local code=0
  printf '%s' "$4" | "$NODE" "$2" "$3" >/dev/null 2>&1 || code=$?
  check "quiet: $1 exits 0"      "[ $code -eq 0 ]"
  check "quiet: $1 stays readable" "$readable"
}

BIGP=$("$NODE" -e 'process.stdout.write("B".repeat(200000))')
quiet "a prompt longer than a book" "$UPDATE" prompt \
  "{\"session_id\":\"q1\",\"prompt\":\"$BIGP\"}"
quiet "a lone surrogate in the prompt" "$UPDATE" prompt \
  '{"session_id":"q2","prompt":"fix \ud800 this"}'
quiet "a lone surrogate in the label" "$UPDATE" pre \
  '{"session_id":"q3","tool_name":"Bash","tool_input":{"command":"echo \ud800"}}'
quiet "a tool input that is an array" "$UPDATE" pre \
  '{"session_id":"q4","tool_name":"Bash","tool_input":[1,2,3]}'
quiet "every field null" "$UPDATE" post \
  '{"session_id":null,"tool_name":null,"tool_input":null,"cwd":null}'
check "quiet: no session id writes no row" '[ -z "$(ls "$HOME/.agentbar/state.d" 2>/dev/null)" ]'
quiet "a session id shaped like a path" "$LIFECYCLE" start \
  '{"session_id":"../../../../tmp/pwned","cwd":"/tmp"}'
quiet "nothing at all on stdin" "$LIFECYCLE" start ''

# And a malformed event must not cost a row that was already there: losing the
# session is the same outcome as never writing it, arrived at more expensively.
fresh_home
printf '{"session_id":"keepme","cwd":"/tmp/proj","prompt":"real work"}' | "$NODE" "$UPDATE" prompt
printf 'not json at all' | "$NODE" "$UPDATE" pre >/dev/null 2>&1
check "quiet: junk leaves the row alone" 'grep -q "\"prompt\":\"real work\"" "$HOME/.agentbar/state.d/keepme.json"'

# The request file is the worse half of the same failure: unreadable, no card ever
# appears and the hook waits out its whole ten minutes for an answer nobody can give.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" \
  <<<'{"hook_event_name":"PermissionRequest","session_id":"sg1","prompt_id":"p1","tool_name":"Bash","tool_input":{"command":"echo \ud800 hi"}}' >"$HOME/out.json" &
hookpid=$!
wait_req
check "a request with a lone surrogate is readable" \
  'utf8_clean "$HOME/.agentbar/requests.d"'
check "and it still carries the command" 'grep -q "echo" "$HOME/.agentbar/requests.d/$REQ"'
printf '{"behavior":"allow"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"

# Deny with a note: the one channel that steers rather than stops. The note goes
# out as the deny message, flattened to one line and capped; a note that isn't a
# string — or is only whitespace — leaves the bare deny exactly as it always was.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny","message":"use pnpm here,\\nnot npm"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "note: still a deny"              'grep -q "\"behavior\":\"deny\"" "$HOME/out.json"'
check "note: carried as the message"    'grep -q "said: \\\\\"use pnpm here, not npm\\\\\"" "$HOME/out.json"'
check "note: tells it not to retry"     'grep -q "Do not retry" "$HOME/out.json"'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny","message":"   "}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "note: blank note = bare deny"    '! grep -q "message" "$HOME/out.json"'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny","message":{"x":1}}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "note: non-string note = bare deny" '! grep -q "message" "$HOME/out.json"'

fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
LONG="$(printf 'x%.0s' $(seq 900))"
printf '{"behavior":"deny","message":"%s"}' "$LONG" > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
# The ellipsis has to be there AND the run of x before it has to be short: either
# alone passes with no cap at all (no "…" left grep empty, and empty counted as 0).
# NOTE_MAX is 500 with the ellipsis, so 499 x then "…".
NOTE_RUN="$(grep -o "x*…" "$HOME/out.json" | head -1)"
# Counted as x rather than as characters: "…" is one character or three bytes
# depending on the runner's locale.
check "note: capped at 500"             '[ -n "$NOTE_RUN" ] && [ "$(printf %s "$NOTE_RUN" | tr -cd x | wc -c | tr -d " ")" -eq 499 ]'

# A note cut mid-emoji by some frontend: the half surrogate never reaches the host.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny","message":"stop \\ud83d here"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "note: a lone surrogate is dropped" '! grep -qi "ud83d" "$HOME/out.json" && grep -q "stop here" "$HOME/out.json"'

# A plan sent back with feedback keeps planning AND carries what to change.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$PLAN_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny","message":"split step 2 into two commits"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "plan note: keeps planning"       'grep -q "keep planning" "$HOME/out.json"'
check "plan note: feedback carried"     'grep -q "split step 2 into two commits" "$HOME/out.json"'

# Copilot's contract is {behavior, message, interrupt}: the note rides bare.
fresh_home
AGENTBAR_FORCE_APP=1 AGENTBAR_AGENT=copilot AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT \
  "$NODE" "$HOOK" <<<"$COPILOT_EVENT" >"$HOME/out.json" &
hookpid=$!
wait_req
printf '{"behavior":"deny","message":"not on main"}' > "$HOME/.agentbar/answers.d/$REQ"
wait "$hookpid"
check "copilot note: bare deny + message" 'grep -q "^{\"behavior\":\"deny\",\"message\":\".*not on main" "$HOME/out.json"'

# AGENTBAR_HOME (docs/protocol.md "Where state lives"): the request, the answer and
# the row all live under the root it names, and ~/.agentbar is never created. The
# Claude status hooks follow the same root.
HOME_SEQ=$((HOME_SEQ + 1))
export HOME="$TESTROOT/home.$$.$HOME_SEQ"; mkdir -p "$HOME"
ROOT="$TESTROOT/root.$$.$HOME_SEQ"
AGENTBAR_HOME="$ROOT/" AGENTBAR_FORCE_APP=1 AGENTBAR_APPROVAL_TIMEOUT=$ANSWER_TIMEOUT "$NODE" "$HOOK" <<<"$EVENT" >"$HOME/out.json" &
hookpid=$!
REQ=""
for _ in $(seq 100); do REQ="$(ls "$ROOT/requests.d/" 2>/dev/null | grep '\.json$' | head -1)"; [ -n "$REQ" ] && break; sleep 0.1; done
check "AGENTBAR_HOME: request written under the root" '[ -n "$REQ" ]'
[ -n "$REQ" ] && printf '{"behavior":"allow"}' > "$ROOT/answers.d/$REQ"
wait "$hookpid"
check "AGENTBAR_HOME: answer read from the root"      'grep -q "\"behavior\":\"allow\"" "$HOME/out.json"'
check "AGENTBAR_HOME: row under the root"             '[ -f "$ROOT/state.d/testsess.json" ]'
printf '{"session_id":"ah-life","cwd":"/tmp/proj"}' | AGENTBAR_HOME="$ROOT" AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/lifecycle.js start
printf '{"session_id":"ah-upd","cwd":"/tmp/proj","prompt":"x"}' | AGENTBAR_HOME="$ROOT" AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/update.js prompt
check "AGENTBAR_HOME: lifecycle.js writes the root"   '[ -f "$ROOT/state.d/ah-life.json" ]'
check "AGENTBAR_HOME: update.js writes the root"      '[ -f "$ROOT/state.d/ah-upd.json" ]'
check "AGENTBAR_HOME: nothing under ~/.agentbar"      '[ ! -e "$HOME/.agentbar" ]'
# A relative value is ignored rather than failing the host: default root, exit 0.
printf '{"session_id":"ah-rel","cwd":"/tmp/proj","prompt":"x"}' | AGENTBAR_HOME=rel AGENTBAR_FORCE_APP=1 "$NODE" Scripts/hooks/claude/update.js prompt; RC=$?
check "AGENTBAR_HOME relative: update.js uses the default" '[ "$RC" = 0 ] && [ -f "$HOME/.agentbar/state.d/ah-rel.json" ] && [ ! -e rel ]'

summary

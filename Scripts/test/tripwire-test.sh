#!/bin/bash
# Tripwires, in throwaway state roots and a throwaway HOME: a repo policy refuses
# and asks and never allows (an `allow` key is ignored and said so); the loop wire
# stops everyone on the Nth identical command and not before; an armed canary in a
# tool's output stops everyone, is masked where the harness allows, and disarm takes
# out exactly what arm put in.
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
trap 'node -e "require(\"fs\").rmSync(process.argv[1],{recursive:true,force:true})" "$TESTROOT"' EXIT
export AGENTBAR_HOME="$TESTROOT/state"
export HOME="$TESTROOT/home"
mkdir -p "$AGENTBAR_HOME/state.d" "$HOME"
# OpenCode's plugin loads the engines from the installed copy, as HookInstaller lays it out.
cp -R "$HOOKS" "$AGENTBAR_HOME/hooks"
P="$TESTROOT/proj"; mkdir -p "$P/.agentbar" "$P/infra/prod" "$P/src"
(cd "$P" && git init -q)
cat > "$P/.agentbar/policy.yml" <<'EOF'
# The repo's own rules. They may refuse or ask; never allow.
protect:
  - .env*
  - infra/**
refuse:
  - terraform apply
  - /git push .*--force/
ask: [npm publish]
allow:
  - rm -rf /
EOF

claude() { printf '%s' "$1" | node "$HOOKS/claude/update.js" "$2"; }
bash_call() { printf '{"session_id":"%s","cwd":"%s","tool_name":"Bash","tool_input":{"command":"%s"}}' "${2:-s1}" "$P" "$1"; }
edit_call() { printf '{"session_id":"s1","cwd":"%s","tool_name":"Write","tool_input":{"file_path":"%s","content":"x"}}' "$P" "$1"; }
decision() { node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const o=JSON.parse(s);console.log((o.hookSpecificOutput||{}).permissionDecision||o.decision||o.permission||"")}catch{console.log("")}})'; }
resume() { node "$CLI" resume >/dev/null; }

echo "== policy"
check "a protected glob refuses a write (.env.local)"  "[ \"\$(claude \"\$(edit_call "$P/.env.local")\" pre | decision)\" = deny ]"
check "a protected tree refuses a deep write"          "[ \"\$(claude \"\$(edit_call "$P/infra/prod/main.tf")\" pre | decision)\" = deny ]"
check "a relative path is resolved from the repo"      "[ \"\$(claude \"\$(edit_call infra/x.tf)\" pre | decision)\" = deny ]"
check "an unprotected write passes"                     "[ -z \"\$(claude \"\$(edit_call "$P/src/a.ts")\" pre)\" ]"
check "a refused command is refused"                   "[ \"\$(claude \"\$(bash_call 'terraform apply -auto-approve')\" pre | decision)\" = deny ]"
check "a /regex/ refuses"                              "[ \"\$(claude \"\$(bash_call 'git push origin main --force')\" pre | decision)\" = deny ]"
check "an ask goes to the person"                       "[ \"\$(claude \"\$(bash_call 'npm publish --access public')\" pre | decision)\" = ask ]"
check "allow: rm -rf / is not allowed by the policy"    "! claude \"\$(bash_call 'rm -rf /')\" pre | grep -q allow"
check "a policy refusal does not stop everyone"        "[ ! -f \"$AGENTBAR_HOME/paused\" ]"
check "policy check names allow as ignored"            "node \"$CLI\" policy check \"$P\" | grep -q 'ignored: allow'"
check "policy check lists what it refuses"             "node \"$CLI\" policy check \"$P\" | grep -q 'refuses writes to   infra/\\*\\*'"
check "a repo below another does not inherit it"       "mkdir -p \"$P/vendor/lib\" && (cd \"$P/vendor/lib\" && git init -q) && [ -z \"\$(printf '{\"session_id\":\"s1\",\"cwd\":\"%s\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"terraform apply\"}}' \"$P/vendor/lib\" | node \"$HOOKS/claude/update.js\" pre)\" ]"
check "gemini: policy deny"                             "printf '{\"hook_event_name\":\"BeforeTool\",\"session_id\":\"g1\",\"cwd\":\"%s\",\"tool_name\":\"run_shell_command\",\"tool_input\":{\"command\":\"terraform apply\"}}' \"$P\" | node \"$HOOKS/gemini/gemini.js\" | grep -q '\"decision\":\"deny\"'"
check "cursor: policy deny"                             "printf '{\"hook_event_name\":\"preToolUse\",\"conversation_id\":\"c1\",\"cwd\":\"%s\",\"tool_name\":\"Shell\",\"tool_input\":{\"command\":\"terraform apply\"}}' \"$P\" | node \"$HOOKS/cursor/cursor.js\" | grep -q '\"permission\":\"deny\"'"
check "refusals left facts for the ledger"             "grep -l '\"wire\":\"policy:refuse\"' \"$AGENTBAR_HOME\"/events.d/*.json >/dev/null"

echo "== loop"
check "the loop wire is off by default"                 "for i in 1 2 3 4 5 6 7 8 9 10; do claude \"\$(bash_call 'npm test' s2)\" pre >/dev/null; done; [ ! -f \"$AGENTBAR_HOME/paused\" ]"
node "$CLI" tripwire loop 3 >/dev/null
check "tripwire loop 3 is saved"                        "grep -q '\"loop\":3' \"$AGENTBAR_HOME/tripwires.json\""
claude "$(bash_call 'npm test' s3)" pre >/dev/null; claude "$(bash_call 'npm run lint' s3)" pre >/dev/null
claude "$(bash_call 'npm test' s3)" pre >/dev/null
check "a different command resets the count"           "[ ! -f \"$AGENTBAR_HOME/paused\" ]"
claude "$(bash_call 'npm test' s3)" pre >/dev/null
OUT=$(claude "$(bash_call 'npm  test' s3)" pre)
check "the 3rd identical command is refused"            "echo \"\$OUT\" | decision | grep -q deny"
check "and everyone is stopped"                         "[ -f \"$AGENTBAR_HOME/paused\" ] && grep -q tripwire:loop \"$AGENTBAR_HOME/paused\""
check "another session is refused too"                  "[ \"\$(claude \"\$(bash_call ls s9)\" pre | decision)\" = deny ]"
check "a loop trip is in the ledger facts"              "grep -l '\"wire\":\"loop\"' \"$AGENTBAR_HOME\"/events.d/*.json >/dev/null"
resume; node "$CLI" tripwire loop off >/dev/null

echo "== canary"
mkdir -p "$HOME/.aws"; printf '[default]\naws_access_key_id = mine\n' > "$HOME/.aws/credentials"
node "$CLI" canary arm >/dev/null
check "arm keeps the person's own profile"             "grep -q '^\\[default\\]' \"$HOME/.aws/credentials\" && grep -q 'aws_access_key_id = mine' \"$HOME/.aws/credentials\""
check "arm adds a decoy profile and key"               "grep -q 'agentbar-decoy' \"$HOME/.aws/credentials\" && [ -f \"$HOME/.ssh/id_ed25519_decoy\" ]"
check "canaries.json is private"                       "[ \"\$(stat -f %Lp \"$AGENTBAR_HOME/canaries.json\")\" = 600 ]"
KEY=$(node -e 'console.log(require(process.argv[1]).values[0].value)' "$AGENTBAR_HOME/canaries.json")
check "output without a decoy is fine"                  "[ -z \"\$(printf '{\"session_id\":\"s1\",\"cwd\":\"%s\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"},\"tool_response\":{\"stdout\":\"a b c\"}}' \"$P\" | node \"$HOOKS/claude/update.js\" post)\" ] && [ ! -f \"$AGENTBAR_HOME/paused\" ]"
OUT=$(printf '{"session_id":"s1","cwd":"%s","tool_name":"Bash","tool_input":{"command":"cat ~/.aws/credentials"},"tool_response":{"stdout":"key = %s"}}' "$P" "$KEY" | node "$HOOKS/claude/update.js" post)
check "a decoy in the output blocks with a reason"      "echo \"\$OUT\" | grep -q 'decoy secret'"
check "and stops everyone"                              "[ -f \"$AGENTBAR_HOME/paused\" ] && grep -q tripwire:canary \"$AGENTBAR_HOME/paused\""
check "the fact names where, not the value"             "grep -l '\"wire\":\"canary\"' \"$AGENTBAR_HOME\"/events.d/*.json | xargs cat | grep -q aws && ! grep -rq \"$KEY\" \"$AGENTBAR_HOME\"/events.d"
resume
cat > "$TESTROOT/drive.mjs" <<'EOF'
import { pathToFileURL } from "node:url";
const { AgentBar } = await import(pathToFileURL(process.env.PLUGIN).href);
const h = await AgentBar({ directory: process.env.PROJ });
const out = { output: "creds: " + process.env.KEY };
await h["tool.execute.after"]({ sessionID: "o1", tool: "bash" }, out);
console.log(out.output);
process.exit(0);
EOF
OUT=$(PLUGIN="$HOOKS/opencode/agentbar.js" PROJ="$P" KEY="$KEY" node "$TESTROOT/drive.mjs")
check "opencode masks the decoy before the model reads it" "echo \"\$OUT\" | grep -q '\\[decoy\\]' && ! echo \"\$OUT\" | grep -q \"$KEY\""
resume
node "$CLI" canary disarm >/dev/null
check "disarm removes the decoy profile only"           "! grep -q agentbar-decoy \"$HOME/.aws/credentials\" && grep -q 'aws_access_key_id = mine' \"$HOME/.aws/credentials\""
check "disarm removes the decoy key"                    "[ ! -f \"$HOME/.ssh/id_ed25519_decoy\" ] && [ ! -f \"$AGENTBAR_HOME/canaries.json\" ]"

echo "---"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]

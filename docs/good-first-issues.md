# Good first issues (drafts)

Seven small, scoped pieces of work, each doable in an evening. They are drafts:
whoever files one on GitHub copies the text and adds the `good first issue` label.
Each names where to look and what "done" means. Read
[`CONTRIBUTING.md`](../CONTRIBUTING.md) first, and
[`adding-an-agent.md`](adding-an-agent.md) for anything that touches a harness.

---

## 1. Fixture capture for the Amp plugin

**Why.** `agentbar fixtures record` covers every hook that has its payload, but the
Amp bridge (`Scripts/hooks/amp/agentbar.js`) does not call the capture module yet.
It is installed as a plugin outside the hooks folder, so it cannot load a sibling.

**Where.** Load `capture.js` from `<state root>/hooks/` the way
`Scripts/hooks/opencode/agentbar.js` does (its `capture` helper, with
`{ argv: false }`), call it in each `on(...)` handler, and add `amp` to
`CAPTURE_AGENTS` in `Scripts/cli/agentbar`.

**Done when.** A test in `Scripts/test/fixtures-test.sh` drives the plugin with a
fake `amp` object and finds the event in `capture.d/amp.jsonl`.

## 2. Copilot CLI and Qwen Code in the bench

**Why.** `bench/run.sh` scores six harnesses. Copilot CLI and Qwen Code run the same
`claude/` scripts with `AGENTBAR_AGENT` set, so a stop or a canary should behave the
same, but nothing proves it.

**Where.** A driver per harness in `bench/lib/drive.mjs` (spawn
`Scripts/hooks/claude/update.js` with `AGENTBAR_AGENT=copilot` or `qwen` in its
environment, and Qwen's tool name `run_shell_command`), and the ids in `HARNESSES`
in `bench/run.sh`.

**Done when.** The table has both rows, all cells pass, and `bench/README.md` lists
them.

## 3. `bench/run.sh --json`

**Why.** The table is for people. A JSON copy of the same results (cells and the
pre-shell milliseconds) lets CI keep a history and notice the snapshot getting
slower before it crosses the 300 ms budget.

**Where.** `bench/run.sh`: the results already land in `$BENCH/results` and
`$BENCH/notes`; print them as JSON when `--json` is given, and nothing else on
stdout.

**Done when.** `./bench/run.sh --json | node -e 'JSON.parse(require("fs").readFileSync(0))'`
parses, and the exit code is the same as without the flag.

## 4. `fixtures record` warns when the agent is not wired

**Why.** A contributor who records an agent whose hooks are not in its config waits
the whole window and gets "Nothing arrived". The CLI already knows how to tell: the
`doctor` wiring verdict.

**Where.** `fixturesCmd` in `Scripts/cli/agentbar`; reuse `wiringVerdict` and
`HOOK_WIRING` the way `doctor` does.

**Done when.** `record` prints one line before it starts if the agent's config is
missing or not wired, still records (the hooks may be wired by hand), and a case in
`Scripts/test/fixtures-test.sh` checks the line.

## 5. `doctor` notices a leftover capture

**Why.** A capture flag past its end time does nothing, and `record` deletes the raw
capture when it ends. A `record` that was killed with `kill -9` leaves both behind:
harmless, but prompts sit in `capture.d/` until someone looks.

**Where.** `doctor` in `Scripts/cli/agentbar` and `Diagnostics.run` in
`Sources/AgentBar/Diagnostics.swift`; check ids are listed in `docs/diagnostics.md`.

**Done when.** Both report a `warn` naming the files, with the CLI offering the
command that removes them, and `Scripts/test/doctor-test.sh` covers it by check id.

## 6. `docs/testing.md` lists every suite

**Why.** The suite table has no row for the rewind, stop, tripwire, MCP, lanes or
fixtures suites, or for `bench/run.sh`. All of them run in CI.

**Where.** The table under "The suites" in `docs/testing.md`, and the "Running"
block under it. Each suite's header comment says what it covers.

**Done when.** One row per suite with its current check count (each prints
`N passed`), and the Running block lists them all.

## 7. `fixtures record --per-event N`

**Why.** `record` keeps at most three payloads per event, each of a different
shape. A harness whose tool payloads differ by tool (shell, edit, read) can need
more to cover them all.

**Where.** `CAPTURE_PER_EVENT` and `writeCaptureFixtures` in `Scripts/cli/agentbar`.

**Done when.** `--per-event N` (1 to 20) replaces the constant, the help text says
so, and `Scripts/test/fixtures-test.sh` checks that `--per-event 1` writes one file
per event.

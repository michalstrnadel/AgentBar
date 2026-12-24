# Adding an agent

How to teach AgentBar a new coding agent, from a ten-line bridge to a fully wired
integration that can be stopped, rewound and checked by `doctor`. It expands rule 5
in [`CLAUDE.md`](../CLAUDE.md). Every file named here exists in the repo today; if
one has moved, fix this page in the same PR.

## Pick a tier

**Tier 1: a bridge, no Swift.** Any agent id renders on its own, as a monogram and
the name you give it. A bridge calls `agentbar report` as the agent starts, works
and stops ("Bring your own agent" in [`protocol.md`](protocol.md)). Four ship
already, each with a README naming the vendor signal it reads:
`Scripts/hooks/aider/`, `Scripts/hooks/goose/`, `Scripts/hooks/cline/` and
`Scripts/hooks/amp/`. A bridge needs its folder, a README and a case in
`Scripts/test/bridge-hooks-test.sh`. Nothing in the checklist below applies.

**Tier 2: native hooks.** The agent has a hook system AgentBar can wire itself:
events with a JSON payload on stdin, and (ideally) a way to refuse a tool call. This
is what earns stop, rewind, tripwires and diagnostics. The rest of this page is
tier 2.

Before you start, read [`permission-surfaces.md`](permission-surfaces.md). It
records which vendors let a hook approve and which can only refuse. An agent whose
hooks can only refuse gets status, stop and tripwires, and never remote approval.

## Step 0: record what the agent really sends

Do not write a bridge from the vendor's docs alone. Payloads drift from them. Wire
a first draft of the hook (even one that only writes a row), then record a
session:

```bash
agentbar fixtures record <agent> --for 180
# use the agent: start a session, send a prompt, let it run a shell command,
# edit a file, ask for a permission, end the session
```

`record` turns on capture for the window and off again. The hooks AgentBar
installed append each payload they see to `~/.agentbar/capture.d/`, and when the
window ends the CLI writes one file per event and payload shape to
`Tests/Fixtures/hook-payloads/<agent>/` (or `--out DIR`), then deletes the raw
capture. Nothing in the agent's own settings changes. The capture flag carries its
own end time, so a killed `record` cannot leave it on. `agentbar fixtures off` ends
one early.

What gets cleaned: every string goes through the rewind tape's redaction
(`redact` in `Scripts/hooks/snapshot.js`), a value under a key like `token`,
`password`, `api_key`, `authorization` or `cookie` becomes `[secret]`, the home
folder becomes `~`, and strings over 4000 characters are cut. What stays: prompts,
tool input and tool output. **Read every file before you commit it.**

For your new hook to record, call the shared capture module first thing after it
has the payload, inside a `try`:

```js
// Fixture capture (capture.js): nothing unless `agentbar fixtures record` is running.
try { require(path.join(__dirname, "..", "capture.js")).capture(AGENT, eventName, rawStdin); } catch {}
```

An in-process plugin (like `Scripts/hooks/opencode/agentbar.js`) loads it from
`<state root>/hooks/capture.js` and passes `{ argv: false }`. Add the agent's id to
`CAPTURE_AGENTS` in `Scripts/cli/agentbar`. The protocol is in
[`protocol.md`](protocol.md), "capture".

Turn the recorded payloads into test cases (bridge-hooks-test, stop-test,
tripwire-test) rather than inventing payloads.

## Step 1: the hook script

`Scripts/hooks/<agent>/<agent>.js`. Copy the shape of `Scripts/hooks/cursor/cursor.js`
or `Scripts/hooks/gemini/gemini.js`; they are the smallest complete ones. The rules
(CLAUDE.md rule 4) are not negotiable:

- Read stdin with three guards: `end`, `error`, and a `setTimeout(run, 1000)`. A
  stdin that never closes must not park the agent.
- Atomic writes only: `<file>.<pid>.tmp`, then rename, into `<root>/state.d/`.
- The state root is `AGENTBAR_HOME` when absolute, `~/.agentbar` otherwise. Older
  hooks carry their own copy of that function; new code may require
  `Scripts/hooks/brand.js`.
- In the pre-tool event, check `<root>/paused` first and refuse in the harness's
  own words (the "paused" table in [`protocol.md`](protocol.md)). A pause is never
  an allow.
- Tripwires: call `pre()` and `post()` from `Scripts/hooks/tripwire.js` on the
  pre- and post-tool events. They refuse, ask or stop; they never allow.
- Rewind: call `onPrompt()` at a turn's start and `onShell()` before a shell
  command, from `Scripts/hooks/snapshot.js`. `onShell` is the one bounded wait a
  hook may make (300 ms).
- Any error is swallowed. Exit 0. A hook that crashes may read as a refusal to
  some hosts (Antigravity is fail-closed on `PreToolUse`).

## Step 2: the checklist

Each line is a place that has to agree with the others. Tests hold most of them
together, so a missed line usually shows up as a red suite, not a silent bug.

### The app

| What | Where |
|---|---|
| The agent's entry: `id`, `name`, `brand`, `artwork`, `open`, `approveKeys`, `cli`, `takesPrompt`, `promptOption` (when its CLI takes a first prompt only as an option) | `Agent.all` in `Sources/AgentBar/Agents.swift` |
| Its mark or sprite (base64 PNG frames, or a drawn mark) | a file in `Sources/AgentBar/Sprites/` (e.g. `LogoAssets.swift`, `MascotMarks.swift`) |
| The trademark notice for that mark | `THIRD_PARTY_NOTICES.md` (rule 6) |
| Its short name in the CLI | `AGENT_NAMES` in `Scripts/cli/agentbar` |

### Wiring: one event table, three copies

The installer writes from this table and `doctor` checks against it, so "wired"
means one thing to both.

| What | Where |
|---|---|
| The event list: event name, script under `hooks/`, argument, matcher, timeout | `static let <agent>: [Event]` and the `agents` dictionary in `Sources/AgentBar/HookWiring.swift` |
| The same table for Linux | `HOOK_WIRING` in `Scripts/cli/agentbar` |
| The fixture both halves are held to, plus verdict cases (wired, missing, misplaced) | `events.<agent>` in `Tests/Fixtures/hook-wiring/cases.json` |

A plugin-file integration (like OpenCode) has no events and no entry here.

### Installers

| What | Where |
|---|---|
| Write and remove the agent's config | `install<Agent>(_:)` and `unwire<Agent>(_:)` in `Sources/AgentBar/HookInstaller.swift`, called from a `step(...)` in `runSteps` |
| The Linux installer | the `if (on("<agent>") ...)` block in `installHooks` in `Scripts/cli/agentbar` |
| The Linux unwire | a `case` in `unwireAgent` in `Scripts/cli/agentbar` |
| What unwiring must leave behind, app and CLI alike | a case in `Tests/Fixtures/unwire/cases.json` |
| Integrations that start off (rare) | `WiringPrefs.defaultOff` in `Sources/AgentBar/WiringPrefs.swift` and `DEFAULT_OFF` in `Scripts/cli/agentbar` |

The installer copies all of `Scripts/hooks/` (`Scripts/build.sh` bundles it whole),
so a new folder needs no copy step.

### Diagnostics and protection

Skip this and `doctor` reports a clean bill of health for an integration it never
looked at.

| What | Where |
|---|---|
| Presence paths, config files, marker, and `guards` (what a stop, rewind and tripwire do for it) | `Diagnostics.integrations` in `Sources/AgentBar/Diagnostics.swift` |
| The hook folder that must survive the copy | `Diagnostics.hookDirs` in the same file |
| The Linux doctor's copy of both | `INTEGRATIONS` and `HOOK_DIRS` in `Scripts/cli/agentbar` |
| The `guards` both halves are held to (Settings ▸ Protection, `agentbar doctor --protection`) | `guards.<agent>` in `Tests/Fixtures/protection-guards/cases.json` |

`guards` is `{stopAt, snapshots, tripwires, canary}`. `stopAt` is the event that
refuses while stopped (or `null`), and `canary` is `none`, `stops`, `blocks` or
`masks`. Write what the script really does, not what you hope; the bench checks it.

### Docs

| What | Where |
|---|---|
| The agent id in the list of valid ids | the `"agent"` line of the `state.d` schema in `docs/protocol.md` |
| How it is refused while stopped | the table under "paused — the stop" in `docs/protocol.md` |
| A row: live status, mascot, where its hooks live | "Agent support" in `README.md` |
| The agent list | the Project paragraph of `CLAUDE.md` |
| Whether its hooks can approve, refuse or neither | `docs/permission-surfaces.md` |
| A changelog entry | `CHANGELOG.md` |

### The bench

Add a driver for the harness's payload shape to `bench/lib/drive.mjs`, its id to
`HARNESSES` in `bench/run.sh`, and any cell its hooks cannot earn to `expected()`.
See [`bench/README.md`](../bench/README.md).

## Step 3: run the suites

```bash
swift build
swift test                                   # DiagnosticsTests, SharedFixtureTests, HookInstallerTests
./Scripts/test/bridge-hooks-test.sh          # event → state mapping, garbage payloads
./Scripts/test/cli-test.sh                   # install-hooks, and the shared fixtures (node --test)
./Scripts/test/doctor-test.sh                # wiring read event by event
./Scripts/test/stop-test.sh                  # add the harness: refused while stopped, silent otherwise
./Scripts/test/tripwire-test.sh              # policy deny in the harness's words
./Scripts/test/rewind-test.sh                # if it snapshots
./Scripts/test/fixtures-test.sh              # if you touched capture
./bench/run.sh                               # the score table; exit 1 on a regression
```

`docs/testing.md` says what each suite covers. `DiagnosticsTests` fails when an
integration row has no `Agent.all` entry.
`SharedFixtureTests` (Swift) and `Scripts/test/shared-fixtures.test.js` (run by
`cli-test.sh`) fail when the app and the CLI disagree with a fixture.

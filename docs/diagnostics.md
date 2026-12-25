# Diagnostics — the check catalogue

`agentbar doctor` (CLI) and **Settings ▸ Diagnostics** (macOS app) answer the same
question: *why isn't this agent showing up?* They are two implementations, the same
way `install-hooks` is — `Sources/AgentBar/Diagnostics.swift` and the `doctor`
function in `Scripts/cli/agentbar`. This file is what keeps them in step: **the
check ids below are the contract.** The wording is free to change; an id is not.

Adding an agent adds `agent.<id>.*` rows on both sides, and its events to the event
table on both sides and in the fixture (see *The event table*) — see rule 5 in `CLAUDE.md`.

## Why this exists at all

Every integration AgentBar has fails the same way: **silently.**

- A hook that is not wired is an *absence*, not an error. Nothing fires, so nothing
  reports.
- A hook wired to an interpreter that has moved never runs — after `nvm install 22`
  or a Homebrew Cellar bump the path in the config names a file that is gone.
- A config the installer refuses to touch (it is *your* file) is skipped with one
  `NSLog` line in Console.app, which nobody reads.
- Hook config is read **once, at session start**, so a change never reaches a
  session that is already running.

In all four cases the user sees "Codex doesn't appear" and has nowhere to look.

## Status values

| status | means |
|---|---|
| `ok` | nothing to do |
| `warn` | works, but something is worth knowing — or will break later |
| `fail` | this is why your agent isn't showing up |
| `skipped` | not applicable, almost always "you don't have this agent" |

A `fail` or `warn` **must** carry a `fix` — a check that reports a problem without
naming the next action is just a nicer way of saying nothing.

## The checks

### Environment

| id | asserts |
|---|---|
| `node.found` | a node interpreter exists at all — every hook is a node script |
| `node.stable` | it is at a path that survives an upgrade, not a version-pinned one. Warn, not fail: an nvm-only machine genuinely has no stable alias |

### The protocol directories

| id | asserts |
|---|---|
| `dirs.state.d` | exists **and an actual write succeeds** |
| `dirs.requests.d` | the same |
| `dirs.answers.d` | the same |
| `disk.free` | room on the disk, as macOS counts it for apps. **Warn** under 5 GB, **fail** under 1 GB: a full disk is the one failure every hook hits at once and none can report. App only |
| `state.unreadable` | every row in `state.d` parses. **Warn** naming up to three that do not — each is a session shown nowhere. Absent when all parse. App only |

Existence is not enough: a directory can be there and unusable, and this is the
failure hooks hit most often — they have nowhere to report it to.

### Hook scripts

| id | asserts |
|---|---|
| `hooks.copied` | every hook directory survived the copy into `~/.agentbar/hooks/` |
| `hooks.shebang` | `cursor.js` and `antigravity.js` name a real node rather than `#!/usr/bin/env node`. Checked **only for agents that are installed** — the installer pins a script when it wires that agent, so an unpinned copy on a machine without Cursor is fine. An agent you turned off is left out too; with none left the row is `skipped` |

### Per agent

Repeated for each entry in the integration table, `<id>` being the agent id.

| id | asserts |
|---|---|
| `agent.<id>` | emitted **only** as `skipped`: when the agent is absent ("Not installed"), or when you turned it off — listed in `~/.agentbar/wire-disabled` by the Settings switch, `agentbar unwire <id>` or `install-hooks --skip/--only` ("Turned off by you — AgentBar leaves its settings alone."). A turned-off agent gets no `wired`, `lastSeen` or other per-agent row and is never a failure: unwired on purpose, there is nothing to repair |
| `agent.<id>.wired` | every event AgentBar needs in that agent's config runs the script AgentBar puts there — read **event by event** against the installer's own table (below), never by searching the text. `ok`: all of them, and AgentBar's script nowhere else. `warn`: some are wired but at least one needed event runs nothing of AgentBar's, or AgentBar's script sits under an event it does not use (a hook moved, renamed or copied by hand) — the detail names both lists. `fail`: nothing in the config runs AgentBar's scripts at all; the path in a comment, a note or another key does not count. Codex counts its `notify` bridge as wired, so `notify` without the hooks block is a `warn` (sessions show, approvals cannot reach them). OpenCode has no events: its plugin file being AgentBar's is the whole check. **Fix it** on `warn` and `fail`: re-install |
| `agent.<id>.parseable` | the config parses (JSON configs only), emitted only when it does not |
| `agent.<id>.interpreter` | the node path *inside that config* still exists, emitted only when it does not |
| `agent.<id>.lastSeen` | when this agent last reported, from `history.jsonl`. **No record is `ok`**, not a warning — history only starts when a frontend starts keeping it, so every agent is blank on a freshly updated machine and flagging that would bury the one row that matters under eight that don't. Wired and silent for 14 days *is* a warning: that is the shape of a broken integration every other check passes |
| `claude.configDir` | the `~/.agentbar/claude-config-dir` hint agrees with the live `CLAUDE_CONFIG_DIR`. App only, emitted only when the hint exists; the CLI reads the hint for wiring and does not check it |
| `codex.hooks` | Codex has accepted its hooks. Codex runs none until a human says yes, and an unaccepted hook is skipped in silence — so the wired row, which reads what is written and not what Codex agreed to run, cannot tell you. `warn` until the answer lands in `[hooks.state]` |
| `copilot.exec` | Copilot's hook runs node directly. A `bash` wrapper makes the hook's parent a shell that exits at once — and that pid is what prunes dead rows, so every Copilot row would vanish on the next refresh |

### The Claude Code mod

`claude-mod` is in the integration table but is not an agent: no `Agent.all` entry, no
history rows, and it **starts off** (`~/.agentbar/wire-enabled`, see
`docs/protocol.md`). Its rows replace the per-agent ones above.

| id | asserts |
|---|---|
| `agent.claude-mod` | emitted **only** as `skipped`: Claude Code absent, or the mod off — "Off until you switch it on" when it was never switched on, the usual "Turned off by you" when `wire-disabled` lists it |
| `agent.claude-mod.version` | the installed Claude Code loads mods (2.1.287 or later). `fail` when it is known to be older — then no further row, the installer skipped it on purpose. Unknown is `ok`: an older build ignores the setting |
| `agent.claude-mod.copied` | `~/.agentbar/mods/claude` exists. **Fix it**: re-install |
| `agent.claude-mod.wired` | every existing Claude config dir's `settings.json` names an AgentBar mod dir in `env.CLAUDE_CODE_PLUGIN_DIRS` |
| `agent.claude-mod.reported` | something in `mods.d` written within 7 days — or no Claude Code session since the switch was turned on (the `wire-enabled` mtime) to judge by. `warn` when sessions ran and nothing was written: the shape of a mod Claude Code never loaded |
| `claude.plugins` | **information, never a failure** (`ok`, or `skipped` without Claude Code): the enabled plugins that could answer a prompt before AgentBar sees it — a classic `PreToolUse` / `PermissionRequest` hook, or a mod on `tool.call`, `tool.check`, `classic.PreToolUse` or `classic.PermissionRequest`. Read from `installed_plugins.json`, `enabledPlugins`, the inline `CLAUDE_CODE_PLUGIN_DIRS` and the module sources only — a diagnosis never starts `claude`. AgentBar's own mod is never counted |

Some rows carry a **Fix it** button as well as a sentence — only where the repair is
AgentBar's own to make: re-installing the hooks (wiring, a node path that moved, the
script copies), creating the `~/.agentbar` directories, and clearing files past their
pruning window. A `chmod` on a path in your home stays a sentence, because a button
that silently changed permissions there would be the worse product.

Beside them sits **Test an approval**, which is not a check at all: it raises a real
approval through the real hook and waits for you to answer it. Every other row can
pass while the thing it describes has never once run.


Where each agent lives, and what `wired` reads in it:

| agent | config | what is read |
|---|---|---|
| claude | `~/.claude/settings.json` (+ `$CLAUDE_CONFIG_DIR`, + the `claude-config-dir` hint). The CLI checks the same set `install-hooks` writes — a `$CLAUDE_CONFIG_DIR` outside HOME only with `AGENTBAR_ALLOW_CONFIG_OUTSIDE_HOME=1` — and `wired` takes the **worst** of them | `hooks.<Event>[].hooks[].command` |
| codex | `~/.codex/config.toml` | `command = "…"` under each `[[hooks.<Event>.hooks]]` header (a line reader, not TOML: a commented-out line is never read), plus a top-level `notify` naming `/.agentbar/hooks/codex/` |
| copilot | `~/.copilot/hooks/agentbar.json` | `hooks.<event>[]`, `exec` + `args` |
| cursor | `~/.cursor/hooks.json` | `hooks.<event>[].command` |
| gemini | `~/.gemini/settings.json` | `hooks.<Event>[].hooks[].command` |
| qwen | `~/.qwen/settings.json` | `hooks.<Event>[].hooks[].command` |
| antigravity | `~/.gemini/antigravity{,-cli}/hooks.json` — either will do, the **best** of them counts | every top-level rule group (the installer writes `agentbar`), `<Event>[].hooks[].command` |
| opencode | `~/.config/opencode/plugins/agentbar.js` | the file is ours (`agentbar` in it) |
| claude-mod | `settings.json` of every Claude config dir claude uses, `env.CLAUDE_CODE_PLUGIN_DIRS` | `/.agentbar/mods/` |

### The event table

Which events each agent needs, and which script (under `~/.agentbar/hooks/`, with
which argument) answers each, is **one table per side that the installer writes
from and the doctor checks against**: `Sources/AgentBar/HookWiring.swift` in the app
(`HookInstaller` and `Diagnostics` both read it) and `HOOK_WIRING` in
`Scripts/cli/agentbar` (`install-hooks` and `doctor` both read it). The two are held
to each other by `Tests/Fixtures/hook-wiring/cases.json`: both suites assert their
table equals the fixture's `events` exactly, and that every config in its `cases` —
the installer's own output, a hook under the wrong event, two events swapped, the
path in a note, a Codex block commented out — gets the same verdict, `missing` and
`misplaced` lists. Adding or moving an event is a change to both tables and the
fixture, or one of the two suites goes red.

A command counts for an event when one of its words ends in
`/.agentbar/hooks/<script>` and the words after it start with the event's argument
(`update.js stop`, not `update.js pre`, for Claude's `Stop`). A command is
AgentBar's at all when a word contains the agent's script directory
(`/.agentbar/hooks/claude/` for Claude, Qwen and Copilot, which run the same
scripts).

### Leftovers and presence

| id | asserts |
|---|---|
| `orphans` | nothing in `state.d` / `requests.d` / `answers.d` is past its pruning window. Warn only — frontends skip them |
| `frontend.present` | somebody can answer a blocking hook: the app on macOS (`pgrep -x AgentBar`), a fresh `watcher.json` heartbeat anywhere. CLI only; the app knows this about itself |
| `rules.file` | `~/.agentbar/rules.json` parses and every rule in it is valid. **`fail` when it does not**, naming the rule — this is the one failure in the app that is invisible by design: no rule fires, every prompt comes back, and that is indistinguishable from AgentBar working normally. `skipped` when there is no file, which is most people. The detail counts the rules by mode (answering / watching / off). Reported by both halves, and the CLI's wording says the app is what applies them — a `doctor --json` pasted into a bug report is often the only thing anybody sees. The app re-runs Diagnostics whenever the file changes, so a hand edit that breaks it shows on the menu's **Diagnostics…** row at once |
| `ledger.chain` | `~/.agentbar/decisions.jsonl` verifies (docs/protocol.md, "The chain"). `ok` intact; `warn` partly unproven — rows linked but not sealed, seals with no key to check them, rows with no link, or rows sealed under an old key — and, in the app, whenever rows are going in unsealed because the Keychain refused; **`fail` broken**, naming the first bad line, because only an edit, a removal, an insertion, a reordering or a cut produces one; `skipped` with no decisions. The detail carries the chain head. The app checks the seals with its key; the CLI checks the links and counts the seals as checked only as far as the app's last verdict (`decisions.verified.json`) reaches. Never writes anything |

### macOS only

| id | asserts |
|---|---|
| `app.singleInstance` | one AgentBar is running. Two both watch *and write* `state.d` and overwrite each other's rows |
| `app.accessibility` | Accessibility is granted — needed only for keystroke approval |
| `app.islandPin` | emitted only when the island is pinned to a display that is not connected |

## Protection

`agentbar doctor --protection` (CLI) and **Settings ▸ Protection** (app) answer the
question after Diagnostics': once an agent shows up, what happens when you press
stop, when it loops, when a decoy secret turns up in its output — and where it lets
a call through anyway. Same rules: the ids are the contract, a `warn` or `fail`
carries a fix, nothing is written. What each bridge can do is the `guards` field of
the integrations table (`Diagnostics.Guards`, the CLI's `INTEGRATIONS`), not a table
of its own.

| id | asserts |
|---|---|
| `protect.stop` | `ok` ready; `warn` while `paused` exists, naming who stopped it |
| `protect.snapshots` | rewind points are being taken, and what the backups take on disk: `warn` with `rewind-off`, `fail` with no git |
| `protect.tripwires` | always `ok`; the detail names the loop and burn thresholds and says repo policies apply wherever one exists |
| `protect.canaries` | `ok` naming where decoys are armed (never a value); `skipped` when none are |
| `protect.<agent>` | per agent here: `ok` with what covers it (the event a stop refuses at, rewind, tripwires, what a decoy does) and what does not; `warn` when some of its hooks are missing; `fail` unwired; `skipped` not here or turned off |
| `protect.claude.failopen` | `fail` with `disableAllHooks`, or with `allowManagedHooksOnly` in the managed settings and AgentBar's hooks not in them; `ok` when they are; otherwise **`warn`**: an agent may edit `~/.claude/settings.json` and take the hooks out |
| `protect.codex.failopen` | Codex has accepted the hooks (`ok`), or skips them and lets every call through (`warn`) |
| `protect.copilot.failopen` | always `warn`: a pre-tool hook past its timeout lets the call through |
| `protect.<agent>.tamper` | AgentBar's entries in the agent's config match what the installer last wrote (`hooks.baseline.json`, docs/protocol.md). `warn` naming `removed from` / `edited in` the file; absent until an installer has written a baseline. Shown on an unwired agent too: that is how it got unwired |
| `protect.grok` | only when `~/.grok` exists: AgentBar does not wire Grok Build, and a hook wired by hand fails open unless it sets `failClosed` (`ok` when one does) |

The app's agent list says "Not installed on this Mac." and the CLI's "Not installed
here."; the page folds those into one line. Tests: `ProtectionTests.swift` and the
`doctor --protection` block of `Scripts/test/doctor-test.sh`.

## Two things the two sides deliberately disagree about

Worth knowing before "fixing" either one.

**Trailing commas.** Foundation's `JSONSerialization` accepts a trailing comma;
Node's `JSON.parse` does not. So a config with one is wired by the macOS installer
and skipped by `install-hooks` on Linux. Each `doctor` matches the installer
standing next to it, because a diagnosis that contradicts the installer on the same
machine is worse than one that is merely incomplete.

**Node candidate order.** The macOS installer prefers `/opt/homebrew/bin` and the
CLI lists `/usr/bin` first. That is not an oversight: in the CLI the list only maps
an already-known-good interpreter onto an equivalent alias, so the order cannot
matter, while on macOS it also decides which node gets used at all.

## The escaped-slash trap

`JSONSerialization` escapes forward slashes, so every config the macOS app writes
reads `"\/.agentbar\/hooks\/claude\/"` on disk. The installers never notice — they
match against the *parsed* value — but anything searching the raw text does. The
first live run of `doctor` reported a perfectly wired Mac as entirely unwired.

`wired` no longer searches raw text — it parses the config, which undoes the
escaping — but the interpreter check and OpenCode's marker still do, so both sides
flatten `\/` to `/` first, and both suites keep a regression test that asserts the
raw text really does hide the marker.

## Running it

```bash
agentbar doctor            # human-readable, colored on a TTY
agentbar doctor --json     # what goes into a bug report
agentbar doctor --protection [--json]   # what protects each agent, where it fails open
```

In the app: **Settings ▸ Diagnostics**, with **Copy report** for the same text.

Tests: `Scripts/test/doctor-test.sh` (CLI, in both CI jobs) and
`Tests/AgentBarTests/DiagnosticsTests.swift` (app). Both assert by **id**, never by
wording.

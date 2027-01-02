# The `~/.agentbar` file protocol

AgentBar has no daemon and no IPC: **the folder is the protocol**. Hook scripts
(spawned by each agent's own hook mechanism) write small JSON files; any frontend —
the macOS menu bar app, the cross-platform `agentbar` CLI, a waybar module — reads
them. This document is the normative contract; it is OS-neutral (macOS, Linux).

All writes MUST be atomic (one exception: `mods.d/`, below): write to `<file>.<pid>.tmp` in the same directory, then
`rename(2)` over the final name. Readers never observe partial files and need no
locks. All timestamps (`ts`) are Unix seconds.

```
~/.agentbar/
  state.d/     one JSON per live session        (writer: hooks, or a frontend watcher; reader: frontends)
  requests.d/  one JSON per pending approval    (writer: permission hook — Claude Code, Copilot CLI, Codex CLI)
  answers.d/   one JSON per user decision       (writer: frontends; reader: the hook)
  watcher.json frontend presence heartbeat      (writer: CLI watch/waybar)
  history.jsonl  one line per ended session     (writer: frontends only)
  decisions.jsonl one line per permission decision (writer: frontends only; hash-chained, see "The chain")
  decisions.verified.json  the macOS app's last check of the ledger's seals (writer: the app; reader: the CLI)
  days.jsonl   one line per local day of totals, kept for good (writer: the macOS app only)
  commits.json  when you committed in the projects agents worked in: Unix seconds and the
               repositories' roots, nothing else, kept for good (writer: the macOS app only; mode 0600)
  *.jsonl.lock   the journals' flock sidecars (see "Locking the journals"; never written to)
  history-seen.json  the CLI's previous tick, so one-shot commands can diff
  config-changes.json  the macOS installer's last settings writes, as diffs (writer: the app only; mode 0600)
  hooks/       installed copies of the hook scripts (refreshed by the installer)
  claude-config-dir  optional hint: custom CLAUDE_CONFIG_DIR path (one line)
  wire-disabled  agents the installers leave unwired, one id per line (writer: frontends)
  wire-enabled   integrations that start off and were switched on, one id per line (writer: frontends)
  mods.d/      one JSON per Claude Code session the AgentBar mod sees (writer: the mod; reader: frontends)
  mods/        installed copy of the AgentBar Claude Code mod, and its config.json (writer: frontends)
  stops.d/     one JSON per session the person stopped by itself (writer: frontends; reader: hooks; mode 0700). See "stops.d"
  tasks.d/     what the person lined up for the agents: tasks.json and their photos (AgentBar only; mode 0700)
  prompts.d/   one JSON per session with a prompt from the paired iPhone waiting (writer: frontends; reader: the mod; mode 0700)
  memory-backups/  an agent's instruction file as it was before the paired iPhone changed it, newest 60 (writer: the app; mode 0700)
  shows/       what agents showed the person: a picture and a json each, 40 at most, a week at most (writer: the app; mode 0700)
  marks/       pictures the person sent or drew on from the iPhone, for the agent they were for: 40 at most, a week at most (writer: the app; mode 0700)
  shows/in/    requests of `agentbar show` and their answers (writer: the CLI and the app; see "shows/in")
  shares/      config and process note of pages being shared right now (writer: the app; mode 0700). Internal
  phone-days.json  the last day each paired iPhone was told is ready, so it is said once (writer: the macOS app; 0600). Internal
  phone-told.json  which requests the paired iPhone was notified of, by id, so a restart does not say it twice (writer: the macOS app; 0600). Internal
  desks/       one JSON and one socket per background session (writer: the desk's own process; mode 0700). See docs/desk.md
  computers/   one-use computers: asks/ (writer: `agentbar computer`), answers/ (writer: the app), <id>/ what came out (mode 0700)
  snapshots/   rewind points and tapes, one shadow git repo per project (writer: hooks/snapshot.js; mode 0700)
  rewind-off   present = take no snapshots and keep no tape (writer: frontends)
  events.d/    one JSON per fact a hook or the CLI saw, for the app to seal into decisions.jsonl
  paused       present = stopped: every pre-tool hook refuses (writer: frontends, tripwires; never a link)
  tripwires.json  {loop, burn}: the person's thresholds, 0 = off (writer: frontends)
  canaries.json   decoy values `agentbar canary arm` planted, 0600 (writer: the CLI)
  tripwire/    per-session loop counters (writer: hooks)
  usage.json   the usage block as the app sees it: windows, pace, who spent them (writer: the app)
  hooks.baseline.json  fingerprints of AgentBar's own hook entries per agent config, as the installer last wrote them (writer: the installers)
  widget/widget.json  what the desktop widgets draw (writer: the macOS app; reader: its sandboxed
               widget extension, which may read this folder and nothing else here). Internal: no
               stable format, mode 0600. The extension always reads the real ~/.agentbar/widget/,
               so a copy under AGENTBAR_HOME writes one no widget sees
  capture      present and not past its `until` = hooks append what they are sent to capture.d/ (writer: `agentbar fixtures record` only; 0600)
  capture.d/   one redacted JSONL per agent while a capture runs, deleted when it ends (writer: hooks/capture.js)
```

### Where state lives

`~/.agentbar` is the default. `AGENTBAR_HOME`, set to a non-empty **absolute**
path, replaces that directory itself: everything above (and every other file this
document names, `rules.json`, `sounds/`, `cloud.json` included) lives directly
under it. It exists for test sandboxes and side-by-side dev copies; the app, the
hooks, the CLI and the cloud poller all honour it.

- It moves the state root and nothing else. Agent configs (`~/.claude`,
  `~/.codex`, …) are still found through `HOME` and their own variables.
- Unset or empty means `~/.agentbar`, exactly as before.
- No `~` expansion; trailing slashes are dropped (`/tmp/x/` is `/tmp/x`).
- A relative value is a mistake, and each reader handles it by what it cannot
  afford: a hook ignores it and uses the default (a hook must never fail its
  agent); the CLI and the cloud poller exit non-zero with a one-line error naming
  the variable (a typo must not quietly write into the real directory).
- A hook reads it from its own environment, which is the agent's: an agent started
  with `AGENTBAR_HOME` set reports there, one started without it reports to
  `~/.agentbar`. Hooks never derive the root from where they are installed.
- `agentbar install-hooks`, `wire` and `unwire` refuse to run under a root other
  than `~/.agentbar`: they write the agents' real configs, which would then point
  at hooks under a sandbox. To test installation, borrow `HOME` instead.

## state.d — sessions

File name: `<sessionId>.json` where `sessionId` is sanitized `[A-Za-z0-9_.-]`,
max 64 chars (fallback `"unknown"`). The file name is the session's identity;
`sessionId` inside is informative.

A writer MAY prefix that name (AgentBar's hooks do it for Codex, whose rows a
second writer already named `codex-<thread-id>`), but the prefix is part of the
identity: **every writer for one agent MUST agree on it**, prefix included, or one
session becomes two rows. The cap counts the prefix.

```json
{
  "agent": "claude",           // agent id: claude | codex | copilot | antigravity | cursor | gemini | qwen | opencode | devin,
                               // or any other `[a-z0-9-]{1,32}` id (frontends render unknown ids generically)
  "state": "tool",             // idle | thinking | tool | permission | question | done | error
  "label": "Running command",  // short human hint for the current state ("" ok)
  "project": "AgentBar",       // basename of cwd ("" ok)
  "cwd": "/path/to/project",
  "sessionId": "abc-123",
  "entrypoint": "cli",         // "cli" | "claude-desktop" | "antigravity-app" | "cloud" | "" — which surface hosts it
                               // "claude-desktop" also covers Cowork: the row opens the app, not a terminal
                               // "cloud" = the session runs on another machine — a vendor's infrastructure,
                               // or one of your own hosts mirrored over ssh; the row opens `url`
  "term_program": "WarpTerminal", // $TERM_PROGRAM of the hosting terminal ("" ok)
  "pid": 12345,                // the agent process (hook's ppid) — liveness handle
  "started": true,             // false = session opened but no real activity yet
  "ts": 1784844796,

  "started_at": 1784844700,    // OPTIONAL: unix seconds the session began
  "agent_name": "Aider",       // OPTIONAL: display name for an id the frontend doesn't know, <= 24 chars
  "prompt": "fix the auth bug",// OPTIONAL: latest user prompt, one line, <= 120 chars
  "model": "claude-opus-5",    // OPTIONAL: model name, when the agent reports one
  "recap": "Fixed the auth bug and added 3 regression tests",
                               // OPTIONAL: what the agent last said, one line, <= 160 chars
  "activity": ["Reading", "Searching", "Editing"],
                               // OPTIONAL: the turn's recent tool steps, oldest → newest,
                               // <= 5 short labels, consecutive duplicates collapsed
  "url": "https://app.devin.ai/sessions/abc"
                               // OPTIONAL: where the session lives when it isn't local.
                               // Required for entrypoint "cloud": a row click opens it
                               // One of https, http, ssh, cursor, devin, codex,
                               // vscode — any other scheme is not opened.
}
```

Rules:
- Hooks read the previous file (if any) and merge (`{...prev, ...}`), so fields a
  later event doesn't know (e.g. `entrypoint`) survive.
- `state: "end"` is not written — the session's file is **deleted** instead.
- `error` means the turn ended badly (Claude Code's and Qwen's `StopFailure`,
  OpenCode's `session.error`). It is a *finished* state like `done`, but frontends MUST NOT
  celebrate it: no green tick, no done sound. `label` carries the reason when the
  agent gives one. Writers that can't tell success from failure keep using
  `done`; frontends that predate `error` decode it as `idle`, which is harmless.
  A failure is news, not a standing state: a frontend SHOULD stop leading with the row
  ten minutes after `ts`, or once a session of the same agent was started in the same
  `cwd` after it, and then show it like an `idle` row that says what happened.
  `failure: "limit"` (optional, only with `error`) means a used-up plan limit rather than
  a breakage, with the limit and its reset in `label`: such a row SHOULD be quiet from
  the start. Histories go on counting all of them as failed.
- `started` stays `false` on SessionStart; the first real event flips it. Frontends
  MUST hide sessions with `started: false`. A writer whose agent can open a session
  with a prompt already in flight MUST seed it `true` — that session is working the
  instant it exists, and some agents (Copilot CLI) fire their start and prompt
  events concurrently, so a seed of `false` can land second and hide a live row.
- The optional fields are additive: writers that don't know them simply omit
  them, and frontends MUST render fine without them — old state files and
  third-party writers stay valid. `started_at` is set once (session start, or first
  write for sessions predating the field) and MUST be preserved on merge; elapsed
  time is `now - started_at`, computed by the frontend. `prompt` is the *latest*
  user prompt — it names the task a session is on, and a newer prompt replaces it.
  `recap` is the *latest* turn-end summary — one line of what the agent last said,
  written by the agent's turn-end hook (Claude's Stop) and replaced on each turn
  end. Writers MUST drop it (omit, not carry forward) when a new prompt starts, so
  a working session never advertises the previous turn's result. Absent = the
  writer doesn't know what was said. `activity` follows the same reset rule: it is
  the ring of the *current* task's tool steps (≤ 5 short labels, oldest → newest,
  consecutive duplicates collapsed), and a new prompt starts it clean.
- `todo` (optional): `{done, total, now?}`, the agent's own task list counted —
  Claude Code's `TodoWrite`, which rewrites the list whole each time, or — the
  default since Claude Code 2.1.233 — the list `TaskCreate` / `TaskUpdate` build
  one task at a time (see `tasks`). `now` is the step in progress in the agent's
  words (≤ 60 chars). Carried across events; a `TodoWrite` list is dropped by a
  new prompt, a task list only once every task in it is done.
- `tasks` (optional): `[{id, s, a}]`, the writer's own copy of the task list it
  counts `todo` from — id, status (`pending` | `in_progress` | `completed`) and the
  agent's words for it (≤ 60 chars), at most 50. Read after each call (`post`): a
  create's id is only in its result, a failed update changes nothing, a `deleted`
  status removes the task. Frontends read `todo`, not this.
- `background` (optional, Stop only): `[{type, what}]`, work the finished turn left
  running that will wake the session again — Claude Code's `background_tasks`:
  `type` as it names it (`shell`, `subagent`, `monitor`, `workflow`, …), `what` its
  description, command or subagent type (≤ 60 chars), at most 5. Gone with the
  next event.
- `wakeups` (optional, Stop only): how many scheduled wakeups (`session_crons`) the
  session has, ≤ 99.
- `blocked` (optional): `{tool, what, reason, n, ts}`, the newest call auto mode's
  classifier refused this turn (Claude Code's `PermissionDenied`, 2.1.89 and later):
  `tool` its name (≤ 40), `what` a command's first line, a file's name, a URL or a
  pattern (≤ 80), `reason` the classifier's words (≤ 200), `n` how many this turn
  (≤ 99). The state stays `thinking`: the model is told and carries on. Carried until
  the next prompt. The hook prints nothing, so it never asks for a retry.
- `refused` (optional, Claude Code only): `[{id, tool, input, reason, ts}]`, every
  call auto mode refused that carried a `tool_use_id`, newest last, at most 20, **kept
  across prompts** (unlike `blocked`) so a frontend that was not watching during the
  turn still finds it. `id` is the `tool_use_id` (≤ 128, no whitespace or control
  characters; a refusal without one is not listed — it could not be counted once),
  `tool` its name (≤ 128), `input` only `command`, `file_path` and `url`, each ≤ 2 KB,
  with `notebook_path`/`path`/`filePath` kept as `file_path` (the mod's `input`, so
  one shape function serves both), `reason` the classifier's words (≤ 300). An id
  already listed is not added again. It exists for `decisions.jsonl`: a frontend
  writes each entry there once, as Claude Code's own `deny` with `by: "auto"` (below),
  and MAY remember the ids it took (AgentBar: `.refused-ingested.json` at the state
  root, not in `mods.d`, whose existence reads as the mod having been there).
  Concurrent `PermissionDenied` hooks race on the row like every other event, so a
  refusal can be lost; the ledger is not promised to hold every one.
- `subagentRuns` (optional): `[{id, type, ts, open?, busy?}]`, the subagents working for
  this session, newest last, at most 8. A writer adds or refreshes one on each tool
  event that carries `agent_id` (`type` from `agent_type`, `"subagent"` when absent),
  marks it `busy: true` from a tool's start to its end (since 1.78), drops entries
  older than 120 s (1800 s while `busy`), and clears the list on a new prompt and on the
  turn's end (failed or not). Where the agent announces them (Claude Code's
  `SubagentStart` / `SubagentStop`), a start adds one with `open: true`, which is
  kept for up to 1800 s without news, and a stop removes it; both merge into the
  row and never change its `state`.
- `question` from an MCP server: Claude Code's `Elicitation` (a form, or a URL to
  sign in at) turns the row into a `question` whose `label` is the server's message
  (≤ 80 chars, or `"<server> asks for input"`), and `ElicitationResult` returns it
  to the state it was in, kept meanwhile in `resume`. AgentBar's hook answers no
  elicitation; the person does, in the terminal.
- `fails` (optional): `{streak, at}`, tool calls that failed in a row (Claude Code's
  `PostToolUseFailure`, 2.1.119 and later; Qwen's and Copilot's too) and when the
  newest did, `streak` ≤ 99. A call that goes through drops it; an interrupt
  (`is_interrupt`) counts neither way. **Kept across prompts.** AgentBar's mascot
  sweats at a streak of 3 for five minutes after the newest failure.
- `tests` (optional): `{last, ts}`, the newest test run's verdict — `"red"` or
  `"green"` — for a shell command with `test`, `tests` or `pytest` as a word (the
  rule in `Tests/Fixtures/test-run/cases.json`; such a command's `pre` label is
  `Running tests`). Kept across prompts.
- `comeback` (optional): Unix seconds of the newest comeback — a test run that went
  green after a red one, or a successful `gh pr create`. Kept across prompts; only
  the value moving forward means anything. A frontend MUST NOT celebrate one it
  sees on a row's first read (that is history), and SHOULD throttle what it does
  (AgentBar: confetti in the island, at most once per session per 15 minutes).
- `comebacks` (optional): how many comebacks the session has had in all, an integer
  that only grows. Kept across prompts; Your Day sums the newest count of each
  session (history's `comebacks`).
- `controls`, `control_ack` (optional, `agent: "opencode"` only): what the person can change
  about this session and the id of the last control it took
  ([prompts.d](#promptsd--a-prompt-the-person-typed-on-their-paired-iphone)). Written by the
  plugin in OpenCode 2 while `mods/config.json` says `"prompts": true`, on their own without
  a new `ts`. `model` (`provider/id`), `models` (`{id, name}`, at most 12: the newest chat models of
  the provider the session runs on), `effort` and `efforts` (the levels among its model's
  variants, lightest first, `default` for none picked; left out when it has fewer than two),
  `waits`, `compacting` and `last` as in `mods.d`, `why` also `refused`: OpenCode did not
  take it. `model` and `effort` are what OpenCode's server says the session is set to.
- `stops` (optional): `true` when the writer honours `stops.d` for this session, so that a
  frontend may offer to stop it by itself.
- `edits` (optional): `[{path, ts}]`, the files the session changed lately — an
  `Edit`, `Write`, `MultiEdit` or `NotebookEdit` that went through, absolute paths
  only (≤ 1024 chars), one entry per path (a new edit moves it to the end), newest
  last, at most 20. Kept across prompts. Any writer MAY carry it; a frontend reads
  it to see two live sessions on one file (AgentBar's Collision Radar: two rows
  whose rings hold the same file — compared after `realpath`, case-insensitively —
  within 10 minutes of each other, the later edit under 15 minutes old). A row
  with no ring, from an agent AgentBar has no other source of edits for, is counted
  in its `cwd`'s git working tree while its `state` is working. Codex's hooks report no file for `apply_patch`, so
  AgentBar fills a Codex row's ring from the `apply_patch` calls in its rollout
  (`~/.codex/sessions/…/rollout-…-<thread-id>.jsonl`) — no hook change, nothing
  written back. A git working tree is the nearest folder above a path with a `.git`
  entry; a linked worktree's `.git` is a file, so separate worktrees never share one.
- `started` absent counts as `true`: only an explicit `false` hides a row, so a
  writer that never heard of the field still shows up.
- `agent_name` names an agent the frontend has no entry for. Frontends strip
  control characters, trim, cap it at 24 characters, and fall back to the id when
  it is absent or empty. A known id keeps its own name, sprite and actions; an
  unknown one gets a generic mark and no keystroke approvals.

Frontend pruning (each refresh):
- delete when `pid > 0` and the process no longer exists (`kill(pid, 0)` → ESRCH);
- delete when `ts > 0` and older than **24 h**;
- on session start with no frontend present, hooks sweep `state.d/` of rows whose
  owning process is gone (leftovers from a crash — start honest). Only dead rows:
  another agent's session outlives a frontend restart, and a wipe would hide it.

## requests.d / answers.d — remote approval

Written by the blocking permission hook. File name:
`<sessionId>-<promptId>.json` (both sanitized). **The answer file MUST use exactly
the same file name** — that is how the hook finds its own answer.

Three hosts speak this today and one script serves all of them. Claude Code sends
`PermissionRequest` and reads the decision back wrapped in `hookSpecificOutput`;
Copilot CLI sends `permissionRequest` — camelCase, raw tool ids, no `prompt_id`
(the hook's own pid separates two requests in one turn) — and reads the decision
bare as `{"behavior": …}`. Codex CLI sends `PermissionRequest` in Claude's own
spelling and reads Claude's own envelope, differing only in having no `prompt_id`
(its `turn_id` takes that place) and no suggestion channel. What lands in
`requests.d` is identical apart from `agent`, so frontends need to know nothing
about any of the three dialects.

`ruleSuggestion` is null for Copilot and Codex and always will be: neither output
contract has a channel for a standing rule, so "always" degrades to a one-shot
allow, and a frontend MUST NOT offer an *Always* affordance for a request that
carries no `ruleSuggestion`.

Request:
```json
{
  "sessionId": "abc-123",
  "agent": "claude",
  "toolName": "Bash",
  "display": "Bash: git push origin main",   // one line, <= ~60 chars
  "toolInputPretty": "{ ... }",              // full tool input, capped at 4 KB
  "cwd": "/Users/me/AgentBar",               // the session's directory; ABSENT when unknown
  "filePath": "Sources/AgentBar/Weight.swift", // the file an edit/write names; ABSENT when none
  "context": { "kind": "bash", "command": "git push origin main" },
  "ruleSuggestion": { },                     // verbatim from Claude Code, or null
  "pid": 12345,                              // the claude process
  "hookPid": 12399,                          // the waiting hook — primary liveness handle
  "ts": 1784844796
}
```

`cwd` is the directory the agent is working in, carried since 1.28.0 because a rule
that says "in this repository" cannot be evaluated without it and because every
reader was otherwise joining back through `state.d` on `sessionId` to learn
something the hook already had. A writer that does not know it MUST omit the field
rather than send an empty string: empty is indistinguishable from `/` in a prefix
test, and a rule scoped to one repository would then match every one. A reader that
does not find it falls back to the session join.

`agentId` and `agentType` name the subagent that asked, when one did (Claude
Code's `agent_id` / `agent_type`, sent only from inside a subagent). A writer MUST
omit both for the session's own thread; a type with no id is a session started
with `--agent`, not a subagent.

`filePath` is the file an edit or write names (`tool_input.file_path`,
`notebook_path`, `path` or `filePath`, the first one present), as its own field
because `toolInputPretty` is cut at 4 KB and a cut is not JSON: a reader that
could only parse it there lost the path of every large edit, and the shape a rule
is keyed on with it. A writer MUST omit it when the tool names no file or the path
is implausible (over 1024 chars). A reader that does not find it falls back to
parsing `toolInputPretty`.

`context` is one of: `{kind:"bash", command}`, `{kind:"diff", old, new, more, at?}`,
`{kind:"write", preview}`, `{kind:"question", questions}`, `{kind:"plan", plan}`,
or absent.

A `bash` context MAY carry `description`: the agent's own one-line account of the
command (Claude Code's `tool_input.description`), capped at 200 chars. A writer
MUST omit it when the agent sent none and MUST NOT compose one; a reader shows it
above the command as the agent's words and never treats it as what will run.

A `diff` context MAY carry `rest`: the edits after the first of a `MultiEdit`, as
`[{old, new}]`, at most 4, each side capped at 600 chars (`more` still counts every
edit after the first), and `all: true` when any edit replaces every occurrence
(`replace_all`). A `write` context MAY carry `lines` (the new content's line
count), `exists` (whether a regular file is already there; omitted when the writer
could not tell) and `oldLines` (that file's line count, only for one under 2 MB).
A reader shows what it was given and never infers the rest.

`kind:"plan"` marks a **plan review** (Claude's `ExitPlanMode`): `plan` is the
plan markdown, capped at 8 000 chars. The plan dialog renders in the terminal
alongside the hook's wait (like the question wizard). `deny` becomes a
deny-with-message the model reads as "keep planning". `allow` **cannot** approve
a plan — the approval also picks the next permission mode, which a hook decision
can't express (verified on Claude Code 2.1.234) — so the hook swallows it and
keeps waiting; frontends approve by answering the dialog itself (the macOS app
focuses the session's tab and selects "manually approve edits"). Once the dialog
is answered anywhere, the session's state leaves `permission` and the hook
retires within ~2 s.

`kind:"question"` marks an **answerable question** (Claude's `AskUserQuestion`):
the hook blocks the same way it does for permissions, but the terminal wizard
renders alongside the wait — whoever answers first wins, and the loser's answer
is ignored upstream. `questions` carries what the wizard shows (≤ 4 questions,
≤ 6 options each, strings capped):

```json
{ "kind": "question", "questions": [
  { "question": "Which auth strategy?",   // <= 300 chars
    "header": "Auth",                     // may be ""
    "multiSelect": false,
    "options": [
      { "label": "JWT", "description": "Stateless tokens" }
    ] }
] }
```

Answer (frontend → hook):
```json
{ "behavior": "allow", "rule": { }, "hookPid": 12399 }
{ "behavior": "answer", "answers": [["JWT"]], "hookPid": 12399 }
{ "behavior": "deny", "message": "use pnpm in this repo, not npm", "hookPid": 12399 }
```
`behavior`: `allow` | `always` | `deny` | `defer` | `answer`. `rule` only with
`always`, and the hook accepts it **only** if it structurally equals one of the
request's own `ruleSuggestion` entries (key-order-insensitive) — a forged rule
degrades to a one-shot allow. `answer` only for `kind:"question"` requests:
`answers` is one array of chosen option **labels** per question (exactly one
unless that question's `multiSelect`); labels the request never offered, wrong
counts, or duplicates degrade to `defer`. OPTIONAL `words` is the wizard's "Other":
one string per question, what the human typed in their own words, `""` for none
(`{ "answers": [[]], "words": ["Neither, use sessions"] }`). It stands in for the
label of a single-choice question and beside the labels of a `multiSelect` one, is
flattened and capped like `message`, and may only ever hold what a person typed. `allow` / `always` / `deny` at a `kind:"question"`
request are **swallowed** (deleted, wait continues), the same way `allow` is at
a `kind:"plan"` one: a frontend that speaks only the older verbs must leave the
question answerable rather than silently deferring it while showing "allowed". `defer` (or junk) makes the hook exit silently, falling
back to the agent's normal terminal prompt (for questions: the wizard, which is
already on screen).

`message` is OPTIONAL and only means something with `deny`: what the human wants
done instead. It is the one way a permission hook can steer an agent rather than
stop it — the hook returns it inside the denial, and the agent reads it as the
tool's result. The hook flattens it to one line (control characters and runs of
whitespace become one space), trims it, caps it at 500 characters, and wraps it in
its own words: `The user denied this tool call (via AgentBar) and said: "…". Do not
retry the same call; follow the user's instruction instead.` On a `kind:"plan"` request it is the feedback the plan goes back
with, after the keep-planning message. A `message` that is not a non-empty string
is ignored and the denial goes out bare, exactly as it did before the field
existed; on any other verb it is ignored. Older hooks ignore it too, which is
harmless: the refusal still refuses.

`hookPid` SHOULD echo the request's own `hookPid`. Request names repeat across
the tools of one turn, so a successor hook can be polling the same file name the
frontend answered — the hook **swallows** (deletes, keeps waiting) an answer
naming a hook other than itself, so a frontend that stamps it can never answer a
request it wasn't displaying. Answers without `hookPid` (older frontends) are
accepted as before.

Lifecycle: the hook polls `answers.d` (100 ms), times out after 600 s (env
`AGENTBAR_APPROVAL_TIMEOUT`), and deletes both files on exit (including SIGTERM/
SIGINT). Frontends prune requests whose `hookPid` is dead or older than **660 s**,
and orphaned answers older than 60 s.

## watcher.json — frontend presence

Hooks only offer remote approval (and only block) when *somebody can answer*:
- macOS: the AgentBar app process exists (`pgrep -x AgentBar`), or
- any platform: `watcher.json` has a heartbeat fresher than **60 s**:

```json
{ "pid": 4242, "ts": 1784844796 }
```

`agentbar watch` refreshes it every render tick and removes it (own pid only) on
exit; `agentbar waybar` refreshes it on every poll — keep the module interval
≤ 30 s. Env override for tests: `AGENTBAR_FORCE_APP=1|0`.

## history.jsonl — what happened after state.d forgot

`state.d` is a **live** set. A row is deleted when its process dies or its `ts`
passes 24 h, so an agent that ran yesterday and exited cleanly leaves nothing
behind at all. Two things need a past anyway: "when did this agent last report
anything", which is how a broken integration is told apart from an idle one, and
any account of a day's work. Hence one append-only JSON Lines file.

```json
{ "v": 1, "agent": "codex", "sessionId": "abc-123", "project": "AgentBar",
  "cwd": "/Users/me/src/AgentBar", "label": "build", "prompt": "fix the linker",
  "model": "gpt-5", "startedAt": 1784844000, "endedAt": 1784844796,
  "state": "done", "decayed": false,
  "agentName": "Aider",        // OPTIONAL: the row's `agent_name`, when it had one

  "weight": { "in": 1330, "out": 622024, "cacheWrite": 1453897,
              "cacheRead": 220795232, "src": "claude-transcript" },
                               // OPTIONAL: what the session cost, in the agent's own
                               //   numbers. Absent = nobody could measure it.
  "change": { "files": 7, "added": 210, "removed": 80, "base": "3a30264" },
                               // OPTIONAL: what moved in the repo while it ran.
  "spans": [[1784844010, 1784844300], [1784844500, 1784844790]],
                               // OPTIONAL: when the session was working (thinking or
                               //   tool), as [start, end] pairs in Unix seconds.
  "costUsd": 4.2183,           // OPTIONAL: what the session had cost, US dollars at
                               //   API prices (the Claude Code mod's `cost_usd`).
  "comebacks": 2               // OPTIONAL: the row's `comebacks` when it was written.
}
```

Rules:

- **Frontends write this, hooks never do.** Hooks exit fast (rule 4), and the
  end of a session is precisely the event several agents have no hook for.
- A session is recorded when it reaches `done` or `error`, and again when its row
  disappears. Deliberately **not** on `idle` — that is where a session waits
  *between* turns, and counting it would write a record every time someone paused
  to read the output.
- Appends are `O_APPEND` and whole-line, so two frontends sharing a home cannot
  truncate each other and a crash costs at most the last line. Readers MUST skip
  a line that does not parse rather than giving up on the file.
- A session therefore appears more than once. Readers MUST keep the **last** line
  for a given `sessionId`; the newest wins and duplicates need no coordination.
- `decayed: true` means a frontend watchdog synthesized the ending rather than the
  agent reporting it. A reader that counts those as clean finishes is inventing
  outcomes.
- Writers keep **30 days** and at most **5000 records** in the journal, by an atomic
  replace, and only under the journal lock (below) — as is every append. What falls off
  is first moved to the archive (next section), never dropped; a writer that cannot
  write there MUST leave the journal as it is.
- `spans` is the session's working time so far, carried whole on every line (the
  last line wins, so it must). `startedAt`–`endedAt` is how long the session was
  *open*; a reader that sums that as work counts a window left open all day as a
  day of work. Absent `spans` means *not known*, never "did nothing". A writer
  that does not track them (the Linux CLI) MUST carry forward the newest `spans`
  the file already holds for that session, and omit the key only when there are
  none — a line without them would erase them, since the last line wins.
- `costUsd` follows the same rule: absent means *not measured*, never free, and a
  writer that cannot measure it (the Linux CLI) MUST carry forward the newest value
  the file holds for that session. Readers MUST treat a value that is negative, not
  finite, or a million or more as absent.

### `weight` — what the session cost

Optional and additive: a writer that cannot measure a session **omits the key**. A
reader MUST treat an absent `weight` as *unmeasured*, never as zero — most sessions
will not have one, because only three of the supported agents keep a per-session
number on disk at all (Claude Code's transcript, Codex's rollout file, Copilot CLI's
`session-store.db`). `src` names which of those produced it.

The four counts are stored separately **because the agents do not agree on what a
token is**. Claude reports cache reads alongside everything else; Codex folds cached
input *into* its input count; Copilot keeps every category apart. Writers normalise to
one shape — `in` excludes anything served from cache, `cacheRead` carries it — so that
the components are comparable even though no single pre-summed total would be.

Frontends show `in + out + cacheWrite` and **leave `cacheRead` out**. On one real
session that is the difference between 2.1 M and 222.9 M: cache reads say how long a
conversation is, not how much work it did. A frontend that wants the other number has
it, but must say which one it is showing.

Records for one session supersede each other (last line wins), so `weight` is always
the session's **running total**, never a per-turn delta. That is what makes a total
read before the agent flushed its last message self-correcting.

### `change` — what moved in the repo

Optional on the same terms. `base` is the short commit the span was measured from.

The wording matters and is normative for frontends: this is **what changed in the
repository while the session was open**, not what the agent did. The same working tree
takes edits from the human and from any other session sharing the checkout, and
nothing on disk can separate those — two sessions in one repo will report the same
change. A frontend MUST NOT present it as the agent's own output.

The measurement compares per-file line counts against a baseline, not content, so it
errs low: work that rewrites lines already uncommitted when the session began is not
counted. Exact when the tree was clean at the baseline.

A writer emits it only when it observed the whole span. No baseline (the frontend
started mid-session), a `cwd` that is not a repository, or a history rewritten under
the baseline commit all mean the key is omitted.

`history-seen.json` is an implementation detail of the CLI, not part of the
protocol: a snapshot of the previous tick so that one-shot commands (`status`,
`waybar`) can diff. The macOS app keeps the same snapshot in memory.

### Locking the journals

`history.jsonl` and `decisions.jsonl` are the two files in the folder that are not
written by an atomic replace alone: they are appended to, and a prune reads one,
writes a shorter copy and renames it over the original. An append that lands
between that read and that rename goes into the file being replaced and is lost —
for the ledger, possibly a rule's row, the one row rule 3 promises always exists.
So every writer of either file takes one advisory lock around **every append, every
prune and any removal** (`agentbar forget`):

- The lock is `flock(2)`, exclusive, on a sidecar named after the journal:
  `history.jsonl.lock` and `decisions.jsonl.lock`, created `0644` if missing and
  never deleted or replaced. Not on the journal itself: a prune replaces the
  journal's inode, and a lock on the old one would not exclude a writer that opened
  the new one.
- `flock`, not an `O_EXCL` lockfile: the kernel drops it when its holder dies, so
  there is no stale lock to detect and no pid to trust. It is advisory and only
  means anything between writers that take it; readers take nothing (a reader sees
  the old file or the new one, never half of either).
- **The wait is bounded** (2 s in both frontends; the CLI honours
  `AGENTBAR_LOCK_WAIT=<s>`). A writer still refused at the end of it does what
  writers did before the lock existed: an **append goes ahead unguarded**, because
  losing a row to a possible race is better than losing it for certain, and a
  **prune steps aside**, because whoever holds the lock is pruning. A writer that
  cannot open the sidecar at all (a read-only directory, no helper to take it —
  below) appends and prunes as before.
- No hook writes either journal, and none ever takes this lock: a hook must never
  wait on a frontend (CLAUDE.md rule 4).

The macOS app calls `flock` directly (`JournalLock`). Node has no `flock`, and the
CLI takes no dependencies, so it opens the sidecar itself and hands the descriptor
as fd 3 to a helper that locks it and exits: `flock -x -w <s> 3` (util-linux,
present on practically every Linux), else `perl` with `Fcntl`'s `flock` (stock on
macOS and most distributions). A `flock` belongs to the open file description, not
to the process that took it, so the lock outlives the helper and is released when
the CLI closes its descriptor or exits. A machine with neither helper gets today's
unlocked behaviour. A third-party writer of either journal should take the same
lock the same way.

## decisions.jsonl — what the human decided

One append-only line per permission decision that **actually reached `answers.d`**.
Written by frontends only, same mechanics as `history.jsonl` (O_APPEND, one line at
a time, a torn line costs that line, every append and prune under the journal lock).
Unlike the history, nothing collapses: two
decisions about the same command are two decisions, and counting them is the point.

```json
{"v":1,"ts":1789561881,"agent":"claude","sessionId":"abc-123","project":"AgentBar",
 "cwd":"/Users/me/AgentBar","tool":"Bash","shape":"bash:git push",
 "display":"Bash: git push origin main","decision":"allow","waited":42,"via":"app",
 "rule":"","would":""}
```

- `decision` is one of the verbs the answer carried: `allow` | `always` | `deny` |
  `defer` | `answer` | `watch`. Only `allow`/`always`/`deny` are verdicts; the rest
  are a hand-off, a question, and a note that nothing happened, and a reader
  counting repeats MUST skip them.
- `watch` means a rule in its watching mode matched a request and **deliberately
  did not answer it**; `would` carries what it would have said. It is spelled as
  its own decision rather than as an `allow` with a flag beside it precisely so
  that every reader already switching on the verdicts skips it without being
  changed. A row saying `allow` when nothing was allowed would be a false record.
- A `watch` row is **agreed with** when the human's own answer to the same prompt
  is in the ledger: the first not-yet-paired row with `via` other than `rule`, a
  verdict (`always` counts as `allow`), the same non-empty `sessionId`, `tool` and
  `shape`, a `ts` no earlier than the watch row's and at most 15 minutes after it.
  No such row means the prompt was answered where AgentBar cannot see — the
  terminal, a keystroke, a timeout — and it is counted as unwitnessed, never as
  agreement. The app and `agentbar rules` count it the same way.
- `waited` is seconds between the request's `ts` and the decision — how long the
  agent sat blocked on the human. A request with no `ts`, or one stamped in the
  future, contributes `0` rather than a negative number.
- `shape` is the key repeats are counted by, and it is **normalised on purpose**:
  the first meaningful word of a command (two for a multiplexer — `git push`,
  `npm test`; the second is the first word that is not a flag, and for git the
  word after each `-C` is skipped too, so `git -C sub status` is `git status`), or `<tool>:<folder>/*.<ext>` for an edit or a write. It MUST NOT
  carry arguments, paths or URLs: those never repeat, and they are where a secret
  would be if one were ever typed into a command.
- `display` is the request's own one-line summary, already capped by the hook, kept
  so a count can be shown next to what it refers to.
- `via` names what answered: `app` | `cli` | `phone` | **`rule`** | **`claude`**.
  `phone` is the person's own tap on their paired iPhone (Settings ▸ iPhone App), and
  counts as theirs exactly as `app` does. `rule` means
  nobody was asked — a rule the user wrote answered on their behalf (see `rules.json`
  below). `claude` means Claude Code decided the call itself, before any prompt existed,
  and the AgentBar mod saw it (see `mods.d` below); such a row also carries `by`
  (`rule` — a Claude Code settings rule, named in `claudeRule`; `mode` — the permission
  mode or the tool's own check; `auto` — auto mode's classifier, on a call Claude Code
  would otherwise have asked about: an `allow` the mod saw it let through, or a `deny`
  the hook's `PermissionDenied` reported (`refused` on the `state.d` row, `reason` the
  classifier's words) — one decider, both verdicts, so "auto mode refused `curl` 12×"
  and "ran 38" are read off the same rows; `hook` — a hook or another mod: Claude Code says a
  `PreToolUse` hook decided but not why, and names no mod, so `reason` is often empty), `reason` (Claude Code's sentence, capped at 300 characters) and
  `toolUseId`, which is unique: a frontend writes one row per id, ever. Its `waited`
  is `0`. The `toolUseId`s are one namespace whichever source reported the call
  (`mods.d` or `refused`), and only a frontend writes these rows — no hook does; the
  macOS app is the one that writes them today, the CLI only reads them. A frontend that offers a switch to stop writing rows (AgentBar: *Remember
  what I decided*) applies it to `claude` rows too, and marks their ids as taken
  while it is off, so switching back on does not backfill. Readers cap `claude` rows
  apart from the person's (AgentBar keeps up to 5 000 of each), so a busy day of
  Claude Code's own decisions cannot push the person's record out.
- `agentType` (optional) is the subagent that asked (`code-reviewer`), when the
  request came from inside one; absent for the session's own thread.
- `rule` is the id of that rule, and is empty for every other `via`. It is what
  makes a rule auditable: "what has this rule ever done" is answered by filtering
  the ledger on it, which is why the rules file itself holds no counters.
- A reader that reports how many prompts a person answered, or how long agents
  waited on them, MUST NOT count `via` `rule` or `claude` as the person's (rows written
  before `via` existed, with it empty, are the person's), and counts those two
  **separately**. Nobody waited and nobody was asked; folding
  them in overstates one number and understates the other. For the same reason a
  `claude` row never pairs with a `watch` row as agreement, and never counts towards
  "allowed N× here".

**What is deliberately absent.** Keystroke approvals — the ones AgentBar sends for
agents with no request file (Antigravity, and Codex sessions started before its
hooks were accepted), and a Claude plan approval, which is also a keystroke — write
**no line**. A frontend presses a key at a terminal and never learns what the
terminal did with it; recording that as "the user allowed" would be a claim no
writer is in a position to make. So the ledger covers the agents that speak
`requests.d`, and a reader must not treat its silence about a keystroke-approved
session as "nothing was ever approved there".

Rows are the user's own record of their own decisions. Nothing is sent anywhere, a
frontend MAY offer a switch to stop writing them (AgentBar: **Settings ▸
Approvals**), and `agentbar forget` empties the file.

### The chain (1.67.0 and later)

The ledger is the record of every permission an agent was given, so it also has to
be able to say that nobody has edited it since. Every line written from 1.67.0 on
carries two more fields:

```json
{"decision":"allow", …, "prev":"9b1f…64 hex","mac":"3c0e…64 hex"}
```

- `prev` is the SHA-256, in lowercase hex, of **the previous non-empty line's exact
  bytes** (without its newline) — whatever that line is, a row from an older version
  included. The file's first line has `"prev":""`. A writer computes it under the
  journal lock, from the file as it is at that moment.
- `mac` is an HMAC-SHA256, lowercase hex, over **the line's own bytes without the
  seal**: the writer serialises the row (with `prev`) to one JSON line, computes the
  HMAC over exactly those bytes, and then replaces the closing `}` with
  `,"mac":"<hex>"}`. So the seal is always the last field, and a verifier takes the
  last 74 bytes off and puts the `}` back to get the sealed bytes; no canonical JSON
  is needed, in any language. The key is 32 random bytes the macOS app makes once and
  keeps in its own Keychain item (service `AgentBar-ledger-seal`, account `key`); it
  never leaves the Keychain and never appears in a file.
- **A writer without the key writes the row linked and unsealed** — no `mac`. The
  Linux CLI always does; the app does in the moments before its key is loaded, and
  whenever the Keychain refuses (locked, or an item this build may not read). A
  missing seal never stops a row from being written, delays it, or changes it.
- **Checkpoints** are lines with `"kind":"checkpoint"`, linked and (by the app)
  sealed like any other. They carry no `shape`, so every reader of decisions already
  skips them. `before` is the SHA-256 of every byte in the file above the
  checkpoint. `reason` is one of:
  - `start` — the first linked line in a file that already had rows from before
    1.67. It freezes those rows as they were (`before`) without vouching for what
    they say.
  - `prune` — written by a prune, which drops rows and re-links the rest: the lines
    a reader could not parse stay first, word for word, then this checkpoint, then
    the rows kept. It carries `dropped` (how many rows went), `replaced` (the hash
    of the last line of the file it replaced) and `prior`, how that file verified
    before the drop: `intact`, `partial`, `broken` or `unchecked` (no key), with
    `priorNote` when it was not intact. A kept row is sealed again only when the
    pruner can vouch for it — it was sealed, or covered by a later seal on a chain
    that was not broken. A record that was broken **stays** broken: every later
    verification reports the checkpoint's `prior`. Only the app prunes the ledger.
  - `forget` — what `agentbar forget` leaves: the file is replaced by this one line,
    at line 1, with `dropped` and `replaced`. No decision survives it. The emptying
    is itself on the record, and a reader says so instead of seeing a vanished file.
  - `rekey` — the app made a new key while the file holds seals made with another
    (its Keychain item was deleted). Seals above it are reported as made under a key
    this Mac no longer has, never as edits.
- The app also keeps **the chain head** in its Keychain (account `head-<16 hex>`, one
  per ledger path): the hash and line number of the last line it sealed. Links alone
  cannot see the tail being cut off — what is left still links — so a head that is no
  longer in the file is a break. It is saved after the row is on disk, on a queue of
  its own.

**Verifying.** A verifier walks the lines and reports one of four states, with the
first bad line by number:

| State | Means | `agentbar ledger verify` exits |
|---|---|---|
| `intact` | every link holds, every seal it can check matches, nothing is unsealed after the last seal | 0 |
| `partial` | nothing contradicts the record, but part of it is unproven: rows linked but not sealed after the last seal, seals it has no key to check, rows with no link after the chain began, rows sealed under an old key, a prune or a replacement nobody sealed, or no chain at all yet | 2 |
| `broken` | a link does not hold (a line changed, removed, inserted or moved), a seal does not match, a checkpoint's `before` does not match, a `start` after the chain began, a `forget` anywhere but line 1, a prune whose `prior` was `broken`, or the head is missing from the file | 1 |
| `empty` | no file, or nothing in it (and no head says otherwise) | 0 |

Rows above the chain's first line are counted as "rows before the chain began" and
are not tampering. Unsealed rows **followed by** a sealed one are covered by it — the
seal is over a `prev` that is over them — and count toward `intact`.

`agentbar ledger verify [file] [--json]` checks the links and cannot check the seals:
on macOS the key is in a Keychain item only AgentBar may read without a prompt. So the
app checks the seals itself, at launch and with every six-hourly prune, and leaves its
verdict in `decisions.verified.json`: `status`, `line` and `hash` (the last line it
checked), `sealsChecked`, and `brokenAt`/`why` when it found a break. The CLI counts
seals as checked only up to that line, and only when that line is still in the file
byte for byte; otherwise it reports them as unchecked. The verdict file is a claim the
app made, not a proof the CLI made, and the CLI's output says which is which. The
app's **Diagnostics ▸ Decision record** row and `agentbar doctor` both report the
same verification under the id `ledger.chain`.

Exports carry the head, not the chain: the JSONL export's header line has a `chain`
object (`head`, `line`, `state`, `summary`, `verify`), and its rows are copies without
`prev` or `mac`. The Trust Receipt prints the head as of the end of its period.

## archive/ — what the journals no longer hold

`history.jsonl`, `decisions.jsonl`, `usage-history.jsonl` and `awake.jsonl` are read
whole, often, so they stay short. A line that falls off is appended, byte for byte, to
`archive/<journal>-<year>.jsonl` (the year of the line; folder 0700, files 0600). A
crash between the two writes can move a line twice: a reader MUST drop repeats.

`keep.json` holds how long the archive reaches: `{"days": 365}`, at least 30. No file, or
no number in it, means everything, which is the default. Only the person sets it. It
never touches `days.jsonl`, `cost.json` or `commits.json`. `agentbar forget` also empties
the decisions in the archive.

## days.jsonl — a year of days, as totals

`history.jsonl` and `decisions.jsonl` keep thirty days, the right length for files
that carry prompts and command lines. A year in review (AgentBar Wrapped) needs
each day's totals and nothing else, so the macOS app keeps one line per **local
calendar day**, computed from those two journals the same way Your Day reads them:

```json
{"v":2,"day":"2026-12-01","start":1764543600,
 "sessions":7,"timed":6,"failed":0,"prompts":41,"comebacks":2,
 "agentSeconds":21604,"busySeconds":15320,
 "agents":{"claude":{"sessions":4,"seconds":12011,"turns":[312,95,604],"waitedTurns":1,
                     "errors":0,"cost":6.42,"costSessions":2,"costSeconds":7200},
           "aider":{"name":"Aider","sessions":1,"seconds":900,"turns":[900],"waitedTurns":0,"errors":0}},
 "projects":{"AgentBar":15800,"api":5804},
 "answered":14,"allowed":12,"denied":2,"byRules":7,"autoRefused":3,"waited":312,"waits":[3,5,41],
 "night":1200,"nightTogether":0,"nightPeak":0,"peak":3,"peakAt":1764594660,
 "handsOff":3600,"handsOffAt":1764600000,"handsOffAway":5400,"handsOffOf":15320,
 "longest":7200,"longestAgent":"claude"}
```

- **What it carries is counts, seconds and project names** — never a prompt, label,
  command, `display`, path, `cwd`, session id or model. A project is named as
  `history.jsonl` names it (its `project`, else the last component of its `cwd`).
- Every field means what Your Day means by it: `agentSeconds` and an agent's
  `seconds` are working stretches (`spans`, or Claude Code's transcript) clipped to
  the day, whichever day the session ended, and so are `busySeconds`, `projects`,
  `turns`, `night`, `peak`, `longest`, `prompts` and `handsOff*`. The counts of
  sessions (`sessions`, `timed`, `failed`, an agent's `sessions`), and `errors`,
  `comebacks` and the costs, stand on the day the session **ended**, so a session of
  three days is one session; an agent may have `seconds` and no `sessions` on a day.
  `answered`, `allowed`, `denied`
  and `waits` are the person's own decisions (`via` neither `rule` nor `claude`);
  `byRules` and `autoRefused` are the rules' and auto mode's. `night` is agent time
  between 22:00 and 05:00 local. `handsOff` is the longest stretch with no prompt or
  answer from the person; `handsOffAway` the work done more than ten minutes after
  their last one, out of `handsOffOf`.
- `turns` lists each working stretch of 5 s or more, in whole seconds, at most 400
  a day per agent; `waitedTurns` counts those during which, or within 60 s after
  which, one of that session's requests was asked of the person. `errors` counts
  sessions that ended in `error` and were not `decayed`. `cost`, `costSessions` and
  `costSeconds` are present only when a session carried `costUsd`: the summed cost
  and the working seconds of exactly those sessions. Absent means *not measured*.
- **The last line for a `day` wins**; there is one per day in practice. The file is
  rewritten by an atomic replace, drops no day, and has no lock: only the
  macOS app writes it.
- A day is written only once the journals cover it **whole** — the first midnight
  after their thirty days began — and only if something happened in it. Today and
  yesterday are recomputed on every refresh (launch, every six hours, and when
  Wrapped is opened), and so are the days back to where the sessions heard from
  since yesterday began to work. A line with `v` 1 has only the work of sessions that
  ended that day; it is recomputed once, while the journals still cover it. No other
  day in the file is rewritten, and none by one with less work in it. So the
  file begins where this Mac's record began, and a reader MUST say so rather than
  present a short record as a whole year: AgentBar Wrapped prints "since 14 Oct"
  in its header when its first line is later than 1 January.
- **`"from": "logs"`** marks a day from before AgentBar counted, rebuilt from the agents'
  own logs: its prompts, conversations and projects are whole as far as those logs go,
  its hours only what a transcript that still exists says, and nothing in it is
  estimated. Such a line never replaces one without the key, and a reader MUST say that
  its hours are not all there were. `past.json` (0600) is the importer's own book: when
  it last looked, and the folders agents worked in.
- Losing the file loses the past and nothing else; the next refresh back-fills
  whatever the journals still hold. The Linux CLI neither writes nor reads it.

## mods.d — what Claude Code decided without asking, and what it measures

Claude Code 2.1.287 and later loads **mods**: plugins whose code runs inside its own
process, sees every tool call, and may approve one before a prompt exists. The
AgentBar mod (`Scripts/mods/claude`, opt-in: Settings ▸ Agents ▸ Claude Code mod, or
`agentbar wire claude-mod`) **observes only** — every hook passes Claude Code's own
result through unchanged, but for the model and effort the person picked
([prompts.d](#promptsd--a-prompt-the-person-typed-on-their-paired-iphone)) — and writes one file per session:
`mods.d/<session_id>.json`, where `session_id` is the same id the session's
`state.d` row is named by.

```json
{"v":1,"agent":"claude","session_id":"0fbdbf48-…","ts":1791146583,"mod":"1.36.0",
 "cwd":"/Users/me/AgentBar","ended":false,
 "context":{"percent":16,"tokens":31310,"window":200000},
 "rate_limits":[{"kind":"five_hour","percent_used":62,"resets_at":"2026-10-04T23:00:00.000Z"},
                {"kind":"seven_day","percent_used":28,"resets_at":"2026-10-10T05:00:00.000Z"}],
 "limits_at":1791146580,
 "subagents":0,
 "decisions":[{"id":"toolu_013T…","ts":1791146581,"tool":"Bash",
               "input":{"command":"git status --short"},
               "verdict":"allow","by":"rule","rule":"Bash(git status:*)","reason":""}]}
```

- **Not atomic.** A mod can only rewrite a file in place (Claude Code gives it no
  rename), so this is the one file in the protocol a reader can catch half-written.
  A reader MUST treat a file that does not parse as "no news" and keep what it read
  last; the next write, at most a few seconds later, is whole again.
- `context` and `rate_limits` are Claude Code's own figures (`$.session.usage()`): a
  figure it does not have is left out, never zeroed. `context.limit` is there when Claude
  Code compacts below the model's `window` (at 400,000 tokens of a million, by default);
  `percent` is then of the limit, as in Claude Code's own status line. `rate_limits` is empty off a
  subscription and until the session's first turn has been measured; `resets_at` is
  ISO 8601 as Claude Code gives it. `limits_at` (since 1.78) is when an answer brought them, in
  seconds: a session left open rewrites its file for other reasons, so a reader comparing sessions
  goes by `limits_at` and by `ts` only without it. `percent_used` is 0–100 and may pass 100 on an exceeded spend limit.
- `decisions` is a ring of the newest 200 verdicts Claude Code reached **without a
  prompt**: `allow` or `deny`, never `ask` (an `ask` reaches the person, and from
  there `requests.d`). Most were reached before a prompt was due. One kind comes
  after: an `ask` that the permission mode then settled with nobody prompted —
  auto mode's classifier — written as `allow` with `by: "auto"`. The mod sees the
  `ask` and what the call came to, but not the prompt; it knows none reached the
  person because AgentBar's own permission hook turns the session's `state.d` row
  to `permission` (or `question`) the moment one is due, and the row never did.
  So `by: "auto"` is written only while that row exists — in a session without
  AgentBar's hooks nothing is guessed — and only for a call that ran: a refusal
  comes back as an error result, the same shape as a command that ran and failed,
  so what auto mode refused (and what don't-ask mode refuses) is not among them —
  auto mode's refusals reach the ledger from the hook instead (`refused`). A
  reader must not present the ring as everything that ran unasked. Read-only tools (`Read`, `Glob`, `Grep`, `LS`, `TodoWrite`,
  `NotebookRead`, `WebSearch`, `ToolSearch`, `BashOutput`) are left out: they change
  nothing, and listing every file read would bury the calls that did. `input` keeps
  only `command`, `file_path`, `url` and `description`, each capped at 2 KB; a path
  the call names as `notebook_path`, `path` or `filePath` is kept as `file_path`, in
  that order, so its shape is the one a prompt for the same call gets. `by` is
  as in `decisions.jsonl`: `rule` with `rule` naming the settings rule, `mode`,
  `hook`, or `auto`. A `deny` with `by: "hook"` is how a mod holding a command (and the person
  cancelling it there) shows up. Such a mod acts before Claude Code's own permission
  check, so a call it holds is `by: "hook"` even where a settings rule would also have
  refused it.
- `subagents` counts subagents launched and not yet finished, background ones
  included (`0` when none); foreground ones are dropped when the main turn ends.
- `agents` (optional, since 1.60.0): one entry per subagent counted in `subagents`,
  oldest first, at most 8: `{"type", "what"?, "model"?, "background", "since"}` —
  the subagent type, the Agent call's own few-word `description` (≤ 60 chars, never
  the prompt), the model it resolved to, and when it started (epoch seconds; `0`
  for the first instant). Absent when none runs.
- `failed_agents` (optional): how many subagent turns this session ended in an
  error or were aborted (`turn.complete`'s `reason`). Absent while none has.
- `cost_usd` (optional): what the session has cost so far in US dollars, as Claude
  Code prices it (`session.measure`'s `cost`, rounded to 1/100 of a cent) —
  absent where Claude Code keeps no ledger. On a subscription it is what the same
  turns would have cost at API prices, not what was billed.
- `held`, present only while it lasts: `{"tool", "input", "since"}` (`input` as in
  `decisions`, `since` in epoch seconds) for a call that has not reached Claude
  Code's permission check 3 seconds after it began — something beneath the mod in
  `tool.call` is holding it, typically a mod waiting for the person in its own pane
  (blast-radius holds `rm -r` and force pushes that way). Nothing else reports such a
  wait: the session's `state.d` row still says it is working. A frontend SHOULD show
  the session as waiting on the person while `held` is there **and** the row has not
  been written since `since` — a later write means the call moved on — and MUST NOT
  offer to answer it: there is no request, only the pane in the terminal. A
  `PreToolUse` hook slower than 3 seconds reads as held too.
- `controls`, present only beside `prompts: true`: what the person can change, and how it
  went. `tunes`: model and effort can be changed, not only the conversation compacted (false
  in a session that started before the switch was on). `models`: of `opus`, `sonnet`,
  `haiku`, `fable`, those its own menu offers. `model`, `effort`: as Claude Code asks for
  them, left out until known. `picked: {model?, effort?, since}`: what goes out instead,
  `since` when a turn first began with it, 0 before that. `waits`:
  `{kind, value?}` for each that waits for the turn to end. `compacting`. `last`: `{id, kind,
  value?, ok, why?, ts, before?, after?}`, `why` one of `cancelled`, `expired`,
  `not-offered`, `no-answer`, `hook`, `failed`; `before` and `after` are tokens. An
  organization's limit is applied after the mod: what an answer really ran with is in
  Claude Code's transcript.
- `ended` is set when Claude Code ends the session. The mod cannot delete a file, so
  a frontend removes `mods.d/<id>.json` once the `state.d` row is gone and either
  `ended` is true or `ts` is more than 24 hours old.
- `.prompted-<id>` beside the sidecars is the permission hook's, not the mod's: the
  time in milliseconds of the newest prompt due in that session, written the moment
  the hook starts, whether or not anything is there to answer it — the one place the
  mod learns that an `ask` reached the person. Only where `mods.d/` already exists.
  A frontend removes it with the session's `state.d` row.
- A frontend turns each decision into one `decisions.jsonl` row (`via: "claude"`),
  keyed by `id`, and never again for the same id. It MAY keep its own record of the
  ids it has ledgered (AgentBar: `mods.d/.ingested.json`); a dot-file in `mods.d/` is
  never a sidecar.

The mod reads `mods/config.json` (`{"band": true}` turns on the line it draws above
Claude Code's prompt when *another* session waits on the person — off unless set;
`{"prompts": true}` lets it take prompts from `prompts.d/`, off unless set).
`AGENTBAR_HOME` moves `mods.d/` and `mods/` with everything else.

## prompts.d — a prompt the person typed on their paired iPhone

`prompts.d/<session_id>.json` (0600, folder 0700):
`{id, session, ts, text}`, `ts` in Unix **seconds**. Written by a frontend for a prompt
the person sent and confirmed, and removed by it once taken or after 20 seconds. The
AgentBar mod in that session reads it several times a second while `mods/config.json` says
`"prompts": true`, and its sidecar says so with `prompts: true`. It takes a prompt once,
and only when `session` is its own, `ts` is under 60 seconds away, and `text` is at most
4000 characters, without control characters, not starting with `!` or `/`. Before
submitting it writes `prompt_ack: <id>` into its sidecar: the receipt comes first, so a
crash loses a prompt rather than sending it twice.

Instead of `text` the file may carry a **control**, taken under the same conditions and
with the same receipt:

| `control` | |
| --- | --- |
| `{"kind": "effort", "value": "low"}` | or `medium`, `high`, `xhigh`, `max` |
| `{"kind": "model", "value": "opus"}` | or `sonnet`, `haiku`, `fable`, if `controls.models` has it |
| `{"kind": "compact"}` | no `value` |
| `{"kind": "cancel", "value": "effort"}` | or `model`, `compact`: takes back one that waits |

Anything else, or one with `text` beside it, is ignored. An effort is
taken at once, also in the middle of a turn, and Claude Code sends it with the person's next
message. A model or a compaction
that comes during a turn waits for its end, an hour at most, and a second of the same kind
replaces the first. Model and
effort then hold for the main conversation's requests until the session ends, for as long as
Claude Code itself asks for what it asked for when they were picked: a fallback model, a
skill with its own effort, or `/model` and `/effort` in the terminal go before them. Not
saved anywhere, so a `--resume` starts without them. Claude Code's own status line, its
compaction and subagents that inherit do not know of them.

AgentBar's plugin in **OpenCode 2** takes controls the same way, and no `text`: twice a second,
for the sessions of its own folder that have a row. Its receipt is `control_ack` in that row,
written as soon as the control waits, and `value` is one of that row's `controls.efforts` or
`controls.models`. All three wait for the end of the turn there. It then calls OpenCode's own
`session.switchModel` or `session.compact`, and reports an effort or a model as done only
when `session.get` says the same. They stay with that session in OpenCode, also when it is
opened again. The plugin API of OpenCode 1 has nothing like it, so its rows have no `controls`.

## tasks.d — what the person lined up

`tasks.d/tasks.json` (0600, folder 0700) is AgentBar's own: written whole and renamed into
place, read once at start. **No other program may write it**; to give an agent work from
outside, run the agent. `photos/` beside it holds one small picture per task that has one.

`{"version": 1, "tasks": […]}`. A file of a newer version is left as it is, and nothing is
lined up until AgentBar is updated. One that cannot be read is moved to
`tasks.json.unreadable` and nothing in it is started.

A task goes `waiting` → `handing` → `working` ⇄ `needsYou` → `done` or `failed`. **`handing`
is on the disk, with a new random token, before anything is handed over**, and the token is the
proof afterwards: a new session's `desks/<id>/desk.json` carries it as `task`, and a running
Claude Code session acknowledges it as `prompt_ack` (the id in `prompts.d/`). After a crash
or restart a task found in `handing` is `working` if its proof is there. Without one it is
`unsure`: AgentBar never hands it over a second time by itself, removes the leftover
`prompts.d` file with that token, and asks the person.


## The iPhone link: memory, log, machine, preview

The messages are `PhoneMessage` and `MacMessage` in `PhoneLink/LinkModels.swift`, their
types in `LinkDesk.swift`. What the types do not say:

- A phone that says `takesChanges` after connecting gets the whole `snapshot`, `screen` and
  `talk` once, and after that `changes`, `screenChange` and `talkChange`: what moved since the
  one sent before it on this connection (`LinkChanges.swift`). A `changes` names the time of
  that picture in `from`, and one that does not fit, or is to another picture, is
  answered with `takesChanges` again, and that with a whole `snapshot`; for the other two the
  phone asks for the screen or the talk again. A phone that never says it gets the whole each
  time, and a Mac that does not know the word ignores it.
- `rang` comes after a phone's `push`: the requests for which this Mac opened its Dynamic Island
  in place of a notification, as notes, the last 30. The same ones come on every connection
  until AgentBar on the Mac is started again; the phone files each once.
- `wantOldTalk` takes a found conversation's id, or `s|` and a session's id.
- A session's `controls` (`LinkControls`) are what can be changed about it now; none means
  nothing can. `efforts` and `models` come from the session, so a phone shows them as they
  are and sends one back (`control`). The `result` says only that the session took it: what
  is so, what waits and how the last one ended is in the next `controls`.
- A session's `pull` says how its pull request stands, and what a phone may do about it. No
  `fix` means its agent cannot be asked (`fixChecks`, `fixItself`). `merge` takes `number`, `url`,
  `head` and `base` as they were in the `pull` on screen, and is offered only with `mayMerge` and
  `ready`. An older Mac sends none of these, and then nothing is offered.
- `snapshot.tasks` (`LinkTasks.swift`) is the whole line, in its order; none means the Mac keeps
  no line, and a phone then offers none. `held` is a sentence for the person, `asks` says that
  it wants their word (`goOn` without an id), and `refills` has the Unix second each agent's
  limit refills, only where its provider states one. A state or a `when` the phone does not
  know reads as `unknown` and is shown, not guessed. `task` changes it: `add`, `edit` (with the
  `rev` it was read at; an older one is refused), `move`, `again` and `goOn` are signed,
  `takeBack` and `clear` are not, and the answer is a `result`. `ref` in a draft is the phone's own name for it: the same one twice is
  one task. A time is an absolute Unix second, so a change of time zone moves nothing.
- `wantMemories` is answered with `memories`, everywhere first, then project by project as
  last used. Empty while `snapshot.memoryAllowed` is false. `wantMemory(id)` is answered with
  `memory`; `missing` says why there is no text. `saveMemory` sends the whole new text and the
  `digest` it came with, and is answered with `result`; ask for both again after it. A memory
  with `locked` is refused whatever is sent ([memory.md](memory.md)).
- `wantLog(before)` is answered with `log`, about 60 events, newest first. The next page is
  `wantLog(before: more)`; no `more` is the end. The first page changes as things happen: the
  latest group may grow, and keeps its `id`.
- `wantMac` is answered with `mac` at once and then every 5 seconds until 15 have passed since
  the last `wantMac`. A page that stays open asks again every 10; one that closes just stops.
  A dev server's `title` comes with the answer after the one that first names its port.
- `session.step` is the step of its plan an agent is on, in its own words; absent when it says none.
- `wantDay(range)` is answered once with `day`: "today", "week" (the last seven days), "month"
  (the last thirty) and, where the snapshot has `givesYear`, "year" and "yesterday". A Mac
  without `givesYear` answers an unknown range with today, so a phone does not ask it. The same
  holds for `snapshot.years`, the years there is a record of, newest first and this one always:
  with it a phone may ask for "year-2026", a year that is over, and "all", everything so far,
  whose `bins` are its months, the last one now. Anything longer than a day may carry `cells`,
  the days something happened on with their hours, sessions, prompts, tokens, cost, commits and
  main project; a day left out was empty. `spend`
  is what the logs say was used: whole cents at API list prices, `unpriced` for the tokens no
  known price covers, and `bins` (days, or months of a year), `models`, `projects` and `agents`,
  each of which adds up to `all`. It is absent from an older Mac. A year has no files, lines or
  longest task; `since` is where its record begins, and a project's `sessions` are days there.
- `push` may carry `dayAt`, minutes since midnight on the phone's clock: when the person wants to
  hear that their day is ready. The Mac says it within ten minutes of that or not at all, once
  a day, never of an empty one, as a `quiet` note with `day` set to the date.
- `push.cloud` and `snapshot.push.cloud` agree on notifications through the person's iCloud
  (`LinkCloud`), for when `snapshot.push.ready` is false. The phone says `false` for "make a
  place", the Mac `true` once it is there, and the phone `true` once Apple will tell it. Only then
  is something left. Absent on either side means that it cannot, or is older. There are two zones for a
  pair, `n` and `q` with a hash keyed by the push key. A record holds the sealed text of a
  `LinkPushNote`, the same as `sealed` in a push, with `category` in it. `n` has the places "0" to
  "7", written in turn; `q` has the place "0" with the last `gone`. The phone only reads.
- `wantMachine(since)` is answered with `machine` as `wantMac` is with `mac`: at once (after the
  second a first measure takes), then every 5 seconds until 15 have passed. Ask only a Mac whose
  `mac` has `details: true`; an older one is silent. All processor figures are shares of the whole
  Mac, 0 to 100 on any number of cores, and `agents`, `apps`, `more` and `rest` add up to `cpu`. An
  agent has its own process, everything under it, and what was left running in its project with
  no parent; a program that ended counts for the one that ran it. `rest` is macOS, other
  users and what nobody could be asked about. A `session` is missing where several share one
  process. Names of programs only, never paths or arguments. `course` has the minutes after
  `since`, at most 180; keep them and send the newest `t` with the next ask.
- `wantUsage` is answered once with `usage` (`LinkUsageDetail.swift`): a page that stays open
  asks again. The Mac works it out off its main thread, from what it already keeps, and gives
  the same answer to everybody for 30 seconds. A `span` with `used` is a limit from its start to
  its reset: `used`, `end` and `course` (at most 48 points) are what the provider reported.
  `takers`, their `course` and `sittings` are an estimate: each rise between two readings shared
  out by the tokens the logs hold for that time, weighed at API prices; with `byTime`, by who was
  working. What rose while nobody worked has `unseen`. Tokens and dollars are left out where the
  logs do not cover the whole limit. `unpriced`, beside any `cost`, is how many of the `tokens`
  have no known price and are not in it; it is left out when there are none, and by an older Mac,
  where a day with tokens and no `cost` had no price at all. A provider that states no limit gets the spans `today`
  and `week`, without `used`. Projects and sessions only, by the names and ids a snapshot
  has: no prompt, no path. An older Mac does not answer, and the phone makes its forecast from
  the snapshot (`LinkOutlook`, the same sum on both sides). `asOf` of a snapshot's usage is
  there only once it is `stale`.
- `fetch` is answered with one or more `fetched` under the same `id` (chosen by the phone, 1 to
  64 characters, not one still running). The first has `status` and `headers`, and may have
  a `chunk` too; the last has `done`, and `error` when it ended badly. Chunks are at most 64 KB.
  The body is already unpacked. `method: "CANCEL"` with a running `id` ends it without an
  answer. `path` is path and query, percent-encoded. A redirect arrives as it is: the phone
  follows it only to `localhost` or `127.0.0.1` on a port the Mac offers. Several `Set-Cookie`
  arrive joined by a comma. The phone keeps the cookies. A body may be 512 KB, an answer 32 MB
  and 60 seconds, six run at once and 64 more wait. There is no WebSocket, and only `http`.

- `wantTrail(computer)` is answered with `trail` now and whenever something is done on that
  computer, nil stops (`LinkTrail.swift`). The pictures and files it names come through
  `wantPicture`, by the ids `computer/<id>/step/<picture>` and `computer/<id>/file/<n>`: a
  picture while the computer is open, a file until AgentBar quits.
- `wantWorks(session)` is answered with `works` (`LinkWorks.swift`): the `artifacts` the session
  published and the `files` it finished, newest first, at most 60 of each; empty for a session the
  Mac does not know and for one in the cloud. Ask again for a newer one. An artifact is its
  `url`, `title` and `ts`; one whose address does not pass `LinkWorks.artifact` is dropped by
  both sides. A file has an `id` that means something only to this Mac, `name`, the `folder` it
  is in (its name, no path), `kind`, `bytes`, `ts`, and `gone` when it is no longer there. A
  `kind` the phone does not know is shown as a file. Its bytes come through `wantPicture` by the
  id `work/<id>/<n>`, in pieces, on a road of their own beside the pictures; `error` says why not.
  `n` is the phone's, another each time it asks, so that pieces of an asking it gave up are not
  taken for the next one's.
- `dropPicture(id)` says that nobody waits for these pieces any more. What is already on its way
  may still come. An older Mac ignores both messages: the phone then shows no documents, and
  the pictures come as before.
- `holds(computer)`, unsigned, says the person is about to use its screen: for five seconds
  its agent waits. `LinkComputer.yours` is true meanwhile. A Mac that does not know either
  message ignores it, and the phone then shows no steps.
- `wantSince(moment)` is answered once with `since` (`LinkSince.swift`): what was finished, went
  wrong and waits since then. `done`, `wrong`, `waits` and `files` count everything; `items` are
  the ones with a name, the newest first. The Mac's own "While You Were Away…" is made of the
  same (`SinceFacts.swift`), and `sentences` words it on both sides. The phone keeps the moment
  it last had the app open, per Mac, and asks after ten minutes or more. An older Mac does not
  answer, and the phone then shows nothing.
- A session's `stuck` (`id`, `text`) is there while it goes in circles
  ([stuck-agents.md](stuck-agents.md)). The `id` stays the same for the same trouble. A phone asks
  to be notified with `stuck` in its wish, beside `kinds`, because an older Mac could not read a
  kind it does not know. The note is of the kind `failed` with `stuck` set, its `id` is
  `stuck|` and the session, and it is taken back when the agent gets on.

### Away from home: the mailbox and the fast line

`snapshot.mail` is true when this Mac also waits in the person's iCloud. An older phone skips it,
an older Mac never says it. Both ends are in `LinkMail.swift`, iCloud itself in `CloudMail.swift`.

- One zone for each pair in the private database of `iCloud.com.michalstrnadel.agentbar`. Its
  name and the two keys come from the pairing key (HKDF, salt `agentbar.mail.v1`). Records are
  of the type `Note` with one field `b`: a binary property list, sealed with ChaCha20-Poly1305
  and the record's name as additional data.
- `door`: the Mac's `ServerHello` for the next connection, made beforehand, with an `id`. It is
  good once and replaced as soon as somebody has come in by it.
- A phone begins a `line` with a random name. Its first note carries the `ClientHello` and the
  first sealed frame, names the `door`, and is always written to the same record (`knock`). The
  handshake and the frames are those of every other way; a note holds up to 480 KB of the framed
  stream, with `n` counting from 0 on each side. A piece that is missing for 20 seconds, 50
  seconds of silence, or a newer line ends it. `end` says goodbye.
- `clock` is the Mac's monotonic clock in its notes, and in the phone's the newest it has read.
  The Mac ends a line whose note names one more than 60 seconds ago, or none after the first.
- What is large or live is not asked for there (`PhoneMessage.needsLive`). The phone says
  `wantLive` and gets `live`: an `address` (`https://….trycloudflare.com`) for a WebSocket that
  carries the same link, one frame in one message, or the `problem` in words.

## shows/in — a picture for the person

How `agentbar show` hands a picture to the macOS app ([show.md](show.md)). Folder 0700,
files 0600, `<id>` is `<ms>-<pid>` in digits.

- `<id>.img`: for a picture, its bytes, written before the request. Never a path.
- `<id>.json` (atomically): `{v: 1, id, ts, pid, cwd, session, kind, title, note}`, `ts` in
  Unix **seconds** and under 90 away. `kind` is `picture` or `page`; a page adds `port`
  (1024 to 49151, served by a session), `path` (starts with `/`), `width`, `height` (points,
  200 to 2000 each) and `full`. `pid`, `session` and `cwd` say who asks, and are hints.
- `<id>.now`: the app renamed the request, so it is taken. A writer that still sees its
  `.json` after 6 seconds has no app to talk to and takes it back.
- `<id>.out`: `{ok, text}`, and `id`, `width`, `height` when `ok`. The writer reads it and
  deletes it. The app deletes `.img` and `.now`, and anything older than ten minutes.

## desks — sessions in the background

`desks/<id>.json` (0600, folder 0700; `id` is eight characters of `[a-z0-9]`) is one session
the macOS app started in a terminal of its own ([desk.md](desk.md)): `{v, id, agent, agentName,
project, cwd, lane, startedAt, host, pid, pidStart}`, times in Unix seconds, `host` the process
holding the terminal and `pid` the agent's; once it ended also `exited` (its code, 128 plus the
signal when killed) and `endedAt`. Written by the desk's own process, removed by the app an
hour after the end. `desks/<id>.sock` (0600) is there while it runs. What is said over it is
between the app, `agentbar desk` and that process: no stable format. Nothing on its screen is
ever written here. Readers MUST treat a record without `exited` whose `host` is gone as ended.

The agent reports itself through its hooks like any other session; its row is tied to a desk
by process: the row's `pid`, or one of its parents, is the desk's `pid`. Its `term_program`
is `AgentBar`.

## computers/ — using a one-use computer

`agentbar computer …` writes a question and waits for its answer (`docs/computer.md`):

- `computers/asks/<32 hex>.json` (0600, written as `.tmp` and renamed):
  `{"do":"click","cwd":"/Users/me/site","pid":4242,"id":"1f2e3d4c","with":{"x":190,"y":240}}`.
  `do` is a command of the CLI, `id` a computer (absent: the asker's own), `pid` the
  asking process: the session above it is whom the computer belongs to and ends with.
- The app removes the question when it takes it. One it did not take within 30 seconds of
  its writing is removed and not acted on. A writer whose question is still there after a
  few seconds takes it back: AgentBar is not running. No `asks` folder: they are switched off.
- `computers/answers/<same name>.json`: `{"ok":true,…}` or `{"ok":false,"error":"…"}`. The
  asker removes it. `"person":true` beside an error says that the person had the screen: the
  `click`, `drag`, `type`, `key`, `scroll` or `go` was held for up to 25 seconds and not done, and
  none is until the asker has taken a `shot` since.
- `computers/<id>/`: pictures and files taken out of that computer. Removed a week later.

Everything but `status` and `close` is refused until the person lets agents use them. No
other frontend writes answers.

## rules.json — what the human decided in advance

Optional. One JSON document at `~/.agentbar/rules.json`, written by a frontend and
edited by hand. Its subject is the one thing everything else in this protocol
avoids: **answering without asking.**

```json
{
  "v": 1,
  "rules": [
    {
      "id": "r-3f9c1a",            // unique in the file; names the firing in decisions.jsonl
      "created": 1789646400,
      "decision": "allow",         // allow | deny
      "agent": "",                 // "" = any agent
      "shape": "bash:git status",  // exactly the decisions.jsonl key, same normalisation
      "cwd": "/Users/me/AgentBar", // "" = anywhere, DENIALS ONLY
      "note": "read-only",         // the person's own memo; never sent anywhere
      "tell": "",                  // OPTIONAL, deny only: said to the agent on every refusal
      "mode": "watch"           // on | watch | off; absent means "on"
    }
  ]
}
```

Normative, and the reason each one is here:

- A rule is matched on `shape`, which by design carries **no arguments**. That is
  safe for a denial and not safe on its own for an approval, which is what the
  refusal list below exists for.
- One wildcard exists: `tool:mcp__<server>__*` matches every tool of that MCP
  server (a shape of `tool:mcp__<server>__<tool>`). It is **legal only for
  `decision:"deny"`** — a server's tools are named by the server, and a rule that
  approved tools nobody has seen would approve what it never read. Any other `*`
  in a `tool:` shape refuses the file. (`*` in `edit:src/*.swift` is part of that
  shape's spelling, not a wildcard.)
- `cwd` empty means "any directory" and is **legal only for `decision:"deny"`**.
  Refusing more than the user meant costs a prompt; approving more than they meant
  is the failure this whole file has to not have. A reader MUST refuse a file
  containing an approving rule with no `cwd`.
- A non-empty `cwd` is absolute and **written plainly**: no trailing `/`, no `//`,
  no `.` or `..` part (`/` itself is plain). Directories are compared as text, so
  `/x/repo/` would never match a session in `/x/repo`, and `/x/repo/../other`
  names somewhere the person did not write down. A reader MUST refuse the file
  rather than tidy it — textually, without resolving symlinks.
- A rule MUST NOT be created from a `ruleSuggestion`. Suggestions are produced by
  the agent being guarded; a rule is written from what the person did.
- `mode` is `on` (answers), `watch` (answers nothing and writes down what it
  would have answered) or `off` (does nothing). Absent means `on`. A `mode` that
  is present and unreadable **refuses the file**: a typo must never be read as
  "start answering". `watch` exists because an approving rule cannot be checked by
  reading it — you find out whether it matched what you pictured by watching it
  not answer for a week, which is what everything else that enforces anything
  does before it enforces.
- `tell` is what a **denying** rule says to the agent when it refuses — written to
  the answer as its `message`. It is a field of its own rather than a reuse of
  `note`, because `note` was always private and a memo must not start arriving in
  an agent's context because the format grew. A reader MUST refuse a file in which
  an approving rule carries a non-empty `tell`: an approval has nothing to explain.
  Readers that predate it ignore it, and the rule still refuses.
- The file carries **no counters**. What a rule has done is read back from
  `decisions.jsonl` by its `id`, so intent and record never disagree.
- **A file that does not parse, or that contains one invalid rule, means no rule is
  applied at all.** Not the valid ones, not a best effort: a policy half in force
  leaves someone believing they wrote four rules while three are running, with
  nothing on screen saying which. A frontend SHOULD surface the refusal (AgentBar
  does, in Diagnostics) rather than fail silently, because silence here looks
  exactly like working correctly. "Parses" means strict JSON: a trailing comma, or
  a key written twice in one object, is refused — readers disagree about what
  either means (one JSON library keeps the first of two equal keys, another the
  last), and a rule that says `deny` and then `allow` must not mean one thing to
  the app and another to `agentbar rules`. A field that is present must have its
  type: `"agent": 5` is a refusal, not "any agent".
- `v` is the number `1` exactly; `"1"`, `1.5` and `true` are not it.
- An unknown `v` is refused for the same reason: a later version may add a field
  that *narrows* a rule, and ignoring it would apply a wider rule than was written.

A rule whose `mode` is `watch` is matched exactly as an `on` rule is — including
the live-request re-check below, because the answer being written down has to be
the answer that would have been given — and then writes a `watch` row instead of
an answer.

**Before writing an `allow` answer from a rule, a frontend MUST re-check the live
request** — the command as it will actually run, not its shape — and fall through
to the human on any of: more than one command on the line, or a pipe, redirect,
background or substitution; elevation (`sudo` and friends); a destructive or
history-rewriting subcommand; anything that reaches off the machine; a path outside
the rule's `cwd`; an option in front of a tool's subcommand, except `git -C <dir>`
when every `-C`, applied in order and resolved through `realpath` (`~`, `..`,
symbolic links), names an existing directory inside the request's `cwd` (compared
by path component, not by string prefix); a path that configures permission itself (`~/.agentbar`, an
agent's settings directory, `.git/hooks`, `.git/config`); a plan review or a
question; and anything it cannot parse — an unterminated quote, a line break of
any kind (`\n`, `\r`, `\r\n`), or a request whose text the reader could not keep
exactly (a JSON string that begins with U+FEFF loses it in some decoders, and the
command it leaves is not the one that runs). `deny` skips these checks. The list is not
exhaustive and is expected to grow; the rule is that it may only ever grow.

Today only the macOS app applies rules. `agentbar rules` lists them and says so:
the live-request check is one table, and a second implementation of it is a second
thing to keep byte-identical in the one place where drifting apart means approving
something nobody meant to. (`shape` is already normalised twice — in
`DecisionLedger.swift` and in the CLI — and that is one copy too many already.)
Every rule the two halves both implement — `shape`, reading `rules.json`,
`wire-disabled`, `wire-enabled`, unwiring, session rows — is pinned by one language-neutral fixture
per rule under `Tests/Fixtures/`, which the Swift suite and the CLI suite both read;
a case is added there, never to one side alone.

## wire-disabled — agents the person switched off

Optional. `~/.agentbar/wire-disabled` lists the agents both installers — the macOS
app's on every launch, the CLI's `install-hooks` — must **unwire** instead of wire:

```
# Agents AgentBar leaves unwired, one id per line.
# Written by AgentBar (Settings > Agents) and the agentbar CLI.
cursor
gemini   # a trailing comment too
```

- One agent id per line (the ids above, plus the integration id `claude-mod`, below).
  Everything after `#` is a comment;
  surrounding blanks are trimmed; ids are lowercased; a line that is not
  `^[a-z0-9][a-z0-9_-]*$` is skipped, never trusted.
- An id a reader does not know is **kept** when it rewrites the file, so a newer
  frontend's agent survives an older one saving it.
- Missing or unreadable means nothing is disabled — the behaviour before the file
  existed. Writers write it atomically, mode `0644`, as the two header lines above
  followed by the ids sorted; saving an empty set **deletes** the file, so "nothing
  disabled" has one spelling on disk.
- Unwiring is the inverse of wiring: AgentBar's rules come out of each config (and
  an event, or `hooks`, left empty goes with them), Antigravity loses its
  top-level `agentbar` key, Codex loses the marker block and AgentBar's own
  `notify` line (someone else's stays), and the two files AgentBar owns outright —
  Copilot's `hooks/agentbar.json`, OpenCode's plugin — are deleted. Every change is
  backed up beside the file first, exactly like a wiring write; a file holding
  nothing of AgentBar's is never rewritten. Sessions already running keep the hooks
  they started with.
- CLI: `agentbar unwire <id>` / `agentbar wire <id>` change one agent;
  `install-hooks --skip a,b` adds to the list and `--only a,b` disables every other
  agent it knows (unknown ids in the file stay). Diagnostics report a listed agent as
  `skipped`, never as a failure.

### wire-enabled — integrations that start off

Every agent is wired the moment it is found. One integration is not: `claude-mod`,
the AgentBar Claude Code mod (`mods.d`, above), which runs inside Claude Code's own
process and so waits until somebody asks for it. Asking is written to
`~/.agentbar/wire-enabled`, read and written by exactly the rules of
`wire-disabled` (same parsing, same atomic `0644` write, saved empty is deleted),
with its own header:

```
# Integrations AgentBar wires only because you asked, one id per line.
# Written by AgentBar (Settings > Agents) and the agentbar CLI.
claude-mod
```

- What an installer unwires is `wire-disabled` plus every default-off id that
  `wire-enabled` does not list. **`wire-disabled` wins**: a `claude-mod` line there
  turns it off whatever `wire-enabled` says.
- Switching it on adds the id here and removes it from `wire-disabled`; switching it
  off removes it from here and writes nothing to `wire-disabled` — off is the file
  not naming it. `agentbar wire claude-mod` / `unwire claude-mod` do the same;
  `install-hooks --only …` switches it on when it names `claude-mod` and off when it
  does not; `--skip claude-mod` lists it in `wire-disabled`.
- Why a second file rather than a line planted in `wire-disabled` on first run: a
  planted line has to remember it was planted (and `wire-disabled` saved empty is
  deleted, which would forget it and switch the mod on), and a machine where the CLI
  runs first would have to plant it too. A missing line meaning off needs no memory
  in any reader. An older frontend knows no default-off id, never wires one, and
  never reads this file.
- Wiring `claude-mod` writes one entry into `env.CLAUDE_CODE_PLUGIN_DIRS` (a
  `:`-separated list of absolute paths) of `settings.json` in every Claude config dir
  the installer knows that exists: the person's own entries stay first and in order,
  any entry containing `/.agentbar/mods/` is replaced, and the real
  `~/.agentbar/mods/claude` goes last (never a sandbox's path — a sandbox wires
  nothing). Unwiring removes every entry containing `/.agentbar/mods/`, drops the key
  when it empties, and drops `env` when that empties. An `env` that is not an object,
  or a value that is not a string, is left exactly as it is. Claude Code older than
  2.1.287 does not read the setting, so the installers skip it there.
- Both frontends copy the bundled mod to `~/.agentbar/mods/<name>` on every run,
  replacing a copy that differs and leaving `mods/config.json` alone.

## snapshots/ — rewind

Every hook that sees a turn begin or a shell command about to run hands it to one
engine, `hooks/snapshot.js`; the CLI (`agentbar rewind`) and the macOS app call the
same file, so nobody else writes here.

```
snapshots/
  .key                 32 random bytes, 0600: the tape's redaction key
  <repo-id>.git/       a bare git repository; GIT_WORK_TREE is the project
  <repo-id>.tape       JSONL, one line per shell command run in the project
  <repo-id>.json       {"top", "lastPoint", "lastTs", "lastReason", "common", "linked"?, "mount"?}
  .clean.json          {"ts", "bytes", "limit", "missed", "swept"}: the last cleaning
  .clean.lock          the pid of the cleaning that runs now
```

`common` is the project's git directory, shared by all its worktrees; `linked` is true
in a linked worktree; `mount` is the disk's mount point when that is not the home's disk.

- `<repo-id>` is the first 16 hex digits of the SHA-256 of the project's real
  top-level path (`git rev-parse --show-toplevel`, symlinks resolved). Only git work
  trees get one, and never the home directory or `/`.
- A **point** is a commit on `refs/heads/timeline`. Line 1 of its message is for
  people (`turn · claude · 3f2a1b9c`); the body is JSON `{session, agent, reason,
  ts, cmd?, raw?}`, `reason` one of `turn`, `pre-shell`, `before-rewind`. `ts` is in
  **milliseconds** here (two points can land in one second). A work tree that has
  not changed makes no new point.
- **When:** at a turn's start, in a detached process; and before a shell command
  the engine's table calls risky (`rm`, `mv`, `sed -i`, `git reset|checkout|clean…`,
  package installs, a `>` that replaces a file — the table may only grow),
  synchronously for at most 300 ms (CLAUDE.md rule 4). Over budget, the point is
  abandoned and the command's tape line says so.
- **Never written:** the project's own `.git`. Every `GIT_*` variable is removed
  from the environment of every git call; the project's repository is only asked
  for its top-level path. `.gitignore` applies, so ignored files (often `.env`) are
  neither kept nor restored.
- **Tape line:** `{ts, session, agent, cmd}` plus, for a risky command,
  `risky: true`, `protected` and either `point` or `why` (`timeout`, `busy`). `cmd`
  is redacted before it is written: credentials become `[secret:<hmac8>]`, keyed by
  `.key`, so one secret is always the same marker and never the secret.
- **The bytes as they are:** a store's `info/attributes` switches off line-ending
  changes, filters, `ident` and encodings, so a point holds what was on disk, Git LFS
  files included, and says `raw: true`. Points from before 1.78 lack it: they went through
  the filters, and LFS files lie in `<repo-id>.git/lfs`. A restore of one puts the
  filters back for that checkout and copies LFS files from there; git-lfs is not needed.
  An older store turns raw at its next turn.
- **Worktrees share:** the first turn's point in a new store hard-links the object files of
  the store of the same `common` that has the latest point. Object files are never
  changed, so each store is whole without the others and without the repository.
- **Restore** snapshots the present first (`before-rewind`), so it can be undone;
  writes only inside the work tree; refuses a path whose existing parent resolves
  outside it (a symlinked directory); refuses while a session whose `cwd` is in the
  project is `thinking`/`working`/`compacting`, unless `paused` exists or the caller
  forces it. It reports the sessions with points in the range, and every tape line in
  the range whose command reached outside the project (a push, the network, a
  database, a cloud CLI) as **not undone**.
- **Retention:** `snapshot.js clean` (once a day from the app, at background priority;
  `agentbar rewind --prune` by hand; never a hook):
  1. A store whose folder is gone is deleted 14 days after its last point, or after a
     cleaning first missed the folder when that is later (`missed`). A linked worktree
     whose repository is still here, and a folder in a system temporary directory, go
     3 days after the last point: what was committed is in the repository, and three
     days outlast a weekend. A store without a point goes after a day.
  2. Points older than 14 days are dropped.
  3. While all stores together take more than 10 GB, the oldest go first.

  Never dropped: the newest point of a folder that exists, or that is on a disk that is
  not mounted or cannot be read (only "no such file" counts as gone); the store of a
  gone folder a running session's `cwd` is in; by rule 3, any point of a running session,
  so the total can stay over 10 GB for a while (what running sessions hold in folders
  that are gone does not cost another project its points); by rule 1, the store of an
  ordinary project with a point of a running session. If `state.d` cannot be read,
  nothing is cleaned.
  Dropping points cuts the timeline with git's `shallow` file, so ids stay as they are;
  unreachable objects untouched for an hour are then removed. A run stops after 20
  minutes and may be killed at any moment; the next goes on. What went is a `clean` fact.
  The macOS app excludes `snapshots/` from Time Machine.
- `rewind-off` stops new points and tape lines; existing points stay until
  `agentbar rewind --purge`.
- **Reading one session** (`snapshot.js session <cwd> <session>`, which the Session
  page and `agentbar session` call): the project's points, the session's tape lines
  each with `external` (what no rewind takes back), and file by file what changed
  since the session's newest `turn` point (`turn`) and since its oldest point
  (`overall`) — `{from, sinceTs, files: [{path, status, added, removed, binary, was?}],
  total: {files, added, removed}}`, at most 300 files listed, every one counted. A
  moved file is one, `status: "R"`, and `was` is its old name. The
  diff is the project's, another session's work in it included. It writes nothing
  but the shadow index.
- **Reading one file** (`snapshot.js diff <cwd> <session> turn|whole [file]`, which the
  paired iPhone and the Session page call): without a file the list as above for that one
  span; with one, `file` and `hunks: [{was, line, lines}]`, each line with its sign in
  front, or `long: true` (over 1,500 changed lines or 200 KB), `gone: true` (not a changed
  file), `busy: true`. `key: true` marks a file that holds a private key. As read-only as
  the rest.

## events.d — facts for the ledger

A hook or the CLI holds no key, so it cannot seal a ledger row. It writes what
happened to `events.d/<ms>-<pid>.json` (atomically), and the macOS app turns each
file into a sealed `decisions.jsonl` row and deletes it. Fields: `ts` (ms), `kind`
(`rewind`, `stop`, `resume`, `trip`, `tamper`, `prompt`, `awake`, `memory`, `share`, `desk`, `computer`, `clean`, `control`, `fix`, `merge`, `line`), `via`, and the kind's own
fields — for `rewind`: `repo`, `top`, `to`, `before`, `files`, `sessions`,
`external` (a count); for `stop`: `soft` (sessions refused), `hard` (processes
frozen), `unstoppable`, or for a stop of one session (`stops.d`) `session` and `agent`
instead; for `resume`: `thawed`, `pausedFor` (ms); for `trip`:
`wire` (`policy:protect`, `policy:refuse`, `loop`, `burn`, `canary`), `session`,
`agent`, `what` (a path, a command cut to 200 characters, or where a decoy lives —
never a decoy's value), `rule`, `action` (`refused`, `paused`); for `tamper`: `file`
(`~/<config>`), `agent`, `change` (`removed`: nothing of AgentBar's is left in it;
`edited`: its entries differ from what the installer wrote); for `prompt` (from the paired
iPhone): `session`, `text` (its first 300 characters), `queued` when it waited in line (`via` is `mac` for one written there), and for a new task started from it
`started` (the agent), with `session` empty and `top` its folder; for `awake`: `change`; for
`memory` (an agent's instruction file or note changed from the paired iPhone): `file`
(`~/.claude/CLAUDE.md`), `top` (its project, `""` for one that holds everywhere) and
`change` (`edited`), never what it says; for `share` (a local page opened to
others): `port`, `change` (`started`, with `minutes` and `limited`; `ended`, with `why`),
`top`, and never the link or an address; for `desk` (a background session): `change`
(`ended`), `desk`, `session`, `agent`. A `prompt` typed at one, or that started one, has `desk`
too; for `computer` (a one-use computer): `change`, and `why` it ended; for `clean` (rewind's
backups cleaned): `projects` (stores deleted), `points`, `bytes` freed: counts, never a path; for `control` (a
running agent's effort, model or conversation): `session`, `agent`, `change` ("Asked for high effort"); for `fix` (failing
checks): `session`, `agent`, `change` (`on` and `off` for the switch, `asked` for each time an agent
was told), and with `asked` also `pull` (its address), `number`, `commit` and `itself` (`true` when
the switch did it, with `via: "auto"`); for `merge` (from the paired iPhone): `pull`, `number`,
`commit`, `base`, `method`, `session` and `outcome` (`merged`, or `unknown` when GitHub took it and
had not merged it yet, or did not answer); for `line` (the fast line for a phone that is away):
`change` (`opened`, `closed`), never the address. A frontend that cannot seal (the CLI on Linux) leaves the
files for an app to find; nothing is lost and nothing is sealed by the wrong hand.

In `decisions.jsonl` such a row is an **event row**: `event` names the kind,
`detail` holds the fact as compact JSON, `shape`, `tool` and `decision` repeat the
kind (so an older reader that requires them still parses the line), `display` is a
one-line summary and `toolUseId` is `event:<file name>`, which is what keeps one
file one row. Every reader that counts decisions MUST skip rows with `event`: a
rewind is not a verdict on a request. (`kind` stays the chain's own field, for
checkpoints.)

A ledger reader names each row by what it records — `decision`, or the event — and
holds an event row to its kind: one this version does not know, one whose `detail`
says another kind, or a `rewind` without `to`, a `trip` without `wire` or `action`,
a `tamper` without `file` or `change`, a `prompt` without `session` or `text`, an
`awake` without `change`, a `memory` without `file` or `change`, a `control` or a `fix` without `session` or `change`, a `merge` without `pull` or `commit`,
a `share` without `port` or `change`, a `line` without `change`, a `clean` without `points` or `bytes`, is a gap in what the record proves (partial),
never a break. `agentbar ledger verify --json` carries the counts as `kinds`.

## hooks.baseline.json — AgentBar's hooks, as last written

`{v: 1, files: {"~/<config>": {agent, hash, ts, reported?}}}`. `hash` is the
fingerprint of AgentBar's own entries in that config: for every entry whose command
names `/.agentbar/hooks/`, the line `<event>\t<script after the marker> <args…>` —
never the interpreter in front of it, never an entry of the person's — sorted,
joined by `\n`, SHA-256 in hex; `""` when there are none. Codex adds the line
`notify` when its notify bridge is AgentBar's; a file AgentBar owns outright (the
OpenCode plugin) is `file\t<sha-256 of the file>`. Both installers write it after
every pass and compare before one, so a pass that puts removed hooks back still
reports that they were removed; the app also compares once a minute. A difference
is written once as a `tamper` fact (`reported` holds the fingerprint it was written
for). A config whose agent is gone is an uninstall, not a change.
`Tests/Fixtures/hook-fingerprint` holds both halves to the same hash.

## paused — the stop

`<root>/paused` is the big red button. While it exists, every bridge that runs
before a tool refuses the call, first thing, after one `stat` and nothing else, in
its harness's own words, with the same reason: *"Stopped by the user in AgentBar. Do
not retry this or work around it; wait until the user resumes."*

| Harness | Refused at | How |
|---|---|---|
| Claude Code, Codex, Copilot, Qwen | `PreToolUse` | `hookSpecificOutput.permissionDecision: "deny"` |
| Gemini CLI | `BeforeTool` | `{"decision":"deny","reason"}` |
| Cursor, Grok Build | `preToolUse` | `{"permission":"deny","user_message","agent_message"}` |
| Antigravity | `PreToolUse` | `{"decision":"deny"}` in place of its usual first `allow` |
| OpenCode | `tool.execute.before` (OpenCode 2: the `execute.before` tool hook) | throws; the reason is the tool's error |

The file's content is JSON — `since` (ms), `via`, `frozen` (the processes a hard
stop froze: `pid`, `comm`, `agentPid`, `session`), and `fresh: true` for the moment
between the app writing it and `stop.js` recording the stop — but a hook reads only
that it exists, so an empty or broken file still stops everything.

A **hard** stop also freezes (`SIGSTOP`) the shell commands already running under
an agent: a shell that is a direct child of a session's `pid`, with everything
under it, and only when that `pid` is a command-line agent (`claude`, `codex`,
`gemini`, `node`, …). The agent itself is never frozen — it would lose its
connection — and neither is any shell under an editor or a terminal app, which is
the person's. Cloud sessions and sessions without a live process cannot be stopped;
the stop names them and says why. **Resume** sends `SIGCONT` to exactly the
processes in `frozen` and removes the file.

`Scripts/hooks/stop.js` is the one implementation (`stop [--soft]`, `resume`,
`status`, `plan`); the CLI's `agentbar stop` / `agentbar resume` and the app call
it. A pause is a refusal and never an allow, so it is not an exception to "AgentBar
answers nothing by itself". No `agentbar://` link may stop or resume.

## stops.d — the stop of one session

`<root>/stops.d/<session>.json` stops one session, `<session>` being the name of its
row in `state.d`. Its content is JSON — `since` (ms), `via` (`app`, `phone`), `now`
(it was interrupted at its desk as well) — but a hook reads only that it exists.

A bridge that honours it writes **`stops: true`** in its rows, and a frontend offers the
stop only where a row says so. While the file exists, that bridge:

| Harness | Before a tool | After a tool | At the turn's end |
|---|---|---|---|
| Claude Code | `continue: false`, `stopReason`, and a `deny` | `continue: false` | row `idle`, `Stopped` |
| Codex, Copilot | a `deny` alone | nothing | row `idle`, `Stopped` |
| Gemini CLI | `continue: false`, `stopReason`, `decision: "deny"` | `continue: false` | row `idle`, `Stopped` |

Codex 0.157.0 finds the whole answer invalid when `continue` stands beside a refusal, and
runs the tool. Claude Code says no `Stop` after `continue: false`, so its bridge writes the
row at once; a subagent's end leaves the parent's row alone.

The bridge removes the file when the person writes to the session (`UserPromptSubmit`,
`BeforeAgent`) and when the session ends. A Claude Code prompt that begins with `<` is the
harness's own (a finished background task) and lifts nothing. Frontends MUST NOT remove the
file of a session that is still there. Bridges without a prompt event (Cursor, Antigravity)
cannot tell when to lift a stop and do not take part. `paused` comes first where both exist.

## usage.json — what the usage block knows

Written by the app after each refresh that changed something, atomically, 0600.
`v` (1), `ts` (ms), `providers[]`: `provider`, `text`, `note?`, `stale`, `asOf`
(ms), `windows[]`: `name`, `usedPercent`, `resetsAt` (ms or null), `expired`,
`durationSec?`, `pace?` {`expected`, `delta`, `runsOutAt`, `sentence`,
`describe`}, `forecast?` {`runsOutAt`, `perHour`, `sentence`}, `spentBy?`
[{`label`, `percent`}]. Readers treat a file older than ten minutes as absent. It
holds no token and no account address; `label` is a project name or `elsewhere`.

## Tripwires

Things that stop an agent without a click, because someone wrote them down first.
Every one of them refuses, sends to the person, or stops; **none can approve**.
`Scripts/hooks/tripwire.js` is the implementation the hooks share.

- **Repo policy**, `<repo>/.agentbar/policy.yml`, found by walking up from the
  tool's cwd and stopping at the first `.git`. Keys: `protect` (globs, from the repo
  root, refused for every write tool), `refuse` (shell command patterns, refused),
  `ask` (patterns sent to the person, where the harness can ask; refused where it
  cannot), `loop` (a stricter loop limit). A pattern is a substring or `/a regex/`.
  Any other key is ignored, `allow` explicitly: whoever wrote the repo is not the
  person running the agent. `agentbar policy check` prints what each line does.
  A policy refusal refuses that call only.
- **Loop**: the same shell command (whitespace folded) `tripwires.json` `loop` times
  in a row in one session — or the policy's `loop`, whichever is lower — refuses the
  call, writes a `trip` and `paused`: everyone stops.
- **Burn**: the app sums what each session's cost rose by over the last hour; past
  `tripwires.json` `burn` dollars, a `trip` and `paused`.
- **Canary**: `agentbar canary arm` appends an `[agentbar-decoy]` profile to
  `~/.aws/credentials` and writes `~/.ssh/id_ed25519_decoy` (never over anything that
  exists), and keeps the values in `canaries.json`. A post-tool hook that sees one in
  a tool's output writes a `trip` and `paused`, and blocks or masks the output where
  the harness allows (Claude Code: `decision: block`; Gemini: `AfterTool` deny;
  OpenCode: the value replaced by `[decoy]`). Not caught: a command that sends a file
  without printing it. `agentbar canary disarm` removes exactly what arm wrote.

A tripwire's `paused` carries `via: "tripwire:<wire>"`, so a frontend can say why
everything stopped. It is soft: freezing running commands stays the person's act.

## capture — recording fixtures

`agentbar fixtures record <agent>` exists so a contributor can see what a harness
really sends its hooks (docs/adding-an-agent.md). It writes `<root>/capture`, 0600:
`{agent, until (ms), pid, started}`. While that file exists and `until` is in the
future, a hook that has the payload calls `Scripts/hooks/capture.js`, which appends
one line to `capture.d/<agent>.jsonl`: `{ts, agent, event, argv, payload}`. Every
string in it went through the rewind tape's `redact`; a value whose key names a
secret (`token`, `password`, `api_key`, `authorization`, `cookie`, …) is `[secret]`;
the home folder is written `~`; strings over 4000 characters are cut. No engine to
redact with means no line. A capture file stops growing at 8 MB.

The flag changes no agent's configuration, and nothing but the CLI writes it: no
link, rule or agent output may. A hook reads it with one open; a missing, broken or
expired file means no capture, so a record that was killed leaves nothing on. The
append is bounded, writes nothing to stdout, and any error in it is swallowed. When
the window ends (or on Ctrl-C, or `agentbar fixtures off`) the CLI removes the flag,
writes one file per event and payload shape, and deletes `capture.d/<agent>.jsonl`.

## Adding a frontend or an agent

A new frontend only needs: read `state.d` (apply the pruning rules), optionally
read `requests.d` and write `answers.d`, and maintain `watcher.json` if it wants
hooks to block for it. A new agent only needs a bridge script that maps its hook
events onto the `state.d` schema above (see `Scripts/hooks/*/` for examples).

### Bring your own agent

An agent AgentBar has never heard of needs no entry anywhere: any `[a-z0-9-]` id is
valid, and frontends render it with a generic mark and its `agent_name`. The CLI's
`agentbar report` writes the row with the same mechanics as the hooks (atomic
write, merge, `started_at` kept, values one-lined and capped). Wrapping any
command-line agent:

```bash
#!/bin/bash
# aider-bar: run aider, show it in AgentBar while it runs.
r() { agentbar report --agent aider --name Aider --pid $$ "$@"; }   # $$: this wrapper
r --state thinking --prompt "$*"
r --state tool --label "Running"
aider "$@"; code=$?
if [ "$code" -eq 0 ]; then r --state done --recap "aider finished"
else r --state error --label "exit $code"; fi
sleep 5; r --state end
```

`--pid` matters: without it the row carries the CLI's parent pid, which for a
one-shot call from a pipeline or a tool runner may be a process that is gone a
moment later — and the row with it. Give it a pid that lives exactly as long as
the agent (the agent's own, or a wrapper's like `$$` above), so the normal
liveness pruning removes the row if the wrapper is killed before it reports `end`. The default row name is
`<agent>-<basename of cwd>`, stable across one-shot calls from the same
directory; pass `--session` to keep two runs in one directory apart.

Four of these ship in `Scripts/hooks/`, each with a README naming the vendor
signal it reads: `aider/` (a wrapper on Aider's `--notifications-command` and its
input history), `goose/` (a goose hooks plugin), `cline/` (Cline's task hooks, both
the extension's and the CLI's payloads) and `amp/` (an Amp plugin). None answers
anything: where a bridge sits on an event that takes a decision (goose's and
Cline's `PreToolUse`), it gives only the agent's own documented "carry on", and
Amp's deciding `tool.call` is not listened to at all. Each passes a `--pid` that
lives as long as the agent.

A writer that would rather not shell out writes the file itself:
`~/.agentbar/state.d/<sessionId>.json`, written to a temp file in the same folder
and renamed over the target:

```json
{ "agent": "aider", "agent_name": "Aider", "state": "tool", "label": "Editing",
  "project": "myproj", "cwd": "/home/me/myproj", "sessionId": "aider-myproj",
  "pid": 4242, "started": true, "started_at": 1784844700, "ts": 1784844796 }
```

Delete the file for `end`. Lone UTF-16 surrogates must never reach the file (cut
on code points, not code units): one makes the macOS app reject the whole row.

**Approvals are not possible this way, by design.** There is no `permission`
state in `agentbar report`, and a row alone never creates a request: an approval
is a rendezvous with a hook that blocks the agent while the human decides
(`requests.d`, above). A wrapper has nothing waiting on the answer, so offering
one would be a button that does nothing. Use `question` when the agent waits on its
user. Approvals need a native bridge that blocks the agent's own permission step.

An agent with no usable hook mechanism can still be covered by a **watcher** in
the frontend that upserts `state.d` files itself — same schema, same pruning
rules. AgentBar does this for Antigravity (sparse hooks) and for Claude Cowork,
which hands every session a throwaway config directory so there is nothing to
install into. A watcher MUST leave newer hook writes alone and SHOULD stamp a
`pid` that dies with the session, so the normal pruning rules clean up after it.

Sessions that run on a vendor's infrastructure (cloud agents) are the same
pattern taken out of process: an external poller writes rows with
`entrypoint: "cloud"`, a `url`, `cwd: ""` (there is no local checkout — a
non-empty cwd would advertise the wrong git branch), and the **poller's own
pid** — rows die with the poller. Cloud writers MUST NOT write `requests.d`:
remote approval is a rendezvous with a blocking local hook, and no such hook
exists for a cloud session. Use `question` (not `permission`) when a cloud
session waits on its user, so frontends never offer a keystroke approval that
has nowhere to land.

That is a MUST on writers, and anybody may write a row — so a frontend SHOULD
refuse to aim a keystroke at a row carrying `entrypoint: "cloud"` whatever its
`state` says, rather than trust every writer to have read this paragraph. Both of
AgentBar's halves do: the poller rewrites `permission` to `question` as it builds
the row, and the app checks the entrypoint before it types anything
(`AgentActions.mayKeystroke`).

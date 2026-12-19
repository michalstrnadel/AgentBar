# v2 plan — the safety net for autonomous coding agents

Status: **plan, revision 2.** Written 2026-12-19 on `docs/v2-plan`. Nothing in here
is built yet. Four decisions at the end are the owner's.

One line: AgentBar goes from *one approval queue* to **record · watch · stop ·
rewind** — local, across vendors, zero telemetry. Approvals stay, as the exception.

Revision 2 (owner, 2026-12-19): **the whole of M0–M7, not a slice.** No launch event:
the product ships as ordinary releases to the GitHub repo, the existing site
(michalstrnadel.com/agentbar) is updated, and a few posts go out. It is built for the
owner and the people already using it, so the launch kit, launch calendar, star-based
kill criteria and legal work (trademark searches, mascot replacement) are gone.

---

## 1. Scope and order

All eight milestones are in. The order follows dependencies, not a launch:

| # | What | Size | Depends on | Ships as |
|---|---|---|---|---|
| 0 | Brand constant (prep only, nothing renamed) | S | — | internal PR |
| 1 | M1 REWIND (CLI first, then island/menu) | L | — | release |
| 2 | M2 big red button + tripwires + repo policy + tamper | L | events.d from M1 | release |
| 3 | M3 lanes (reshaped, §5.3) | M | — | release |
| 4 | M4 phone: stop all, rewind last turn — **deferred** (owner, 2026-12-19: phone approvals already exist) | M | M1, M2 | later |
| 5 | M5 incident cards + morning report | M | M1, M2 ledger kinds | release |
| 6 | M6 Raycast extension + `agentbar mcp` + ACP note | M | CLI verbs of M1, M2 | release + Raycast Store PR |
| 7 | M7 contributor kit, Extras menu, README/site/posts | M | everything above | release |

M1 and M2 are the spine and go first, one after the other. After them, M3, M5 and
M6 do not touch each other's files and can run side by side in worktrees; M4 needs
M1 and M2 only. M7's docs part is written last, because it describes what exists.

M0 is not a separate spike: each milestone's first PR adds its rows to
`docs/plans/m0-capability-matrix.md`, measured on current binaries, and the feature's
tests encode what was measured. The matrix grows with the code instead of before it.

**How each milestone lands:** its own branch → PR → CHANGELOG entry → a release
through `Scripts/release.sh`, so people using it get each piece as soon as it works,
not all at once at the end.

## 2. Landscape (December 2026), condensed

From the two research reports (2026-12-18) and the vault notes of 2026-11-20:

- **Passive recording is taken.** unworldly, agent-blackbox, agentfdr, brain0,
  Honeycomb Agent Timeline all claim "flight recorder"; every major harness exports
  OTel. Do not lead with recording, and do not invent a log standard.
- **Native rewind has a hole.** Claude Code and Gemini CLI `/rewind` do not cover
  Bash or most subagent edits; Codex CLI has none (its `/undo` was pulled for
  corrupting `.git`). Cross-harness, shell-aware rewind exists only inside AgentsRoom
  (a paid IDE) and microVM sandboxes. → **M1 is the wedge.**
- **Honeytokens work and are locked up.** Anthropic's 2026-12-03 study: ~93% of
  exfiltrations stopped, Claude Enterprise only. No local cross-harness tool. → **M2.**
- **Hosts are coming for the surface.** Raycast Agents (2026-12-17, free), Block
  Buzz, Warp 2.0, YC's HumanLayer/CodeLayer, Zenbu, Superset, Linzumi, Runtime. They
  run agents; we sit under whatever runs them. Being their complement, not their rival,
  is the positioning — which is also why lanes need care (§5.3).
- **Hooks survive auto/YOLO** on Claude Code, Codex (once trusted via `/hooks`),
  Grok Build TUI and OpenCode. Fail-open risks: Copilot hook timeout always fails open;
  Grok Build fails open unless `failClosed`; Claude Code lets an agent edit
  `.claude/settings.json` without `allowManagedHooksOnly`. → tamper signal, `doctor`.

## 3. Architecture after v2

Today: hooks write `state.d/`, `requests.d/`; frontends (app, CLI) read them and
write `answers.d/`; the app seals `decisions.jsonl`. v2 keeps that shape — the folder
stays the protocol — and adds four things under the state root:

```
<root>/                         ~/.agentbar today, Brand.dataDir after phase 0
  snapshots/<repo-id>.git       shadow git, GIT_WORK_TREE = the project (M1)
  snapshots/<repo-id>.tape      JSONL: every shell command seen in that repo, redacted (M1)
  paused                        the circuit breaker; present = every pre-tool hook refuses (M2)
  canaries.json                 decoy token values, 0600 (M2)
  events.d/<ts>-<pid>.json      hook-written facts the app seals into the ledger (M1/M2)
```

Rules that hold across all of it:

- **The project's `.git` is never written.** Snapshots read the work tree only; the
  one call into the project's repo is `git rev-parse --show-toplevel`, read-only, with
  every `GIT_*` variable stripped from the environment.
- **Hooks never seal.** They have no key (`docs/protocol.md`). They drop a fact into
  `events.d/`; the app ingests it into `decisions.jsonl` as a sealed row, the same way
  it already turns `refused` entries on a state row into ledger rows. The CLI on Linux
  writes the row linked and unsealed, as today.
- **Rule 3 is unchanged.** Every new thing that answers is a *refusal*: the paused
  flag, a tripwire, a repo policy. A refusal may be broad; nothing new may approve.

## 4. Data model and ledger

New `decisions.jsonl` kinds (protocol additions, optional fields only):

| kind | written when | key fields |
|---|---|---|
| `rewind` | a restore ran | `repo`, `to` (point id), `before` (undo point), `files` (count), `sessions` (ids in range), `external` (flagged commands) |
| `stop` / `resume` | the button, any surface | `via` (`app`/`cli`/`phone`/`hotkey`/`link`), `soft` (sessions refused), `hard` (pids frozen), `unstoppable` (cloud rows + why) |
| `trip` | a tripwire fired | `wire` (`canary`/`policy:<id>`/`loop`/`burn`), `session`, `agent`, `what` (redacted), `action` (`refused`/`paused`) |
| `tamper` | our hooks/policy changed under us | `file`, `agent` if known, `change` (`removed`/`edited`) |

Snapshots themselves are **not** ledger rows — one per turn would bury the decisions.
The shadow repo is their record; `rewind` rows point into it.

Snapshot point = a commit on `refs/heads/timeline` in the shadow repo. Message line 1
is human (`turn · codex · 3f2a…`), the body is JSON: `{session, agent, reason
("turn"|"pre-shell"|"before-rewind"), cmd?, ts}`. An unchanged tree makes no commit
(the previous point already is that state).

## 5. Per-milestone design

### 5.0 Brand constant (prep)

The name is still undecided (the GitHub search for "agentbar" puts two other repos
ahead of this one). Whatever is decided, a rename should be one small PR, so
everything it touches goes behind one constant per runtime now. Nothing is renamed,
and no candidate name appears anywhere:

- `Sources/AgentBar/Brand.swift` — `name`, `cliName`, `dataDirName`, `urlScheme`,
  `caskName`, `site`, `repo`. User-facing strings read from it.
- `Scripts/hooks/brand.js` (copied with the hooks) and a block at the top of
  `Scripts/cli/agentbar` — the same keys. Today `.agentbar` appears in 70 files,
  `agentbar://` in 15, the bundle id in 39; these collapse to the constants.
- **The bundle id stays `com.michalstrnadel.agentbar` for good.** Users never see it,
  and changing it orphans the Keychain item that holds the ledger key, every TCC grant
  (Accessibility, Automation), and the login item. A rename does not need it.

Migration, planned not executed:

1. Lock the new identities (domain, GitHub org, cask, npm, handles) on one day.
2. Rename the GitHub repo (never delete or recreate `AgentBar`, which kills redirects);
   301 the old site path.
3. Data dir: first launch of the renamed app moves `~/.agentbar` → new dir and leaves
   a symlink at the old path for 2–3 versions, so hook paths already written into
   agent configs keep working until the installer rewrites them. `AGENTBAR_HOME` stays
   honoured as an alias of the new variable.
4. CLI: new binary name, `agentbar` kept as an alias that prints one deprecation line,
   for 2–3 versions.
5. Homebrew: keep the old cask with a caveat pointing to the new one; publish the new.
6. Same release: Windows port and its Microsoft Store entry; README "Formerly AgentBar."
7. URL scheme: register both schemes for 2–3 versions.

### 5.1 M1 — REWIND

**Capture.** `claude/update.js` already serves Claude Code, Codex (via `codex/hook.js`),
Copilot CLI and Qwen Code, so one call there covers four harnesses; Gemini, Cursor/
Grok Build and OpenCode get the same call from their own bridges.

- On `prompt` (turn start): snapshot, **detached** — the agent's first tool call is
  seconds away, so the hook exits at once (rule 4 intact).
- On `pre` for a shell tool whose command matches the risky table (`rm`, `mv`, `cp`
  over, `sed -i`, `perl -i`, `truncate`, `find … -delete`, `git reset|checkout|clean|
  restore|stash|switch|rebase`, package managers, `>` redirect): snapshot
  **synchronously, bounded** (decision 2). Over budget → the snapshot is abandoned,
  the hook exits, and the tape notes "unprotected" for that command.
- On every shell `pre`: append `{ts, session, agent, cmd}` to the repo's tape,
  redacted (secret patterns → `[secret:<hmac8>]`, the HMAC keyed per install).
- Only inside a git work tree. A session in `~` or `/` gets no snapshots — a shadow
  of a home directory is a disk-filler, not a safety net.

**Shadow repo.** `git init --bare`, `core.bare=false`, `gc.auto=0` (pruning runs in the
app when idle, never in a hook), `core.untrackedCache=true`, an `info/exclude` with
heavy dirs (`node_modules`, `.venv`, `target`, `dist`, `build`, `.next`,
`DerivedData`). The project's own `.gitignore` files apply because they live in the
work tree. A stale `index.lock` older than 60 s is removed (a timed-out snapshot left it).

**Restore** (`agentbar rewind <id>`):

1. Refuse while a session in that repo is working, unless paused (the agent would keep
   writing over the restore). Offer the button.
2. Snapshot now (`before-rewind`) — this is the undo of the undo.
3. Diff `<id>` against now (`--no-renames -z`). Files added since → removed; changed
   or deleted → checked out from `<id>`. Paths are checked to resolve inside the work
   tree; a symlink pointing out is refused. Ignored files are never touched.
4. Print and ledger what happened, including the honest part:
   - **Sessions in range** — every session with a point between `<id>` and now, so
     reverting one agent's turn visibly takes the other agent's work with it.
     `--only-session` restores only paths that session's own points changed
     (best-effort: a file both touched is listed as shared, not silently picked).
   - **Not undone** — tape commands in range that reach outside the tree: `git push`,
     `curl`/`wget`/`http`, DB clients, `gh`, `docker push`, `kubectl`, `terraform`,
     cloud CLIs, global installs. Each with what to do by hand.
   - **Not covered** — gitignored files (`.env` usually is), files outside the repo.

`--dry-run` stops after step 3's diff. `--list` shows points, newest first, per
session, with file counts.

**UI.** A row's menu gets **Rewind…** (opens the island card with the point list and
diff stat; restore is a held button, `HoldButton`, like a high-reach Allow). Your Day
counts rewinds.

**Perf.** Budget p50 < 200 ms for an incremental snapshot on a mid-size repo. Measure
and publish: this repo (542 tracked files), a ~10k-file web app, a ~50k-file monorepo;
first snapshot (full hash) separately — it always runs detached. APFS `clonefile(2)`
gets measured as the brief asks, but it is not the default: it copies `.git` and
ignored trees and gives no diff to preview.

**Linux.** Identical (git + node). Windows port: later, in its own repo.

**Kill.** Any confirmed loss of user work or any write to a project's `.git` → behind
an experimental flag the same day. Incremental p95 > 500 ms on the mid repo → drop
pre-shell snapshots, keep turn snapshots.

### 5.2 M2 — big red button, tripwires, tamper signal

**Soft stop.** `paused` holds `{since, via, by}`. Every pre-tool hook checks it first
(one `stat`) and refuses with a reason the agent can read: *"Stopped by the user in
AgentBar. Wait; do not retry."* Per harness: Claude/Codex/Copilot/Qwen PreToolUse
deny; Gemini BeforeTool deny; Cursor/Grok `beforeShellExecution`/`preToolUse` deny;
OpenCode `tool.execute.before` throws. This is a refusal — rule 3 allows it.

**Hard stop.** SIGSTOP on the **shell subtrees** under each local agent pid (walked
from `ps`/`/proc`), never the agent process itself (it would drop its API stream) and
never an editor. Resume = SIGCONT, then delete `paused`. Detached daemons
(`setsid`) and cloud rows are listed as **not stoppable, and why**.

**Surfaces.** Island (a red control in the footer, held), menu row, global hotkey (off
until set, like the others), CLI `agentbar stop --all` / `resume`, phone (M4),
Raycast (M6), Shortcuts. `agentbar://stop` **only opens a confirm card** — a link may
show, never act (`URLCommands`); `resume` has no link at all. Physical button = docs:
any USB button that sends the hotkey, plus a Stream Deck profile.

**Canaries.** `agentbar canary arm` writes decoys (`~/.aws/credentials` profile
`[agentbar-decoy]`, `~/.ssh/id_ed25519_decoy`, optional `.env` line) with unique
realistic values, kept in `canaries.json`. Post-tool hooks scan the tool output for
any value → `trip` event + `paused` written → every agent stops. Where a harness lets
a post hook replace output (Gemini AfterTool, OpenCode), the value is masked too.
Not caught, and said so: single-step exfil that never prints (`curl -d @f`), binaries
and MCP servers outside hook output. Optional network canary (user's own
canarytokens URL) covers the first.

**Repo policy** (`.agentbar/policy.yml`): protected paths, command patterns, loop and
burn thresholds. It is `RuleEngine` rules loaded from a file, not a second engine.
**A repo policy may only refuse or ask, never allow** — the person running the agent
did not write it, and a malicious repo granting itself approvals is the
CVE-2026-33068 shape. `agentbar policy check` validates and prints what each line
would do.

**Tamper signal.** The app and `doctor` hash our hook entries in each agent's config
and the policy file; a change not made by our installer → `tamper` row + a note on the
row of the session that was running when it changed.

**Kill.** Canary false positives > 5% of sessions in our own use over two weeks →
canaries ship off by default.

### 5.3 M3 — lanes, reshaped

The brief's version (auto-worktree on second agent) collides with `ROADMAP.md`:
"won't do: an IDE, or worktree orchestration", and puts us in the hosts' fight
(Raycast Agents, Conductor, Claude Squad). Proposal (decision 3): Collision Radar
keeps warning; its card gains **Move to its own worktree…** — a click that creates
the worktree and starts the agent there through the existing `Handoff`/launcher.
AgentBar orchestrates nothing; it performs one thing on one click. Merge-back is a
diff preview plus the git command to run. The never-list line gets reworded to say
exactly that.

### 5.4 M4 — phone

`PhoneRelay` gains two actions: **Stop all** (any time it is on) and **Rewind last
turn** (dry-run summary on the phone; restore needs a second tap and is refused if the
range contains "not undone" commands — those need the Mac). Resume from the phone:
no, same as links. Tripwire push uses the existing ntfy path, user-hosted.

### 5.5 M5 — cards

Incident card from a `trip` + `stop` + `rewind` cluster: flight id, harness/model,
what tripped, blast radius (`BlastRadius` chips), tokens burned, time to rewind.
Rendered by the `Wrap*` renderer family (paper-and-ink, no glow — house taste).
Export always passes a redaction preview; paths shortened, no prompt text, no code.
Morning report = Your Day filtered to the night, opened from a click or link, never
on a schedule (rule 2).

### 5.6 M6 — Raycast, MCP

Raycast extension shells out to the CLI (`status --json`, `stop`, `resume`,
`rewind --list --json`, `rewind <id>`). `agentbar mcp` (stdio) is read-only:
`list_sessions`, `rewind_points`, `recent_trips`, `is_paused`. Write tools only after
the person switches them on in Settings, and never `resume`. ACP: only if a local
observation path exists; otherwise a doc saying why not.

**Raycast Agents** (launched 2026-12-17) hosts Claude Code and Codex in its own app,
one worktree per task. It is the closest overlap, and the plan is to be its
complement: Raycast runs agents, AgentBar watches them, stops them and rewinds what
they broke, wherever they run. First PR of M6 measures whether sessions started from
Raycast Agents fire our hooks (they run the real CLIs, so they should) and whether
their worktrees get snapshots; the result goes in the capability matrix and decides
whether the README may say "any harness". The extension covers stop all, rewind,
live status and the morning report, and goes to the Raycast Store. The MCP server is
what lets Raycast's own agent ask AgentBar for status.

Watch item, not a plan: if Raycast ships a watchdog, honeytokens or four harnesses
for free, **and** Codex ships a rewind that covers Bash, the wedge narrows and this
plan gets revisited.

### 5.7 M7 — contributor kit, Extras, README and site

Product hygiene (some of it lands earlier, inside M1, because M1 creates the data):
tape redaction before write, `0700` on the root, Time Machine exclusion and 14-day
retention ship **with M1**, not here. Games, Office and Take a break move under one
**Extras** entry so the island's first screen is about agents. Mascots stay as they are.

Contributor kit: `agentbar fixtures record` (captures a harness's real hook payloads
into `Tests/Fixtures/`), an adapter guide built from CLAUDE.md rule 5, `bench/`
(sample repo + decoys + an injection trap + a runner that scores stop/rewind), and
~10 good-first-issues.

README and site: the headline moves to stop + rewind (positioning, decision 4), one
GIF of `rm -rf` → Rewind, the capability matrix linked. The site at
michalstrnadel.com/agentbar gets the same section. A few posts in the owner's voice,
short (the first Show HN was auto-flagged for a new account and polished text).

### 5.8 Four additions (owner, 2026-12-19)

1. **Changes this turn** (M1). Diff between the turn's snapshot and now →
   `+320 −80 · 14 files` as quiet text on the hero row; a click opens the detail
   view (per-file stat, Rewind). The app computes it from the shadow repo, never a hook.
2. **Loop and burn tripwire** (M2). The same shell command N times in a row (default
   8), or spend over the `CostBudget` limit per hour → `trip` + `paused`. A refusal,
   so rule 3 holds. Off until switched on; thresholds in Settings and `policy.yml`.
3. **Protection page** (M2). Settings page + `agentbar doctor --protection`: per
   harness, what protects it now (hooks trusted, snapshots, pause, canaries) and where
   it fails open (Copilot timeout, Grok without `failClosed`, Codex `/hooks` not
   trusted, Claude without `allowManagedHooksOnly`). Extends `Diagnostics.integrations`.
4. **Verifiable record** (M2). `agentbar ledger verify` and `LedgerVerify` already
   exist; they learn the new kinds, and the report gets a **Verify** button.

### 5.9 Visual layer — minimal island, depth one click away

The island answers one question: is everything OK, and what does each agent want.
**Every addition displaces something** (vault Pattern Library: one next action,
attention budget). Depth lives in a **detail view: a page in the existing
`WrapWindow`**, opened only by a click — no new window, rule 2 already covers it.
Pages: *Session* (changes, rewind timeline, trips, tape) and *Report* (M5).

- Hero row: `↺ 2 min` (last snapshot) next to the cost, grey `unprotected` outside
  git, `+320 −80` changes. Plain `IslandInk.quiet` text: no pill, no coloured dot.
- The todo progress line (`IslandRowView.drawProgress`) stays and gets a label on
  hover ("3 of 8 steps") — it measures the agent's own plan.
- Footer: STOP takes the gamepad's place; games and Office move under ⋯ → Extras.
  Red is reserved for stop and trips.
- Rewind card: one hairline timeline, points as short neutral ticks, the selected
  one white; hover swaps in the diff stat (blur ≤ 6 px, 6 pt rise); restore is a
  `HoldButton`.
- Stopped: the island morphs into one line, "Stopped · 3 agents · Resume (hold)".
  Mascots freeze on their current frame — the mascot carries the state, no new
  element, no new art per sprite.
- Trip: swells to the nub at most, never opens itself; the row's line says what tripped.
- Motion uses AgentBar's own values: open 0.4 s `(0.32, 1.22, 0.42, 1)`, close 0.3 s
  `(0.45, 0, 0.2, 1)`, refresh 0.22 s `(0.22, 1, 0.36, 1)`. Stop morphs on the close
  curve, resume on the open one. Reduce Motion: fade only.

## 6. Privacy and perf impact

- Shadow repos are **copies of the person's code** on the same disk. Root `0700`,
  excluded from Time Machine, 14-day retention, size cap per repo (2 GB, then oldest
  points go), `agentbar rewind --purge` per repo or all.
- Tape stores commands, redacted before write; never prompts.
- Hooks gain: one `stat` per pre-tool (paused), one append per shell `pre` (tape), one
  bounded git run per risky shell `pre`, one detached git run per turn. Nothing new
  leaves the Mac; canary network check is the person's own URL, off by default.

## 7. Test plan

- `Scripts/test/rewind-test.sh`: temp repo → turn snapshot → simulated `rm -rf src` via
  the hook → restore → byte-identical tree; project `.git` hashed before/after
  (must match); ignored files untouched; restore of a restore; symlink escape refused;
  two sessions, `--only-session`; tape flags `git push` in range.
- `Scripts/test/stop-test.sh`: `paused` present → every harness's pre hook refuses,
  using `Tests/Fixtures/hook-wiring` payloads; absent → unchanged output (contract:
  pause never turns into an allow anywhere).
- `contract-test.sh` gains: repo policy `allow` is ignored with a warning.
- Swift: timeline parsing, card redaction, `events.d` ingestion seals exactly once.
- Perf script prints snapshot p50/p95 for the three repo sizes; numbers go in the PR.

## 8. Stop rules (technical, not market)

- Any confirmed loss of user work, or any write to a project's `.git` → that feature
  goes behind an experimental flag the same day, and a regression test lands before it
  comes back.
- Snapshot p95 > 500 ms on the mid repo → pre-shell snapshots off, turn snapshots stay.
- Canary false positives in more than 5% of the owner's own sessions over two weeks
  → canaries off by default.
- A harness update breaks an adapter → its row in the capability matrix says so the
  same day; the feature degrades for that harness only.

## 9. Open decisions (owner)

1. **Rule 4 amendment:** a bounded synchronous snapshot before risky shell commands
   (proposed ≤ 300 ms, then skip and record). Without it, "rewind what `rm -rf` did"
   races the `rm`.
2. **Lanes:** reshape as one-click "own worktree" (and reword the never-list), or drop.
3. **Snapshots on by default** for git repos (zero-config, 14 days, 2 GB cap) — or
   off until switched on.
4. **Positioning rewrite:** `docs/positioning.md` says "for people who keep the
   prompts on"; v2 is for people who turned them off. README headline and positioning
   change together, in M7.

Not a blocker: the name. Brand constant (§5.0) makes the rename a one-PR change
whenever it is decided; Tachbox and Haltbox were the only fully free candidates on
2026-12-19.

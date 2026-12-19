# Security Policy

## Reporting a vulnerability

Please use GitHub's private vulnerability reporting on this repository
(Security ▸ Report a vulnerability) rather than a public issue. You should get a
response within a few days.

## Scope notes

AgentBar's remote-approval feature is security-relevant by nature. Design
guarantees worth knowing when auditing:

- Everything is same-user, local filesystem — the app ↔ hook protocol is JSON
  files under `~/.agentbar/`, and nothing about a session leaves the machine unless
  **Settings ▸ Phone** is switched on (off by default; see "Approvals on the
  phone" below — the one destination on the approval path).
- Other destinations exist, all in the app and none on the approval path: the
  update check every few hours against GitHub Releases (and the download of a newer release,
  installed automatically only if its signature matches the running app's — see
  "Verifying a download"); and — **only** while
  **Settings ▸ Usage** is ticked, off by default — Claude's own quota, either a `GET`
  to `api.anthropic.com/api/oauth/usage` or, after **Sign in to Claude…**, `claude.ai`
  (described below). That one reads the
  OAuth token Claude Code stored (Keychain item `Claude Code-credentials`, so macOS
  raises its own consent dialog the first time — and **only ever in answer to
  *Check now***: that record belongs to another application, its dialog returns
  after every reinstall, and nothing on a timer is allowed to raise it. An Allow is
  remembered and the five-minute refresh reads quietly from then on; a Deny shuts
  the door until somebody presses the button again), sends it to Anthropic and nowhere
  else, keeps it only for the duration of the request, never logs it, and never
  refreshes it — an expired token simply means no reading until the CLI renews it.
  It reads exactly one field, `claudeAiOauth.accessToken`, and never searches that
  record for a token by name: **the same Keychain record holds an `accessToken` for
  every MCP server you have authorised**, and 1.19.0–1.23.0 could pick one of those
  and send it to Anthropic. Fixed in 1.24.0; if you had the switch on in those
  versions, rotating any MCP OAuth login you had authorised is the cautious move.
  Where Claude Code signs in under its own `CLAUDE_CONFIG_DIR`, that login is kept
  where AgentBar cannot read it; **Settings ▸ Usage ▸ Use a token…** takes one from
  `claude setup-token` instead. That token *is* stored — in AgentBar's own Keychain
  item (`AgentBar-claude-quota`), never in a file, never logged, used for nothing but
  that one request, and removed by the same button. Besides it, the app stores one
  other secret somebody hands it — an ntfy access token, only if one is typed into
  Settings ▸ Phone — and one it makes itself: the decision record's seal key
  (`AgentBar-ledger-seal`, see "The sealed decision record" below), 32 random bytes
  that never leave the Keychain and are sent nowhere.
  The third way in is **Settings ▸ Usage ▸ Sign in to Claude…**, which opens
  claude.ai's login page in a WebKit window and leaves the session cookie in
  AgentBar's own cookie store. Two GETs to `claude.ai/api/organizations` and
  `…/usage` carry it, with `httpShouldSetCookies` off so the shared storage never
  acquires a session as a side effect. AgentBar does **not** read any browser's
  cookie store or browser profile, for this or anything else, and no other
  application's credentials beyond the three quota switches below. **Sign out**
  empties the store.
  See `Sources/AgentBar/ClaudeQuota.swift` and `ClaudeWeb.swift`.
- **Gemini CLI, Cursor and Antigravity quotas** are three more destinations, each
  behind its own switch on **Settings ▸ Usage**, all off by default; while one is
  off it reads no credential and makes no call. On, it borrows the login the tool
  stored for itself — Gemini CLI's `~/.gemini/oauth_creds.json` (`access_token`),
  Cursor's `state.vscdb` (`cursorAuth/accessToken`), Antigravity's `state.vscdb`
  (`antigravityUnifiedStateSync.oauthToken`, or the older `antigravityAuthStatus`)
  — and sends it only to that tool's own server: `cloudcode-pa.googleapis.com`
  (`loadCodeAssist`, `retrieveUserQuota`), `api2.cursor.sh`
  (`DashboardService/GetCurrentPeriodUsage`), `daily-cloudcode-pa.googleapis.com`
  or, for Google Cloud accounts, `cloudcode-pa.googleapis.com` (`loadCodeAssist`,
  `retrieveUserQuotaSummary`). The SQLite stores are opened `immutable=1`, which
  cannot write, lock or checkpoint them. An expired token is reported and **never
  sent or refreshed**; the refresh token is never read into a string. Tokens are
  held for one request, never logged, never written. At most one attempt per tool
  every five minutes, backing off after errors. See `Sources/AgentBar/ToolQuota.swift`.
- "Always allow" can only persist a rule that Claude Code itself suggested for
  that request: the hook structurally compares the answer's rule against the
  received `permission_suggestions` and downgrades anything else to a one-shot
  allow (`Scripts/hooks/claude/permission.js`).
- **Rules (1.28.0 and later) are the only thing that answers without a click**, and
  every property below is load-bearing. A rule is created only by the user, in
  Settings ▸ Rules or by editing `~/.agentbar/rules.json`; it is never derived
  from a `ruleSuggestion`, because that is produced by the agent being guarded. A
  rule that **denies** may be broad. A rule that **approves** must name one
  directory, and matching its `shape` is not enough on its own — `RuleEngine.refusal`
  re-reads the live command and falls through to the human on a chained, piped,
  redirected or substituted line (the shape of a chain is the shape of its head, so
  this one is not optional), on `sudo` and friends, on a shell or an interpreter
  handed a snippet (`sh -c`, `node -e`: the name describes one act and the arguments
  perform another), on wrappers such as `env` and `command` — read through, not
  around, because the shape was taken from the word underneath them — on destructive
  or history-rewriting subcommands, on anything reaching off the machine, on a path
  outside the rule's directory **including the command's own path**, and on any path
  that configures permission itself, whether or not it is written with a separator —
  `~/.agentbar`, an agent's settings directory, `.git/hooks`, `.git/config`. A path
  is checked twice — as written, and with its symbolic links followed — so a link
  inside the directory that leads out of it is outside. An option in front of a
  tool's subcommand (`git -c …`, `git --config-env=…`) and an option that hands git
  a program to run (`grep -O`, `--ext-diff`, `--textconv`) are refused. The one
  exception is `git -C <dir>`, which says where git runs and not what it runs: it is
  approved only when every `-C`, applied in order the way git applies them, resolves
  through `realpath` (`~`, `..` and symbolic links included) to a directory that
  exists inside the session's directory, compared by path component; a value that
  is empty, starts with `-`, has a quoted `~` or splits differently for the shell
  than for the shape falls through to the human, and every later relative path is
  checked from the directory git moved to as well. A command long enough to have
  been cut by the hook is refused too (F21). No
  setting disables that table, and anything the engine cannot parse is a refusal.
  A rule also has a **watching** mode, which new rules start in: it matches and
  works out the answer, writes down what it would have done, and answers nothing,
  so an approving rule can be judged on a week of evidence before it speaks.
  Every firing appends a `decisions.jsonl` row carrying `via:"rule"` and the rule's
  id (a watching rule's row says `decision:"watch"`, which is not a verdict and is
  counted by nothing as one); one invalid rule voids the whole file and Diagnostics reports it, because a
  rule that quietly stopped applying looks identical to AgentBar behaving normally.
  See `Sources/AgentBar/RuleEngine.swift`.
- **The `agentbar://` URL scheme shows things and decides nothing.** Any web page
  can open such a link, so there is no command that approves, denies, answers, writes
  a rule, changes a setting or runs anything — only `focus`, `new-task`, `settings`
  and `welcome`. `new-task` opens the launcher filled in and still waits for Return,
  with the hint line saying the contents came from a link. Anything the parser does
  not recognise exactly is dropped without a sound or a dialog; `cwd` must be an
  absolute, existing, plainly spelled directory and a prompt is capped at 2,000
  characters, with control and invisible formatting characters taken out. See
  `Sources/AgentBar/URLCommands.swift` and `docs/url-scheme.md`.
- **Every failure degrades to the agent's own prompt, never to an approval.** This
  is the one guarantee the rest of the product is built on, so it is written out
  below as a numbered contract rather than a sentence, and each clause is a test
  that runs on every release.
  [docs/contract.md](docs/contract.md) lists every failure path, which hooks it
  applies to, and what the agent shows.

### The fall-through contract

`permission.js` writes a decision to stdout, and **writing nothing means "no
decision"** — the host falls back to asking at its own terminal. Every clause below
is a path that must write nothing, and each is a test that runs on every release:
F1–F14 and F23 in `Scripts/test/permission-hook-test.sh`, which names them by number and
runs in CI on macOS and Linux; F15–F18 in `RuleEngineTests` and `RulesStoreTests`,
which carry the same numbers in their doc comments. `grep -rn "F17"` finds the
clause and the test that holds it to, which is the point of numbering them: a
clause whose test nobody can find is a clause somebody can delete.

| # | When | Why it cannot be an approval |
|---|---|---|
| F1 | No frontend is running | Nobody could have looked at it |
| F2 | stdin never closes within 1 s | The hook has no request to show |
| F3 | stdin is empty | as F2 |
| F4 | stdin is not valid JSON | as F2 |
| F5 | The payload is not an object | as F2 |
| F6 | Anything throws — setting up, or in a poll tick | The wait ended without an answer being read |
| F7 | The answer file is unreadable or junk | An answer nobody can parse is not an answer |
| F8 | The answer says `defer`, or a verb we do not know | Deferring is explicitly not deciding |
| F9 | The answer carries another hook's `hookPid` | It answers a request this hook is not showing |
| F10 | The request file stopped being ours | A successor hook owns it now |
| F11 | The frontend quit mid-wait | Nobody is there to have answered |
| F12 | The wait times out (600 s, `AGENTBAR_APPROVAL_TIMEOUT`) | Silence is not consent |
| F13 | SIGTERM or SIGINT | The host is taking the prompt back |
| F14 | A question's answer is malformed, or answers something that was not asked | as F7 |
| F15 | No rule matches | Nothing is written to `answers.d` at all |
| F16 | The rules file is malformed, or its version is newer than this build | The whole file is void, never partly applied |
| F17 | A rule's `mode` cannot be read | Void — never read as "answering" |
| F18 | The live command trips the refusal table | Falls through, and no setting turns that table off |
| F19 | The request file carries a string starting with U+FEFF, which the app's JSON reader drops | The command the engine would check is not the one that runs |
| F20 | The rules file repeats a key, has a trailing comma, or a field of the wrong type | as F16 — the app and the CLI used to read such a file differently |
| F21 | The command is 2,000 units or longer — where the hook cuts it | The tail, where a second command would sit, was never read |
| F22 | The rule's ledger row cannot be written | An answer nobody clicked may only exist with the row naming its rule |
| F23 | A leftover answer under the request's name cannot be removed (`answers.d` not writable) | Nothing under that name can be told apart from an answer to a request nobody has seen yet |

The asymmetry in F16 and F17 is deliberate: an unreadable policy file must fail
towards asking, never towards allowing.
- Keystroke approval for non-Claude agents requires the user to grant the
  Accessibility permission and a per-prompt click on an explicitly labeled item.
  Before every key `KeystrokeGate` requires the target app to be frontmost and no
  modifier to be physically held; past a short wait for either, nothing is sent.
  Keys are posted with no modifier flags.

### The Claude Code mod

`Scripts/mods/claude` runs **inside** Claude Code's process when the person turns it
on (off by default; Settings ▸ Agents ▸ Claude Code mod, or `agentbar wire
claude-mod`), with the person's permissions — as every mod does. What keeps it a
witness and nothing more:

- Every hook calls `next` and returns exactly what it returned. It never answers a
  `tool.check`, never refuses a `tool.call`, never rewrites a prompt, and writes no
  file in `answers.d`. A failure in its own bookkeeping is caught and the result is
  passed through regardless.
- What it may call is pinned. `Scripts/test/mod-test.sh` runs `claude plugin validate
  --json --strict` in CI and fails if its hooks or calls leave this list:
  hooks `session.start`, `session.end`, `session.measure`, `turn.complete`,
  `agent.spawn`, `tool.check`, `tool.call`, `ui.render` (the `AbovePrompt` band);
  calls `env.get` (`AGENTBAR_HOME`, `HOME`), `fs.read/write/list/exists/stat`,
  `session.id/cwd/usage`, `clock.now/after/every`, `ui.resolve/invalidate`, and
  `process.run` — only `/usr/bin/open agentbar://focus?…`, from the band's Jump
  button, which can focus a terminal and nothing else (CLAUDE.md rule 2). No network.
- What it reads is AgentBar's own folder: `state.d/` (its own session's row, to know
  AgentBar's hooks are there, and the others' for the band), other sessions' sidecars
  in `mods.d/` (a held call, for the band), `mods.d/.prompted-<session>` (the time of
  the newest prompt, written by AgentBar's permission hook — how auto mode is told
  apart from you) and `mods/config.json`.
- It writes only into `~/.agentbar/mods.d/` (or `$AGENTBAR_HOME`). Turning it off
  removes AgentBar's entry from `env.CLAUDE_CODE_PLUGIN_DIRS` and nothing else,
  backed up and shown as a diff first, like every other settings write.

Reports that break any of these guarantees are exactly what we want to hear about.

## The sealed decision record

Since 1.67.0 `~/.agentbar/decisions.jsonl` is hash-chained and sealed
(`Sources/AgentBar/LedgerSeal.swift`, `LedgerVerify.swift`; the format is in
[docs/protocol.md](docs/protocol.md#the-chain-1670-and-later)). Each row carries the
SHA-256 of the line before it, and each row the app writes carries an HMAC-SHA256
under a 32-byte key the app made once and keeps in **its own** Keychain item
(service `AgentBar-ledger-seal`, read by exact account name, never a search of
another app's record — the same posture as `AgentBar-claude-quota`). The hash of the
last line it sealed is kept in the Keychain too.

**What a verified record proves.** That since each sealed row was written, nothing
that lacks the key has changed it, removed it, inserted a row before it, moved it,
or cut the file short behind it; and that the rows the CLI wrote without the key
have not changed since a sealed row followed them. A break is reported with the
first line it shows up on, and a prune never launders one: the prune's checkpoint
records that the record it pruned was broken, sealed, and every later check repeats
it.

**What it does not prove, plainly:**

- **Code running as AgentBar itself.** The key is readable by the app, so anything
  that runs inside it, or replaces it with a build that keeps the Keychain's trust,
  can write rows that verify. The seal guards the file against other processes
  running as you, not the app against itself.
- **Someone who deletes the Keychain items too.** Without the head, cutting the tail
  off leaves a shorter record that still links; without the key, the old seals cannot
  be checked and the app makes a new key. Both show up — "sealed under a key this
  Mac no longer has", or a new key's checkpoint — but as unproven, not as an edit.
  Anyone who can delete your Keychain items can do a great deal more.
- **That a row is true.** A seal says the row is what AgentBar wrote, not that the
  decision was wise, and only what reached `answers.d` is ever written (keystroke
  approvals still write nothing).
- **The record's continued existence.** `agentbar forget` empties it, and so can
  anyone who can write the file: what is left is a checkpoint saying it was emptied,
  when and of how many rows, which every later verification reports. Deleting the file
  outright is reported as broken while the head says rows were sealed.
- **Rows nobody could seal.** The Linux CLI has no key, so its rows are linked but
  unsealed, and a verification says exactly that (`partial`, exit 2) rather than
  passing or failing them. On macOS, `agentbar ledger verify` checks the links itself
  and takes the seals' verdict from the app's `decisions.verified.json` — a claim the
  app wrote, only used while the line it names is still in the file byte for byte,
  and labelled as the app's in the output.

**It never touches the approval path.** The key is loaded once at launch, off the
main thread. A row written before it is loaded, or while the Keychain refuses (a
locked keychain, an item this build may not read), goes in linked and unsealed, and
Diagnostics says rows are going in unsealed. No Keychain call is made between a
decision and its row, the head is saved on a queue of its own after the row is on
disk, every Keychain call is made with interaction forbidden (never a dialog), and
an existing key that cannot be read is never replaced. Whether a row is written, and
what it says, is decided before the chain is consulted; a chain that cannot be
computed costs the seal, never the row, the answer or the rule's audit row
(contract clause F22 is unchanged).

## Verifying a download

From 1.66.0 the app is signed with AgentBar's Apple Developer ID (team
GP69592GM8) and notarized by Apple, so Gatekeeper opens it without a warning; up to
1.65.1 it was signed with the project's own certificate. A signature proves the
bundle was not changed after signing, and notarization that Apple scanned it — not
that the code does what it says. The in-app updater, which installs without a click,
leans on it differently: before a downloaded bundle replaces the running one, its
signature must be valid for every architecture under strict validation and must
satisfy the **running app's designated requirement** — for a release, its bundle
identifier and the hash of the certificate that signed it. Only a bundle signed with
the same key passes; trust is placed in whichever copy was installed first, and
pinned from then on. The check runs once when the update is staged and again right
before the swap, on top of TLS to GitHub and a check that the bundle is the version
the release named. A bundle that fails is deleted, nothing is installed, the reason
goes to Console, and the download is retried at most once a day. A build signed
ad-hoc (a dev build without the local identity) has a requirement only it can
satisfy, so it never installs an update by itself; its **Install & Relaunch** is
the unchecked click it always was. Replacing the release certificate would make
every installed copy refuse the next update, which would then have to be installed
by hand — so 1.65.1 was a bridge: still signed with the old certificate, it also
accepts the Developer ID (`UpdateSignature.successors`), and copies that reached it
take 1.66.0 by themselves. Provenance answers the part a signature cannot. From 1.28.1 on, every release asset is
attested after a check that it is exactly the bundle CI built from the tagged
commit, with the signature replaced and nothing else:

```bash
gh release download -R michalstrnadel/AgentBar -p AgentBar.app.zip   # latest; or name a tag
gh attestation verify AgentBar.app.zip -R michalstrnadel/AgentBar
```

A passing check says this zip is the one `release-provenance.yml` verified against
the CI build of that tag — which files, which commit, which run — and that anyone
can read that code. It does not say the code is safe; that is what reading it, and
the CodeQL and SBOM results beside it, are for. The comparison itself is
`Scripts/dev/verify-release.sh`, and it can be run by hand on a CI artifact and a
release asset.

## Carrying a session over to another agent

**Continue in…** (`Handoff`) opens the launcher filled in: the session's folder,
the agent you picked, and a one-line prompt. That prompt quotes the person's own
last prompt and the agent's last recap — the recap is the agent's words, so it is
quoted, cut to one short line, and lands only in the launcher's field, which the
person reads before pressing Return. Nothing starts without that Return, the
first session is not stopped or told anything, and no link can trigger it: it
exists only behind a click on a row, its chip, or a menu.

## Allow all alike, and the demo request

**Allow all N** answers several pending requests with one click, and is held to
what one click can honestly mean: the requests must share the tool, the **whole**
input byte for byte, and the directory; only those on screen when the button was
drawn are answered — one that arrives a moment later is not part of the click —
and each is written to the ledger as its own decision by the person. It is not a
rule, and plans and questions never batch (`ApprovalBatch`).

**Allow all N** is not offered for a request that reaches far (`BlastRadius`
medium or high): one click for many is only for what one click would answer.

## Held Allow and the keyboard queue

What a request can reach is named on the card (`BlastRadius`: deletes, network,
outside repo, secrets…). It is display only and never feeds a rule. On the island,
Allow for a request that reaches far is **held** until it fills (`HoldButton`,
0.6 s or 1.2 s); letting go early, or sliding off, answers nothing. The global
Allow chord does not answer such a request: it opens the keyboard queue on it,
where Return is held the same way. The menu cannot hold a button, so there the
chips are the whole warning. VoiceOver's press answers, because it cannot hold.

**Try an approval** (`DemoApproval`) puts one made-up request on screen. It is
never written to `requests.d`, never reaches the history, the ledger, the
notifications or a rule, and answering it writes no answer file: the answer path
hands it back before anything is written.

## Approvals on the phone

**Settings ▸ Phone** (`PhoneRelay`) is the only feature that sends anything about
your work off the Mac, and the only answer that does not come from a click on the
Mac. It is held to that:

- **Off by default, and off means silent** — no request, no timer, no poll. It is
  switched on only on its own Settings page; no link, rule or agent output can.
- **What goes out:** for each request that waits on you (never a question, never
  the demo), one push to the ntfy server you chose — `https://ntfy.sh` unless you
  change it — with the agent, the project and, unless *Include the command* is off,
  the command. ntfy.sh keeps a message for 12 hours. Plain `http` is refused except
  to this machine, a private range or a tailnet. By default only while you are
  away (screen locked, or two minutes without input).
- **You cannot approve what you cannot read.** Allow is offered only for a shell
  command that went along whole — at most 1 200 characters, no control or invisible
  format characters, and not from a request file whose JSON had a BOM stripped
  (`ApprovalRequest.droppedInvisible`) — and not one the island would make you
  hold Allow for longest (`BlastRadius`, high: deleting recursively, piping into a
  shell, sudo, secrets, an agent's own configuration). Edits, writes, plans, longer
  commands, those, and everything with the command switched off get **Deny** only.
  There is never an **Always**.
- **The topic is the key.** ntfy topics are readable and writable by whoever knows
  the name, so the name is 130 random bits, minted on the Mac, and the page says to
  treat it like a password. Anyone holding it can read what is pushed and answer
  it — which is why a server of your own with an access token (kept in the
  Keychain) is supported, and **New Topic…** rotates it.
- **A reply answers exactly one request, once.** Each push carries a fresh 128-bit
  nonce; a reply is honoured only if this Mac issued that nonce and has not spent
  it, the verb is one that push offered, and the file still holds the same request
  (`identity`) — a file name reused by the next tool is a request nobody read.
  Anything else answers nothing. The nonce is spent on first use, whatever happens.
- **Replies are polled, not pushed to the Mac**: every three seconds, only while a
  pushed request is still waiting, from a second topic the phone never subscribes to.
- A tap goes through the same `AgentActions.answer` every click does and is written
  to the ledger as the person's own decision, `via: "phone"`.
- On iPhone, ntfy shows the buttons inside its app, not on the banner.

## Keeping the Mac awake

Keep Mac Awake (`KeepAwake`) changes how the Mac sleeps, so it is held to the
rules a setting is: only a click starts it — the island's cup, either menu, or
Settings ▸ Keep Awake — and no `agentbar://` link, rule or schedule reaches it.

- **The assertion.** One `ProcessInfo.beginActivity` power assertion, named
  `AgentBar: …` in `pmset -g assertions`. The system releases it when AgentBar
  exits, crash included.
- **The Away nudge.** Off by default. When on, and only while the Mac is kept awake
  and you have not touched it for four minutes, AgentBar posts one mouse-moved
  event at the pointer's current position: zero distance, no click, no key. It
  uses the Accessibility permission keystroke approval already needs and does
  nothing without it.
- **The keyboard's light.** While the Mac is kept awake, AgentBar turns the
  built-in keyboard's backlight off 30 seconds after your last input and on again
  at the next. It goes through `KeyboardBrightnessClient`, the private
  CoreBrightness class that Control Center's keyboard slider uses. It calls only
  the selectors it has checked are there, and it uses `commit: false`, so your
  saved brightness is never written. It needs no permission. The level it
  darkened from is kept in AgentBar's preferences until it is given back.
- **The screen lock.** Off by default (on by default in 1.51–1.54), and only while AgentBar holds the screen on
  (Keep Screen On, or the chat-app nudge): after the minutes you chose without
  input, AgentBar locks the screen the way ⌃⌘Q does, through
  `SACLockScreenImmediate` in the private login framework, looked up rather than
  linked. Nothing is unlocked by AgentBar, ever. While locked, the display
  assertion is dropped so the screen may sleep, and the nudge stops.
- **Sleep when the agents are done.** Off by default. With "While Agents Work",
  once no local agent has worked for five minutes and nobody has touched the Mac
  for five minutes, AgentBar asks macOS to sleep (`IOPMSleepSystem`, the Apple
  menu's Sleep; `pmset sleepnow` as a fallback), after letting a closed-lid
  session go so sleep is enabled again. It waits while another app asks macOS to
  stay awake (an export, a download), read from the power manager's list of
  assertions. It needs no administrator rights.
- **Triggers.** Off until switched on in Settings ▸ Awake Triggers, and the only
  things that start Keep Awake without a click: a local agent working, the
  charger, an external display, an app you picked (matched by bundle id), or an
  app asking macOS to stay awake. They read only what they need — the power
  source, the screen list, the running app list, the power manager's assertions
  and the path of the process holding each (system daemons, AgentBar and an agent
  CLI's own `caffeinate` are not counted) — and never start the closed-lid mode. No link, rule or agent can add one.
- **The closed lid.** Off by default, and the only part that runs as root. Turning
  it on shows macOS's own administrator prompt, once per start, and runs
  `pmset -a disablesleep 1` together with a small shell loop that turns sleep back
  on (`pmset -a disablesleep 0`) within five seconds of any of: AgentBar's process
  ending, a stop file appearing at `~/.agentbar/awake-lid.stop`, or a deadline
  passing (the mode's end, at most 12 hours). If the lid is closed when it turns
  sleep back on (and the Mac is not running closed on an external display), it
  then runs `pmset sleepnow`: macOS sleeps on the lid's event, which came while
  sleep was off, so otherwise the Mac would stay up in a bag. It reads the lid
  through `ioreg` and writes no file. Every value in that command is
  AgentBar's own — a pid, an epoch second and a path in its folder, single-quoted.
  Turning it off writes the stop file, so it needs no second password. If
  something else turns sleep back on underneath it (another keep-awake app,
  `pmset` in a terminal), AgentBar does not put it back — that would need the
  password — but ends the session and says so in the menu and Settings, where a
  click starts it again. A shutdown or restart kills the loop with TERM, and the
  loop turns sleep back on as it goes. If it dies some way it cannot catch, the
  setting survives the restart but the loop does not, so `~/.agentbar/awake-lid.json`
  marks that it was started. On the next launch, the menu and Settings offer
  **Restore…**, which asks for the password once. Sleep disabled with no such
  marker (another app, `pmset` in a terminal, a loop that left no trace) is not
  claimed as AgentBar's, but the menu and Settings still say the Mac never sleeps
  and offer the same restore. It never asks by itself.

## Handing a file to an agent

Dropping a file on a session in the island (`DropToAgent`) is the only place
AgentBar puts text into a terminal. Here is what it can and cannot do:

- **Only the paths.** The text is the dropped files' paths, escaped the way Terminal
  escapes a dragged file. A path containing a line break is dropped from the text,
  so nothing pasted can act as a Return. An image that arrives as pixels is first
  written to `~/.agentbar/drops/` (0700, pruned after a week), and that new file's
  path is what gets pasted.
- **Only where verified.** The paste is a single ⌘V. It is posted only after
  `TerminalFocus` has verified that the session's own tab is in front (iTerm2,
  Terminal, WezTerm, tmux), and only with the Accessibility permission.
  `KeystrokeApprover` uses the same guard. In any other host, the text goes to
  the clipboard and nothing is typed.
- **Never Return.** The agent receives a path in its prompt, not an instruction.
  The person still writes the instruction and submits it.
- **Only on a drop.** No link, rule or timer reaches this code. The clipboard it
  borrowed is restored about a second later.

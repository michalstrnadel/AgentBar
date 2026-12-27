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
  you switch on **Settings ▸ Phone** ("Approvals on the phone" below), **Settings ▸
  iPhone App** ("The iPhone app") or **Sharing local pages** ("Sharing a local page").
  All are off by default.
- Other destinations exist, all in the app and none on the approval path: the
  update check every few hours against GitHub Releases (and the download of a newer release,
  installed automatically only if its signature matches the running app's — see
  "Verifying a download"); and — **only** while
  **Settings ▸ Usage** is ticked, off by default — Claude's own quota, either a `GET`
  to `api.anthropic.com/api/oauth/usage` or, after **Sign in to Claude…**, `claude.ai`
  (described below); and — **only** with **Show each branch's pull request** on, off by
  default — GitHub, asked through your own `gh` ("Pull requests" below). The quota one reads the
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
  file in `answers.d`. One hook may hand something else to `next` than it was given, and
  only while the prompts switch is on: `turn.step`, with the model or effort you picked
  (below). A failure in its own bookkeeping is caught and the result is
  passed through regardless.
- What it may call is pinned. `Scripts/test/mod-test.sh` runs `claude plugin validate
  --json --strict` in CI and fails if its hooks or calls leave this list:
  hooks `session.start`, `session.end`, `session.measure`, `turn.complete`,
  `agent.spawn`, `tool.check`, `tool.call`, `ui.render` (the `AbovePrompt` band), and, registered
  only in a session that starts with the prompts switch on, `turn.step` and `command.run`
  (which only notices that you typed `/effort` or `/model`);
  calls `env.get` (`AGENTBAR_HOME`, `HOME`), `fs.read/write/list/exists/stat`,
  `session.id/cwd/usage`, `clock.now/after/every`, `ui.resolve/invalidate`,
  `prompt.submit` (only a prompt from your paired iPhone, below), `session.compact`,
  `session.model`, `config.list` (which models the session offers) and `ui.log` (one line
  saying what was changed), all four only for a control, and
  `process.run` — only `/usr/bin/open agentbar://focus?…`, from the band's Jump
  button, which can focus a terminal and nothing else (CLAUDE.md rule 2). No network.
- What it reads is AgentBar's own folder: `state.d/` (its own session's row, to know
  AgentBar's hooks are there, and the others' for the band), other sessions' sidecars
  in `mods.d/` (a held call, for the band), `mods.d/.prompted-<session>` (the time of
  the newest prompt, written by AgentBar's permission hook — how auto mode is told
  apart from you), `mods/config.json`, and `prompts.d/<session>.json` while
  `prompts` is on in that config.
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

**Settings ▸ Phone** (`PhoneRelay`) sends what waits on you to a server outside your
Mac, and takes an answer that is not a click on the Mac. It is held to that:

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

## The iPhone app

AgentBar for iPhone is in a closed test. This is what the Mac's side of it holds to.

**Settings ▸ iPhone App** (`PhoneHub`, `PhoneLink/`) is off until you switch it
on, and off means closed: no listener, no Bonjour name, no relay connection. On, the Mac
listens on TCP 47831 and answers only a phone it was paired with.

- **Pairing** takes both: the code on the Mac's screen (a random 32-byte secret, good
  for two minutes and one use) and a click on the Mac, which shows the phone's name and
  the same six digits the phone shows. The pairing key is kept in the Keychain of each
  side, on that device only.
- **The channel** is X25519 with a fresh key for every connection, mixed with the
  pairing key through HKDF, and ChaCha20-Poly1305 with a counter per direction. A frame
  replayed, reordered, reflected or changed closes the connection. Recorded traffic
  stays closed even if the pairing key leaks later. It is the same on Wi-Fi, over
  Tailscale, through a relay, through iCloud and over the fast line.
- **Allow, answer, resume, rewind, prompt, a new task, a changed memory and a merge are signed** by a P-256 key that lives in
  the phone's Secure Enclave behind Face ID or the passcode. A signature names the
  connection, the command and its content, and is taken once. One Face ID may cover
  prompts for five minutes while the app stays in front, typing at one desk for five, and
  steering one one-use computer for five. A face given for one of these covers none of the
  others, and every other act asks for its own. So somebody you hand the phone to within
  those minutes, with the app open, can go on typing at that desk, and a Return there can
  answer the program's own question.
  **Deny, Stop, also of one agent, and keep-awake are not signed**: someone holding your unlocked phone can
  stop your agents, not let them do anything. A Deny that also says what to do instead is
  an instruction, and is signed like a prompt. So is an answer to an agent's question in
  your own words instead of one of its options.
- **The Mac checks everything again.** Allow carries a digest of what the phone showed;
  a request that changed, was cut short, hides a character, or reaches what
  `BlastRadius` calls high is refused. A rewind is never forced over working agents.
  Closed-lid mode and its password can not be reached from the phone.
- **Every action is a ledger row** with `via: "phone"`.
- **A prompt** goes to `prompts.d/<session>.json` (mode 0600) and AgentBar's Claude Code
  mod inside that session submits it. It has its own switch, off by default. Text that
  starts with `!` or `/` is refused on both sides, and so is one older than a minute.
  Anything already running as you could write that file and `mods/config.json` too, and
  so prompt a session that has the mod; it could equally edit Claude Code's own
  settings, so this is not a boundary AgentBar claims to hold.
- **A prompt by voice** is the same prompt: the same command, signature, switch and refusals, and
  the same five minutes of one Face ID. Speech never allows, denies, answers or resumes
  anything; in a note or an answer it only fills the field you read and send. The microphone opens
  on a tap in the app, and on that page also while an answer is read, so that you can interrupt,
  and for ten seconds after it. It closes while the agent works, when the app leaves the front
  and with the page. Words not stopped within three seconds are sent, so somebody next to you
  can speak a prompt while the page listens, as they could type one on your unlocked phone.
  What it hears while an answer is read only stops the reading and is thrown away, so an
  agent's words out of the loudspeaker cannot come back to it as a prompt.
  What is said becomes words on the iPhone (Apple's `DictationTranscriber`); no sound is kept or
  leaves it. A language the iPhone cannot do is offered through Apple's servers, off until chosen
  for that language, and the page says so all the time. Words not sent are kept only if
  you go on editing them in the text field. The background audio mode is there to finish an answer
  being read; nothing silent is played to keep the app running.
- **A control** changes a running session: its effort, its model, or its conversation
  compacted. Behind the same switch as prompts, from the phone signed and under the same
  Face ID; taking back one that still waits is not signed, because that is a brake. A click in
  a row's right-click menu on the Mac is the other way, and no link, rule or agent can ask
  for one. It is a word from a closed list, looked up in what that session itself offers,
  by the Mac and again by the mod, and never reaches a command line. For **Claude Code**
  it takes the road of a prompt (`prompts.d`, once, a minute at most) and the mod sends that
  model or effort in the session's own requests; nothing is saved as a default and limits
  your organization set still hold for effort. For **Codex** AgentBar connects to the
  server Codex itself runs its sessions in, over its Unix socket in `~/.codex` (only one
  your user owns), says `initialize`, `thread/loaded/list`, `thread/read`, `model/list`,
  `thread/settings/update` with a model or an effort and nothing else, and
  `thread/compact/start`, and starts no server itself. For **OpenCode 2** the pick also goes
  through `prompts.d`, to AgentBar's plugin, which runs inside OpenCode's server: it needs no
  password of that server and opens no connection. It calls `session.switchModel` or
  `session.compact` for that one session, with a model or a level the session itself lists,
  and writes neither OpenCode's configuration nor its choice for new sessions. The plugin takes
  no prompt. Each is a ledger row (`control`).
- **What keeps the Mac busy** (`MachineReader`) is read only while a paired phone has that page
  open: your own processes from the kernel's table, with their processor time and memory. The
  phone gets program and app names with figures. Paths and arguments, which can hold secrets, are
  not sent; arguments are not even read. Nothing on that page can end or change a process.
- **Memory on the iPhone** (`AgentMemoryStore`) shows the files your agents read about you
  and your projects ([docs/memory.md](docs/memory.md) lists them) and lets you change them.
  It has its own switch, which follows the prompts' one until you set it, because an
  instruction file steers an agent as a prompt does. The phone names a file by an id from
  the Mac's list, never by a path. A change is signed, replaces only the exact bytes that
  were read, and leaves the old text in `~/.agentbar/memory-backups/` (mode 0700, the newest
  60) and a ledger row with the file's name. What an organization sets, an agent generates,
  or a repository links to from outside is read only. Text that looks like a secret is
  covered before it is sent, and that file cannot be changed from the phone. The cover is
  made of patterns: a password that looks like an ordinary word gets through to your phone.
- **An Apple Watch** talks to the iPhone app and never to the Mac. It holds no key. It is sent
  the words it shows, and a request's own text only if the person lets notifications say it.
  It can ask for two things, **Deny** and **Stop**, which need no Face ID on the iPhone either.
  The iPhone takes each once, within 20 seconds, asks the Mac what waits now, and denies only
  the request whose every word is the one that was shown. There is no Allow, no answer and no
  resume on it ([docs/watch.md](docs/watch.md)).
- **Old conversations on the iPhone** (`OldTalks`) searches what you and your agents said, in
  every Claude Code and Codex transcript on this Mac, and in what AgentBar noted of the
  others for its 30 days. It is part of **Prompts and tasks from the iPhone**, because who may
  tell an agent what to do could have it read them out. The Mac looks, and only the lines that match are sent: at most 30, then the page of the
  conversation you open. The phone names a conversation by an id the Mac works out again from
  the files that are there, never by a path, and nothing but those transcripts can be opened.
  Hits and pages have the same cover as memory, put on before a line is shortened, and what is
  covered cannot be searched for, so a secret cannot be guessed letter by letter. The cover is
  made of patterns here too. No index is made, nothing found is written down on either side,
  and the same search on the Mac needs no switch because nothing leaves it.
- **The log** is sentences made from the ledger and the history, with the same cover.
- **Preview of local pages** (`PhonePreview`) has its own switch, off by default. It
  carries single HTTP requests to `localhost` on this Mac, and only to a port that a
  server started by an agent, or running in the folder of an agent's session, listened on
  at the last look, up to ten seconds ago (`AgentPorts`). One that only runs in the folder
  may be your own, so it is looked at (GET, HEAD, OPTIONS) and nothing else. No other host or port can
  be named, redirects are handed to the phone and not followed, no proxy is used, and
  cookies are not kept here. `Origin` and `Referer` are rewritten to that `localhost`
  address, so **your dev server takes the phone for a browser on this Mac**, and a request
  that changes something there is let through without Face ID: it is your own app, but
  someone holding your unlocked phone can use it. At most six at once, 60 seconds and 32 MB
  each, and all of them end when the phone disconnects. WebSockets are not carried.
  With the switch off, this Mac still reads the title of such a page (one `GET /`), and
  only while the phone's page about the Mac is open.
  On the phone, a page knows the one port it was opened for: a request, frame, form or link
  to any other is refused there before it is sent, so one dev server's page cannot act on
  another's. Nothing of it stays when the page is left.
- **A new task** starts in a terminal window on the Mac, in a folder the Mac's launcher
  offers too. The same switch as prompts, and signed. The phone names the folder by an id
  the Mac gave out, never by a path, and the Mac looks it up again. The text is one shell
  argument, quoted in the one place AgentBar quotes; `!` and `/` are refused as for a
  prompt. Nothing starts while everything is stopped, nothing goes on the clipboard, and
  no key is typed.
  A **model** may be named with it, only from the list in `AgentModels`: a name that is not on
  it starts nothing. It goes as two arguments of their own (`--model`, the Mac's own copy of
  the name).
- **Tasks in line** (`TaskQueue`) are started later without a click, so they are fenced on
  every side. Only words the person typed get in line: from the phone with the same switch and
  signature as a prompt, on the Mac from the launcher's field, and never from a link, a rule, a
  handoff or anything an agent wrote. The switch is looked at again when a phone's task is handed
  over. A signed change is asked with Face ID as a prompt is; taking one back is not. Each
  one is started exactly as if it were sent then: a prompt into the session it was written for, or
  a new task in the background, in a folder looked up again. It gets **no other
  rights**: what it asks waits for you like any request, and the notification says that a
  lined-up task waits. Every handover is a ledger row.
  One at a time runs in a checkout, unless it has a worktree. The line stops, and says why, when
  the one before failed or waits on you, while everything is stopped, when the folder is gone or a
  limit is used up. **At most six** start while nobody is there (3 or 8 in the menu), then it
  asks. It never keeps the Mac awake by itself. What is handed over is written down before it is, with a
  token that comes back as a receipt; after a crash without one AgentBar asks and does not repeat.
  They wait in `~/.agentbar/tasks.d/` (0700, the file 0600). A program that runs as you could write there, as it could into any agent's own settings.
- **A photo** you add to a prompt or a new task is made small and drawn again on the phone,
  so where, when and with what it was taken does not leave it. It goes with the prompt under
  the same signature and switch. The Mac treats it like marks on a picture (below): 480 KB at
  most, drawn again, `~/.agentbar/marks/` (0700, the file 0600), and gone when nobody took the
  prompt, after a week, or as the forty-first. The agent gets the path as text and may ask you
  before it reads it. The photo picker is the system's and shows the app only the one you
  choose; the camera opens only on **Take a photo**, and iOS asks for it then, unless you
  allowed it to scan the pairing code.
- **A conversation** is read from the session's own transcript only while a phone has it
  open, and sent over that connection. Its last 60 lines, control and invisible
  characters removed.
- **What an agent changed** (`PhoneChanges`) is worked out only while a conversation is open,
  from Rewind's own snapshots; nothing in your repository is written. The phone gets the names
  and counts of the files your project changed since the turn began, and the lines of one
  file when you open it, never by a path of its own: only a file on the list it was given. What
  looks like a secret is covered as in a memory. A file that is one by its name (`.env`,
  `*.pem`, `credentials`…) or holds a private key is listed without its lines, and so is one
  with more than 1,500 changed lines. Files your `.gitignore` names are not in it at all.
- **What an agent finished** (`Works`) is found in the session's own transcript, by what a tool
  gave back, never by what the agent or a page said. Nothing is opened to make the list, and
  nothing is fetched from claude.ai, by the Mac or by the phone.
  An **artifact** is a link of exactly the form `https://claude.ai/artifact/<id>`, given by a
  tool that publishes; the Mac and the phone both check it, and a tap hands it to iOS.
  A **document** is a PDF, an Office file, or a page, text, table or picture the session made
  itself outside the project's code. The phone asks by an id out of the Mac's list, never by a
  path, and each time the Mac looks again, at the file it has already opened: an ordinary file
  of yours with one name, no link anywhere on its way, still the kind its name says, at most
  20 MB, in your home, the session's folder or a temporary one. Hidden files, `~/Library` and
  names that say secret (`BlastRadius`, the decoys) are neither listed nor sent. In text and web
  pages what looks like a key or a password is covered, and a file holding a private key is not
  sent. **A PDF, an Office file and a picture go as they are**: nobody looks inside for secrets.
  On the phone a document is one encrypted file while it is open, and is deleted when you leave
  it. A web page is shown without its scripts and cannot load anything. Sharing one is your tap.
- **Stopping one agent** (`StopOne`) writes `stops.d/<session>.json`, which that session's hook
  reads, and in the background presses Escape at that one desk. It can only refuse: no other
  session is touched, and only a prompt a person wrote to that session lifts it. AgentBar
  never lifts it by itself, and no link, rule or agent output stops or resumes anything. One
  limit: an agent that wakes itself on a timer with ordinary words, as Claude Code's `/loop`
  does, looks like a person writing, and carries on when that time comes.
- **Notifications through iCloud** are what a phone gets without a push key: turned on in the app,
  the Mac leaves a sealed note in a zone of your own private iCloud database, and Apple tells
  your iPhone. Apple sees that something was left, when and how large it is, and carries the one
  line "Something happened on your Mac". The note is sealed with the same key as below, the zones'
  names are hashes keyed by the pairing, and everything the other way shows (urgent, the badge,
  whether Deny can be offered) is inside the seal. At most eight notes lie there until they are written
  over, and a word of what was taken back. All of it is deleted when you forget the phone or switch notifications off. The
  phone only reads there, and nothing in these zones can answer or start anything. Other devices of
  your account are told that something came, not what.
- **Notifications with a push key** you add yourself (Settings ▸ iPhone App ▸ Advanced), or with a
  relay that holds one, go that way instead. What a notification says is sealed on the Mac with a key derived
  from the pairing and opened on the phone. Apple, and the relay, see: the phone's push
  token, when, how large, how many wait (the badge), whether it is urgent and whether
  Deny can be offered, two hashes keyed by the pairing for grouping and replacing, and
  the line "Something happened on your Mac". A **Live Activity** is different: iOS draws
  it itself, so its counts (working, waiting), whether everything is stopped, three times,
  which agents they are (`claude`, `codex`; four at most, for their mascots), what kind of
  thing the first request wants (`command`, `question`), one of the hashes above for it, and
  a usage limit once it is at 90% are readable to Apple. No project, command or path is in it.
  **Deny in the opened Dynamic Island** is a notification's Deny: unsigned, for the one
  request whose hash is shown, checked again by the Mac and in the ledger as `phone`. It is
  offered only when a single request waits and never on the lock screen, and there is no
  Allow and no Stop there. A link that opens a request only shows it. With several Macs paired, the
  phone keeps one opening key for each and drops it with its Mac. What you want to be
  told about is kept with the pairing and goes with it.
- **The push key** (`.p8`) is kept in this Mac's Keychain, for this device only, and is
  never shown, logged or sent; Apple gets signatures made with it, each used for forty
  minutes. A copy of AgentBar under `AGENTBAR_HOME` keeps its own file and cannot reach
  Apple at all.
- **Which requests were told** is in `phone-told.json` (0600), as ids without words, and the
  last day a phone was told is ready in `phone-days.json` (0600). That one is sent only when
  the person asked for it on the phone, at the time they set, with hours and a number of
  sessions; the cost goes along only with **The whole request** chosen.
- **The phone's notification centre** keeps what its notifications said, no more: with
  **Who and what for** no command, change or question. It is in the app's own container on
  that iPhone, encrypted until the first unlock after a restart, in no backup, for 60 days, and is
  deleted with the Mac. What comes before that unlock is kept as it was sealed. It only leads
  to requests; nothing is allowed or denied from it.
- **Background sessions** can be started, typed at and seen from the phone; see the next
  section.
- **A relay** is used only when you type one in. It sees your IP addresses, a
  room id derived from the pairing key, and the size and time of ciphertext. It cannot
  read a frame or make one, but it can drop them. With your push key in its secrets it
  can also send notifications, to this one app only, and it refuses any whose readable
  part is not the fixed line above.
- **What stays on the phone**: the pairing, and for the widgets a few counts and names
  in the app's own container. The last picture of each Mac (for a day, without anything
  that waits for an answer, and without prompts, commands or recaps when the phone has no
  passcode), the last recaps, and the tasks you sent or were writing (the last 20 and
  those you keep; delete them under New task ▸ Sent before), and what you began to write to a
  session, with its photo (until it is sent, two weeks at most), are in files that iOS keeps
  encrypted while the phone is locked and leaves out of backups. They go when the Mac is
  forgotten.
- **Lost phone:** Settings ▸ iPhone App ▸ Remove. It is cut off at once.
- Someone on your network can tell that a Mac runs AgentBar with the phone switch on,
  from the Bonjour name.

### Reach this Mac from anywhere

Two more ways to the Mac (`PhoneMail`, `PhoneLive`), both behind this one switch in **Settings ▸
iPhone App**. It is on for the first iPhone you pair, and the question you answer then says
so; for one paired earlier it is off until you turn it on. A copy built from source has
neither, and the switch says why.

**The mailbox** is a zone in your own private iCloud database. We have no access to it and run
no server. Both sides leave notes there that carry the same sealed channel as every other way,
so an answer still needs its signature, its digest and its one connection. On top of that:

- Every note is sealed once more (ChaCha20-Poly1305) with a key made from the pairing key,
  and only under its own record name. Names are keyed hashes. **Apple sees** that you use this,
  how many notes there are, how large and when. No name of a project, phone or Mac.
- **Somebody with your Apple Account** can read and change that database, and finds only
  sealed notes. They can delete or hold them back, so that nothing comes through, and put old
  ones back, which does nothing: a connection begins with a half of a key the Mac made for one
  use, notes are numbered, and a command is taken once.
- **Nothing late is done.** Each note from the phone names the newest time of the Mac's own
  clock it has read. The Mac takes no command that answers something older than a minute, and
  its clock goes on while it sleeps. The phone says "no answer" only after 80 seconds, so
  what it gave up on does not happen afterwards. No clock of iCloud's or the phone's is
  believed.
- **The mailbox stays small:** a note is removed once it is read, asking a sleeping Mac again
  writes over the last question, and what a connection leaves is swept out after it.
- Only the Mac can make the mailbox. A phone that finds none cannot make one.

**The fast line** is a `cloudflared` quick tunnel to a port on `localhost`, opened when the
paired phone asks for it through the mailbox and at no other time.

- **The address is no secret worth having.** Who finds it meets the handshake. Only the phone
  it was opened for gets further, it cannot be used for pairing, and nothing answers before
  that. Four may try at once, for 15 seconds each. After 20 who could not prove themselves the
  line is closed and that phone gets no new one for ten minutes: somebody can take the fast
  line from you this way, and not more.
- **Cloudflare sees** both IP addresses, times and sizes, and ends the TLS. What is inside is
  sealed for the phone. The phone goes only to an `https` address under `trycloudflare.com`.
- It ends two minutes after the phone has gone, when the Mac sleeps, when AgentBar quits or
  crashes, with the switch, and when the phone is removed. At most two are open, and at most
  eight are opened in ten minutes. Each opening and end is a row in the decision record
  (`line`), without the address.
- AgentBar does not install `cloudflared`. It runs the one that is there.

**A lost phone:** **Remove…** ends every connection at once, closes the fast line, forgets the
key and deletes the mailbox. Without the key in the Mac's Keychain none of its notes can be
opened, also if iCloud can not be reached at that moment; the deletion is then repeated until
it is done. What the phone has on it, and what is behind its Face ID, is the matter of its
passcode, as on every way.

What this does not protect from: somebody who holds the pairing key and can also write into
your iCloud is that phone, except for what needs its Face ID.

### What an agent may show

`agentbar show` ([docs/show.md](docs/show.md)) lets any program running as you put a
picture into AgentBar. What it hands over is treated as hostile:

- The CLI passes the picture's **bytes**; the app opens no path an agent names. It reads
  them only from a regular file of yours in `~/.agentbar/shows/in/` (0700), never through
  a link, up to 30 MB and 100 megapixels, as PNG, JPEG, HEIC or WebP. It draws them again
  and stores that, so no metadata or trailing data survives.
- A **page** is a port and a path, never a host: `http` on this Mac's loopback, at a port a
  session serves at that moment. It is drawn in an in-process WebKit view with a store
  that is thrown away, in a window that is never put on screen. A navigation of the page to
  any other address or port is stopped before the request goes out, and frames of other
  sites are not loaded. **The page's own scripts run, and may load things from the
  internet,** as in any browser; its content runs in WebKit's sandboxed process.
- The title and note are cut, stripped of control and invisible characters, and shown as text.
- The phone asks for a picture by an id from the list, which never becomes a path.
- **Marks on a picture** go back as a prompt (`ShowMarks`), signed behind Face ID and held to
  every rule of one: its switch, Stop all, what its text may be, one at a time, the ledger.
  The phone names the picture, not the session: that is the one that showed it. The marked
  picture is at most 480 KB, drawn again like any other, and written to `~/.agentbar/marks/`
  (0700, the file 0600) under a name AgentBar makes. The agent is told the path and nothing of the
  picture's title, which is an agent's text. It goes when the prompt was not taken, after a
  week, or as the forty-first. Any program running as you can read it, as with a prompt.

### Pull requests

**Settings ▸ General ▸ Show each branch's pull request** (`PullRequests`) is off until you
switch it on, because it is traffic AgentBar does not otherwise make. On, AgentBar runs your
own GitHub CLI: `gh pr list` for the branch of a session. That reads, and no link, rule or agent
can switch it on. The one thing AgentBar ever changes on GitHub is a merge you hold a button for
on your iPhone (below). It never comments, pushes or closes anything.

- **What goes out** is the repository's name and the branch's, to the GitHub host you are
  signed in to with `gh`, and from there back come the number, title, state, last commit, the branch it goes
  into and the checks with their links.
  AgentBar never reads or passes on the token. A host `gh` is not signed in to is not asked.
- **When:** only for a session that is on screen, here or on a connected iPhone, in the
  background, at most every five minutes for a branch, or every minute while its checks run or
  fail, with ten seconds to answer. Also right before a merge or a request to fix something, and
  in the background for a session you let fix its checks by itself. Without
  `gh`, or signed out, nothing runs. It cannot ask you anything, and no hook waits for it.
- **The repository** is read from the project's own `.git/config`; an address that is not
  plainly `host/owner/name` is not asked about. Any program running as you, an agent too, can
  edit that file, so it can choose which repository on that host is asked.
- **The link** is opened only by your click, and only when it is `https`, on that same host,
  that repository and that number. Nothing an agent wrote becomes a link.
- **What others wrote** there, titles and the names of checks, is shown as text, without invisible
  characters. In a prompt the names stand apart as names, not instructions, with only plain
  `https` links, and no log is quoted. `gh` gets a list of arguments, never a shell line.

**Let it fix this** on the iPhone sends that session's agent a prompt AgentBar writes itself, from
what GitHub says at that moment. It is a prompt like any other: signed, behind the prompts switch.

**Fix failing checks by itself** (`FixItself`) sends that same prompt without a tap. It is off for
every session until you switch it on, on the iPhone, with Face ID each time. The switch is kept in
memory only, so no file, link, rule or agent can set it. It asks only a session whose turn is over,
when every check has ended, never while everything is stopped, never twice for one commit and at
most three times for one pull request. It goes off when the session ends or is stopped, when
prompts are switched off, and when AgentBar starts. Each time is written into the decision record
(`fix`) first, and what cannot be written is not sent. The three are counted from that record,
which keeps 30 days and is sealed, and from memory.

**Merging from the iPhone** (`PullMerge`) has its own switch in Settings ▸ iPhone App ▸ Advanced,
off by default. A merge is held, then signed with a Face ID of its own, and taken once. It names the pull
request, its last commit and the branch it goes into as they were on the screen. The Mac asks
GitHub again and refuses when any of these changed, when a check fails or still runs, when the
checks cannot be seen, when it is a draft, or when GitHub does not call it ready to merge. Then
your own `gh` merges it with `--match-head-commit`, so a commit pushed in between is refused by
GitHub, in the way the repository allows, never with `--admin` or `--auto`, and deletes no branch
(a repository may be set to do that itself). No token reaches the phone. No link, rule, agent,
Siri, watch or notification can ask for a merge, and none happens while everything is stopped. Each
is in the decision record (`merge`).

### Sharing a local page

**Sharing local pages** ([docs/share.md](docs/share.md)) opens a public link to a dev
server on your Mac through `cloudflared`. It is off by default (Settings ▸ Sharing &
Computers) and works without an iPhone.

- **Only you open one:** a command signed behind Face ID on the paired phone, or a click
  on the Mac and a yes to a dialog that says what it means. There is no CLI command and no
  `agentbar://` link for it, and neither a rule nor an agent's output reaches it. (Any
  program running as you could start a tunnel by itself. AgentBar does not prevent that.)
- **Anyone with the link can open it** unless you list e-mail addresses. A limit that
  `cloudflared` cannot give (before 2026.9.3) or does not confirm closes the share.
  The addresses are arguments of that process, so other programs on your Mac can see them.
- **Cloudflare ends the TLS** and can read the traffic.
- **Visitors reach the dev server itself.** It believes they are on your Mac, since the
  proxy gives it the `Host` and `Origin` it expects. The proxy refuses the known paths that
  open an editor, restart the server or talk to its tools, but it cannot know every one,
  and a dev server may serve your source code.
- **It ends** on time (4 hours at most), with its server or session, on Stop All, on sleep,
  on quit and when the switch goes off. The proxy closes first and cuts every open
  connection. `cloudflared` is tied to AgentBar by a pipe and ends with it, crash included;
  the next start ends a leftover only if its process id and birth time match the note.
- The decision record has a row for the start and the end, without the link or any address.
- Before a link is shown, AgentBar asks Cloudflare's name servers (`dig`) whether they know
  its name. Nothing but that name is in the question.
- How often the page was opened is counted, for the phone, in memory and as a number only.

## Background sessions (desks)

A paired iPhone can start an agent on this Mac with no window, in a terminal AgentBar holds
itself (`Sources/AgentBar/Desk/`, [docs/desk.md](docs/desk.md)). Off until **Prompts and tasks
from the iPhone** is on. What could go wrong, and what stands in the way:

- **Somebody else starts one or types.** Starting and typing are signed behind Face ID like
  Allow, for one connection, once. No link, rule, hook or agent output reaches either. Ending
  one and opening its window are not signed: they let nothing happen.
- **Text lands in the wrong place.** AgentBar still types into no terminal of yours. A
  desk is a pseudo-terminal it opened, reached by a socket named after its id, and one
  command goes to exactly one. The folder comes from an id the Mac gave out, never a path.
- **Text does more than it says.** Control characters are dropped, so text cannot press a
  key or end its own paste. Several lines go in as one paste where the program supports it;
  where it does not, each line is entered on its own, as when you paste into any terminal.
- **Typing past a refusal.** The phone may not allow a command that reaches too far. While a
  session at a desk waits for one, typing is refused too, except Escape and interrupt, until
  the wait is over. This knows only what the agent's hooks report. An agent whose hooks do
  not ask AgentBar (Gemini, Cursor and others, `docs/permission-surfaces.md`) shows its
  question only on its screen, and there you are the judge, as in a terminal.
  It covers every session at the desk, also an agent started by the agent there.
- **What is typed is typing.** A signed line at a desk does what it would from the Mac's
  keyboard, the agent's own `/` commands included. One that starts with `!`, which agents
  run in a shell without asking, is refused; a determined person with your phone and your
  face can still get an agent to do most things by asking it.
- **A prompt answers a question.** A prompt's Return is pressed only once its text can be
  seen on the screen; otherwise it is not sent, and the phone says so.
- **Stop.** While everything is stopped nothing starts and nothing is typed but the
  interrupt key. Lines still waiting their turn are dropped then, also when a request that
  reaches too far appears, and none is typed more than ten seconds after it was sent.
- **Another program types into it.** `~/.agentbar/desks` is 0700, each socket 0600, and both
  ends check that the other runs as you. A program that already runs as you, an agent
  included, can connect to a desk, read it and type at it, as it could with a `tmux` session
  of yours. That is not a boundary AgentBar claims to hold.
- **What is on the screen** goes to the paired phone while it looks, encrypted like the
  rest. It is kept in memory only: at most 2,000 lines in the desk's process, and the last
  screen of an ended one in the app for an hour. The file about a desk names the agent, the
  folder, times, process ids and the exit code. The task you gave an agent that takes one on
  its command line is visible to your own user in `ps`, as from any terminal.
- **It is left behind.** A desk ends with its agent. End closes the agent, everything it
  started and everything on its terminal: a hang-up, then a request to end, then a kill. A
  desk whose socket is gone ends by itself, and what a killed one left
  is ended when AgentBar notices, at the latest at its next launch. At most eight run at once.
- **Quitting AgentBar does not end desks.** `agentbar desk list` shows them, `agentbar desk
  end` ends one without the app.
- Starting one, what was typed (its first 300 characters) and ending one are ledger rows
  with `via: "phone"`, so do not type a password there.

## One-use computers

A one-use computer (`Computers`, `docs/computer.md`) is a small Linux screen and browser
in a container on this Mac, for one piece of work. It is there so that an agent, or you
from your phone, can open strange pages and run strange code somewhere that is not your
Mac. What it is held to:

- **Off by default.** The switch is in Settings ▸ Sharing & Computers and is also the yes to the
  download. A second one, also off, lets agents open and use them (`agentbar computer`).
  No link, rule or agent output turns on either. From the phone, opening one and touching
  its screen need Face ID; closing does not. The phone is told what an agent does with one
  in a few plain words ("Typing", "Opened example.com"), never what it typed, which command
  it ran or more of an address than its host.
- **What was done is kept to look back at**: the last 60 steps and their small pictures, in
  AgentBar's memory while the computer is open, on no disk, and sent to a paired phone that
  asks. No picture is taken for typing; a later one shows what the screen showed, so also
  text that a page leaves readable.
- **The person's hand goes first.** While you use the screen, and for five quiet seconds
  after, an agent's click or key is held and then refused until the agent has looked again.
  The phone says that you are writing without a signature, because it only holds something
  back. This is manners between two hands, not a wall: a command the agent runs inside can
  still change what is on the screen.
- **Nothing of yours goes in**: no folder of the Mac is mounted, no engine socket, home,
  key, sign-in or environment variable. A project goes in as a copy of the files git
  tracks or would, without the ones whose names say secret (`.env`, keys, whatever
  `BlastRadius` calls secret). A secret inside an ordinary file goes in with it: the
  names are checked, not the contents.
- **Few rights inside**: an unprivileged user, every capability dropped, no new
  privileges, no setuid program, a read-only system, two processors, 3 GB of memory and
  512 processes at most. Its files are in memory only. Chromium runs without its own
  sandbox there, because that sandbox needs rights the container does not have: a page
  that breaks out of the browser has that computer, not the Mac.
- **The network is fenced from outside** (`ComputerFence`), before the browser starts and
  before your project is inside. Private and link-local ranges, the networks this Mac is
  on and all of IPv6 are closed; the engine's name server is open on port 53 only. The
  rules are read back from the kernel, and a computer that has none is not opened. It
  holds no right to change them. **What is not closed:** the open internet, so code in
  there can send out what is in there; another network this Mac joins later, if that one
  uses public addresses; and names, which your resolver answers also for home devices.
- **The Mac's own pages** come in only by name of the port, only while an agent's session
  serves it, over the pipe AgentBar holds. The network has no way to the Mac, so nothing
  else on `localhost` can be reached.
- **What comes out** is one regular file at a time, asked for by name, written under a
  name AgentBar makes, into `~/.agentbar/computers/<id>/`, and marked like a download. A
  paired phone can fetch a file that came out this way, up to 20 MB, by a number AgentBar
  gave it, until AgentBar quits; never another file, and never by a path. The
  program inside can send pictures, short texts and those bytes; each is bounded and
  checked, and a program inside that does not keep to its share loses its line, and none of it is run or followed. What a page in it says is a stranger's text,
  and `agentbar computer help` tells agents so.
- **It ends**: closed, with its session, after 20 minutes without use, after four hours,
  on Stop all, and when AgentBar goes, also when it is killed, because the program inside
  ends when its input does. On an ordinary quit each is also removed from outside. Leftovers are looked for at every start, by label, and only
  this AgentBar's own.
- **How strong the wall is depends on the engine.** With OrbStack or Docker, containers
  share one Linux kernel inside the engine's virtual machine: a hole in that kernel could
  lead to your other containers, and with OrbStack to files that virtual machine can see.
  Apple's `container` gives each a virtual machine of its own. That path is written from
  its documentation and has not been run yet.
- An agent that runs as you can call `docker` itself. This is a safer way to do it, not a
  boundary around the agent.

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

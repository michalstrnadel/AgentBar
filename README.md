<div align="center">
  <img src="docs/assets/app-icon.png?v=2026-12-22" width="96" alt="">

# AgentBar

**The remote control for your coding agents**

Claude Code, Codex and others work on your Mac. From your iPhone you see what they do,<br>
approve the next step, and undo what went wrong.

<img src="docs/assets/iphone-tour.gif" width="800" alt="Claude waits for approval on an iPhone and at the notch of the Mac; it is allowed from the iPhone and goes on. Then every agent in one list, a slider for how hard an agent thinks, a choice of models, and a turn taken back by holding a button">

[Website](https://michalstrnadel.com/agentbar/) · [Download for Mac](https://github.com/michalstrnadel/AgentBar/releases/latest/download/AgentBar.dmg) · [Quick start](#quick-start) · [Agents](#agent-support) · [Changelog](CHANGELOG.md)

  ![Notarized by Apple](https://img.shields.io/badge/notarized-by%20Apple-black?logo=apple)
  [![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
  ![macOS 12+](https://img.shields.io/badge/macOS-12%2B-black)
  ![Linux CLI](https://img.shields.io/badge/Linux-CLI-yellow)
  ![Swift](https://img.shields.io/badge/Swift-AppKit-orange)

</div>

## Install

Your agents run on the Mac, so start there. The Mac app is free, open source and complete on
its own: it shows your agents in the menu bar or under the notch.

```bash
brew install --cask michalstrnadel/tap/agentbar
```

**The iPhone app is coming to the App Store.** It will be free for a week, then $4.99 once, with
no subscription. Other ways to install the Mac app are [below](#more-ways-to-install), and
Linux has a [CLI](#linux-cli).

## What you can do

<table>
<tr>
<td width="42%" valign="middle">

### Answer without looking for the terminal

Every request waits in one place with its exact command. Allow it, deny it, or deny it and say why: the agent reads the note. You can write rules for what you always allow. A new rule only watches at first.

</td>
<td width="58%">

<img src="docs/assets/deny-with-note.gif" width="100%" alt="Claude asks at the notch to run npm install left-pad; it is denied with the note use pnpm in this repo, not npm, and in the terminal Claude reads the note and runs pnpm instead">

</td>
</tr>
<tr>
<td width="42%" valign="middle">

### Undo what went wrong

Before each turn and before a risky command, AgentBar keeps a copy of the project (a git checkout), never in your <code>.git</code>. Hold a button and the files are back. What cannot be undone, such as a push, is named first.

</td>
<td width="58%">

<img src="docs/assets/rewind.gif" width="100%" alt="An agent runs rm -rf src and the files vanish; the session row says a rewind point was taken just before; the Rewind page lists the five files going back and names a git push it cannot undo; the button is held, the files are back, and Undo is offered">

</td>
</tr>
<tr>
<td width="42%" valign="middle">

### Stop every agent at once

One button, and no agent takes its next step. Hold it to let them carry on. Tripwires can do it for you when a command loops, spending runs over a limit, or a decoy secret is read. They are off until you switch them on.

</td>
<td width="58%">

<img src="docs/assets/stop.png" width="100%" alt="The island stopped: Stopped · 3 agents, every tool call is refused, 2 running commands frozen, Hold to resume">

</td>
</tr>
</table>

And also: see whether your Claude and Codex limits will last, change an agent's model or effort, line up tasks for the night, keep the Mac awake
while agents work, see when two of them edit the same file, and look back at your day.
[Everything it does](#features).

## On your iPhone

<p align="center">
  <img src="docs/assets/iphone-home-busy.webp" width="23%" alt="The iPhone app: five requests waiting, what is left of the Claude and Codex limits, and a button to stop all">
  <img src="docs/assets/iphone-rewind.webp" width="23%" alt="Rewind on the iPhone: the files that go back, the one that goes away, and what is not undone">
  <img src="docs/assets/iphone-works.webp" width="23%" alt="Files and artifacts the agents made, opened from the iPhone">
  <img src="docs/assets/iphone-usage.webp" width="23%" alt="Usage on the iPhone: 29% of the Claude limit left, running out around 16:45">
</p>

Approve with Face ID, talk to an agent, open the page or document it made, and reach your Mac
from anywhere through your own private iCloud. There is no account to make and no server of
ours in the middle. [More about the iPhone app](#the-iphone-app).

## Which agents

| Agent | Answer | Steer | Stop | Rewind |
|---|:-:|:-:|:-:|:-:|
| Claude Code | ✓ | ✓ | ✓ | ✓ |
| Codex | ✓ | ✓ | ✓ | ✓ |
| GitHub Copilot | ✓ | – | ✓ | ✓ |
| OpenCode | – | ✓ | ✓ | ✓ |
| Cursor, Gemini CLI, Qwen Code | – | – | ✓ | ✓ |
| Antigravity | – | – | ✓ | – |

Steer means changing the model or effort and compacting. The list differs because each agent
lets others do different things. Cursor cloud agents, Devin and Codex cloud show their status.
[Details for each agent](#agent-support).

## Quick start

```bash
curl -fsSL https://raw.githubusercontent.com/michalstrnadel/AgentBar/main/Scripts/install.sh | bash
```

1. The app lands in `/Applications` (or `~/Applications` when that isn't
   writable; `AGENTBAR_INSTALL_DIR` overrides), launches, and installs its hooks.
   A welcome window asks where it should live — menu bar, Dynamic Island, or both —
   then, over three more pages you can skip, shows which agents it wired, lets you try
   an approval, a stop and a rewind on made-up data, and says where everything else lives.
2. Open a **new** Claude Code session (hooks load at session start) and give it any task.
3. Watch it: the mascot animates while the agent works, and the moment it
   asks for permission you get a **needs approval** row — click **✓ Allow**,
   **✓ Always**, or **✕ Deny** right there. No terminal switch needed.

That's the whole loop. More install options below; troubleshooting at the bottom.

If it saves you a trip to the terminal, starring the repo is how the next person
finds it.

### What the installer changes (and how to undo it)

AgentBar is local-only — no telemetry. It checks GitHub Releases for updates every few
hours; everything else stays silent until you switch it on. The first such switch is
**Settings ▸ Usage**: Claude's own quota, from `api.anthropic.com`
using the login Claude Code already stored, or from `claude.ai` if you sign in there.
Another is **Settings ▸ General ▸ Show each branch's pull request**, which asks GitHub through
your own `gh`. The usage switch reports what came back, in a sentence under itself, including every way it
can fail; **Check now** asks again on the spot. The simplest way in is **Sign in to Claude…**, which opens claude.ai's own login
page in a window and keeps the session in AgentBar — no terminal, no token, and no
reading of your browser's cookies, which AgentBar does not do. If your sessions run under their own `CLAUDE_CONFIG_DIR`, that login is somewhere
AgentBar cannot read — **Use a token…** takes one from `claude setup-token` and keeps it
in AgentBar's own Keychain item, which the same button removes. Everything else, including every token count
and every other provider's quota, is read from files already on your disk.
The install touches exactly these, all reversible (see [Uninstall](#uninstall)):

- Copies the hook scripts to `~/.agentbar/hooks/`.
- Merges AgentBar hook entries into your Claude Code settings — `~/.claude/settings.json`,
  and your `CLAUDE_CONFIG_DIR` if you set one. Existing hooks are preserved.
- Writes into `~/.codex/config.toml` **only if you use Codex**: a `notify` line if
  it has none, and a hooks block between two marker comments — what is outside them
  stays as you wrote it, and Codex asks you once before running any of it.
  Merges into `~/.cursor/hooks.json` / `~/.gemini/settings.json` /
  `~/.gemini/antigravity{,-cli}/hooks.json` / `~/.qwen/settings.json`
  **only if those exist**. Writes its own `~/.copilot/hooks/agentbar.json`
  **only if you use Copilot** — a separate file, so your own hooks stay untouched.
- Copies a plugin to `~/.config/opencode/plugins/agentbar.js` **only if you use OpenCode**.
- Copies the [Claude Code mod](#claude-code-mods) to `~/.agentbar/mods/` — and that is
  all, until you switch it on: it is the one integration that starts **off**.
- The SessionStart hook launches AgentBar in the background when an agent session begins.
- **Before it writes into any of those settings files it keeps the file as it was, beside
  it** — `settings.json.agentbar-bak-20261001-142233` (local time) — and keeps only the
  newest three of its own copies per file. A launch that would change nothing writes
  nothing and keeps nothing, so the copies only appear when something actually moved.
  **Settings ▸ Agents ▸ Show changes…** (or **See what changed…** on the welcome
  window's agents page) shows every write as a unified diff with the copy it kept, and what a re-install
  would change right now before you let it. On Linux, `agentbar install-hooks` prints the
  same diff for each file before writing it and keeps the same copies.
- Every agent it finds is wired, unless you turned it off: the switch in **Settings ▸
  Agents**, `agentbar unwire <id>` on Linux (or `install-hooks --skip a,b`
  / `--only a,b`). Turning one off takes AgentBar's entries back out of that agent's
  settings — backed up and diffed like any other write — and every later run leaves it
  alone (`~/.agentbar/wire-disabled`). `agentbar wire <id>` or the switch puts it back.
- Nothing else is granted automatically: the exact-tab jump-back asks for
  **Automation** access the first time you click a row, and approving a plan
  (or a Codex/Copilot prompt) asks for **Accessibility**. Decline either and
  AgentBar falls back to bringing the app forward and letting you answer there.

The installer prints this summary before doing anything, and never modifies a tool you
don't use. To undo a single change, copy the `.agentbar-bak-…` file back over the original. Hooks are snapshotted per session — start a new agent session afterward.

## Features

<p align="center">
  <img src="docs/assets/menu-bar.gif?v=2026-10-20" width="390" alt="AgentBar in the menu bar: the Claude mascot gets an amber dot, a click opens the menu on myapp needs approval with git push origin main and a ✓ Allow / ✓ Always / ✕ Deny / ⌨ Terminal strip, a website and an api session working below it, the quota meters, Today and Your Day; the pointer clicks ✓ Allow and the menu closes on Claude back at work">
  <br><sub><b>Menu bar mode</b></sub>
</p>

<p align="center">
  <img src="docs/assets/approvals.gif?v=2026-10-20" width="640" alt="Three agents, three questions, one place to answer them: Codex, Claude and Copilot each ask for a shell command and line up in the island under the notch. Codex's git push is allowed in one click; Claude's npm install left-pad is denied with the note 'use pnpm in this repo, not npm', and its terminal shows it reading the note and running pnpm instead; Copilot's npm test meets a rule that only watches, and the Rules page shows it would have allowed 14×, as you did">
  <br><sub><b>Dynamic Island mode</b> — pick either (or both) in the welcome window</sub>
</p>

<p align="center">
  <img src="docs/assets/hand-a-file.gif?v=2026-10-07" width="720" alt="A screenshot dragged from the desktop onto a Claude session in the island: the row says 'Drop to hand it to Claude', then '✓ In Claude's prompt — add a word and press Return', and the escaped path appears in the terminal's prompt with no Return pressed. A Codex row says 'quiet 12m?', and the footer meter reads 'Claude 12% left · out ~15:03' in amber">
  <br><sub><b>Hand a file to an agent</b> — and a session gone quiet, and when the limit runs out</sub>
</p>

- **Two surfaces, your pick** — the classic **menu bar** item, a **Dynamic Island**
  pill under the notch or a small tab on a screen edge, or **both**. Pick it in the welcome window on first launch,
  change it any time from **Appearance…**; no relaunch. See
  [Dynamic Island](#dynamic-island).
- **Live status per agent** — an animated mascot works the bar while an agent works:
  Clawd the crab (Claude), who acts out what the session is doing in
  [twelve scenes](#clawds-scenes), the knot + a braille dot-matrix that literally spells
  *codex* (Codex), the pixel mascot head + dots spelling *copilot* (Copilot), and the
  animated pixel rainbow arch (Antigravity).
- **Notifications that only carry what wants you** — off by default, and three
  separate switches: an agent **needs approval** (Allow and Deny on the banner
  itself, answerable without switching apps), a session **failed**, and **everything
  went quiet** — one summary of the whole batch, and only once you have actually been
  away from the keyboard for a couple of minutes. Nothing is announced for merely
  finishing. **Send a test** checks they reach you; if nothing appears but it shows up
  in Notification Center, a Focus is on — macOS files banners rather than showing
  them, which is working as designed.
- **What happened today, with its weight** — sessions that finished, how long they
  actually worked (not how long their windows were open), what they cost and what
  moved in the repo: *"12 sessions · 3h 40m · 4.1M
  tokens"*, and per row *"AgentBar · 34m · 1.2M · 7 files +210 −80"*. Token counts
  come from each agent's own local files (Claude's transcript, Codex's rollout,
  Copilot's session store); the agents that publish nothing simply show nothing,
  never a zero. In the menu bar dropdown it is the **Today** row, and behind the
  island's **⋯**. **Appearance…** can also put it along the bottom of the island —
  the day's total, a bar per session, or both. `agentbar history` says the same in a terminal. Live status forgets a session
  the moment it ends; this doesn't.
- **Pick the island's display** — on a multi-monitor desk the island can be pinned
  to one screen instead of following the pointer around. The welcome window draws
  your displays the way System Settings does; unplug the pinned one and it falls
  back to the pointer until it's back.
- **Permission alerts** — an amber dot the moment an agent waits for your approval.
- **It remembers what you decided** — the fifth time an agent asks to run the same
  thing, the card says so: *“Allowed 23× here · last Tue”*, counted per repo, because
  a command that is routine in one checkout is the opposite in another. Once a prompt
  has been allowed five times and never refused, **✓ Always** is pointed at — pointed
  at, never pressed. Kept in `~/.agentbar/decisions.jsonl`, never sent anywhere,
  switchable off in **Settings ▸ Approvals**, and `agentbar forget` empties it.
  Every row is chained to the one before it and sealed with a key kept in your
  Keychain, so the record can show nobody has edited it since:
  `agentbar ledger verify` names the first line that was changed, and
  **Diagnostics ▸ Decision record** says the same.
  Keystroke approvals (Antigravity, and Codex sessions older than its hooks) write
  **nothing**: a key pressed at a terminal is not a decision anybody here witnessed.
- **Rules you wrote** — the one thing AgentBar will answer without asking, and only
  ever a rule you typed yourself. When you have answered the same prompt the same way
  five times, the card offers to write it down; **Settings ▸ Rules** is where they
  live, in plain JSON at `~/.agentbar/rules.json` that you can edit by hand. Writing
  one shows you what it will **not** answer, and gives you a field where you type a
  real command — `git push --force origin main` — and are told on the spot whether
  this rule would have taken it, and which clause stopped it. A new rule starts out
  **watching**: it answers nothing and writes down what it *would* have done, so you
  can look at a week of that before you let it speak for you. The rule's line says
  whether *you*, answering those same prompts, did what it would have done — and once
  it has matched you ten times across three days without a single disagreement, it
  offers a **Let it answer** button that still asks before it changes anything. A rule
  that **refuses** may cover every repository on the machine. A rule that **approves**
  names one — and before it answers, the command itself is checked again, not just its
  shape: anything chained, piped, redirected or substituted, anything under `sudo`, a
  destructive git or `rm`, anything reaching off this Mac, a path outside that
  directory, or anything that touches how permission itself is configured comes back
  to you. No setting turns that off. Every firing writes a row naming the rule, so
  **Settings ▸ Rules** and `agentbar rules` can tell you what each one has
  actually done. Nothing in the file applies while any of it is wrong, and
  Diagnostics says so — because a rule that silently stopped working looks exactly
  like AgentBar working normally.

  <img src="docs/assets/watching-rule.gif?v=2026-10-20" width="400" alt="A rule that watches first: Copilot asks for npm test in the island and you click Allow yourself; Settings ▸ Rules then shows the rule 'Allow npm test in api' set to Watching — would have allowed 14×, you did the same 14× — with a Let it answer button, beside 'Deny npm publish everywhere', which is answering">
- **Your week of decisions** — the top of **Settings ▸ Approvals** lists the five
  prompts that held your agents up longest over the last seven days: how often you
  were asked, how long they waited (*“14× · 7m waited”*, or *“at least”* when an
  older hook left a wait unrecorded), and how you answered. Beside each one is the
  rule you already wrote for it — and while it is watching, what it would have done:
  *“would have answered 9 of 9, about 4m”*. A prompt with no rule that you answered
  the same way five times offers **Write a rule…**, which opens the ordinary rule
  sheet filled in; the rule starts out watching and is saved only when you press
  **Add rule**. Only your own answers in AgentBar are counted.

  <img src="docs/assets/week-of-decisions.png" width="560" alt="Settings ▸ Approvals, Your week of decisions: since 1 Oct, asked 49×, 25m waited, your rules answered 5 more. git push 14× · 7m waited, allowed 14, no rule yet, with a Write a rule… button; rm 6× denied, its deny rule is off; npm test 11×, a watching allow rule would have answered 9 of 9, about 4m; edit Sources/*.swift 11×; curl 3×">
- **How long they waited on you** — the other half of the day's account, under
  **Today**: *“18 answered · 3 by your rules · they waited 34m on you”*. Nothing else
  on the machine is standing in the right place to measure it, and the two counts stay
  apart — a rule's answer is not one you gave. `agentbar approvals` says the same, with
  the prompts you answer most.
- **Multi-session** — every running session listed with its agent's mark, project, git
  branch, state and elapsed time; click a row to jump to its app or terminal.
- **Open anything** — launch any supported agent (Claude, Codex, Copilot,
  Antigravity, Cursor, Gemini, Qwen, OpenCode) straight from the menu.
- **Start a task, not just an agent** — **New Task…** in the menu (or ⌥⌘N, once you
  switch that on) opens a small panel: a project you have worked in, an agent, and a
  line of what you want. The agent opens in a terminal, in that directory, with the
  prompt already given. It closes the moment it loses focus and takes no space until
  you ask for it. The prompt goes in as an argument, never as synthesized
  keystrokes, and only to the agents whose CLI documents one — the rest open in the
  right place and wait for you to type. A terminal that can't be handed a command
  (Warp) gets the command on your clipboard and says so, rather than opening on the
  wrong thing.
- **Two looks** — full-color mascots, or a monochrome System mode that matches the menu bar.
- **Remote Allow/Deny** — answer Claude Code permission prompts straight from the menu:
  see exactly what's requested, then Allow once, Always allow, Deny, or defer to terminal.
- **A diff you can actually read** — an edit shows the lines that *moved*, with a line
  of context and a marker where untouched lines were skipped. Where a single line was
  edited, the characters that changed stay at full strength and the rest of the line
  fades, and a change past the right edge slides into view instead of truncating —
  both halves by the same amount, so the columns still line up. The `+N −M` beside it
  counts what moved, not the size of the window it moved in.
- **Answer questions too** — when Claude asks a multiple-choice question, the island
  and the menu show the actual options: tap one and the session continues, no
  terminal switch. The terminal wizard stays live the whole time — whoever answers
  first wins. Multi-question calls become a one-question-at-a-time wizard on the
  island: each tap records and slides to the next, with Back and a 2/4 mark.
- **Allow all alike** — three agents waiting on the same `npm test` in the same
  folder are one decision: the card says **Allow all 3**. Only the exact same
  request counts (same tool, the whole same input, the same directory), only the
  ones on screen when you click, and each goes into the approval history as your
  own answer.
- **Deny with a note** — refuse and say what to do instead: *"use pnpm here, not
  npm"*. Type it on the island card (**Deny with a note…**), on the notification
  banner, or `agentbar deny --note "…"`; the agent reads it as the reason and changes
  course rather than trying the next thing. On a plan it is the feedback the plan
  goes back with. A denying rule can carry one too (**Tell it**), so a refusal you
  wrote down once explains itself every time it fires.
- **Plan review** — when Claude finishes planning, the full plan renders on the
  island as formatted Markdown (scrollable when long). **Keep planning** sends
  Claude back to refine it without touching the terminal; **Approve plan** jumps
  to the session's exact tab and answers the plan dialog for you.
- **What's left, at a glance** — one small meter per provider, answering one
  question: how much is spent and how much is left. On the **island** it is the
  footer line, drawn rather than written, at the height that line always had; in
  the **menu** it is the fuller block, with both windows and their reset times. **Codex** reports the exact
  percentage of its 5-hour and weekly windows with real reset times, plus a credit
  balance when the account has one. **Copilot** carries its own priced ledger, so its
  line is what it actually charged today in its own AIU — and it gets *no* bar, because
  the ceiling lives on github.com and a meter drawn against a guessed one would be a
  picture of a number that doesn't exist. **Claude** keeps its windows on its own
  servers: tick **Settings ▸ Usage** and AgentBar asks for them with the login Claude
  Code already stored (off by default, five-minute polling, and it never touches your
  refresh token); leave it off and you get the tokens its transcripts record for the
  current 5-hour block. A window past its reset says so rather than repeating the old
  number, everything is hidden the moment it goes stale, and `agentbar usage` says the
  same in a terminal.
- **Will it last?** — AgentBar fits a line through the last 45 minutes of each quota
  window and, only when it says the window runs out **before it resets**, tells you
  when: "out ~15:40" on the island (amber inside the last half hour), "At this pace:
  limit ~15:40 (+18 %/h)" in the menu. A forecast that changes nothing says nothing,
  and none of it ever notifies.
- **Carry it on elsewhere** — when a session's quota is half an hour from running out,
  its row says **out ~15:40 ↗**; click it (or right-click any session row, or use
  **Continue … Elsewhere** in the menu) and pick another agent. The launcher opens
  in the same project with that agent and a prompt that says where the work got to —
  your last prompt, the agent's last update, and "look at `git diff` first". You read
  it, you press Return; the first session is left exactly as it was.
- **Usage Report** — click the meters in the island's footer, or **Usage Report…**
  in the menu, and Your Day's window turns to a page of what the limits are doing
  (when each resets, a burndown against an even pace) and what the agents spent:
  today, the last 7 or 30 days, a bar for every day, and the models and projects it
  went to. Spend is read from Claude Code's transcripts and Codex's rollouts on this
  Mac and priced at API list prices — what the same work would cost on the API, not
  what a plan bills; a model without a known price shows tokens, never a guessed
  dollar figure, and a sum that some of its tokens are missing from says "over $12.40". `agentbar usage` prints the same spend with a 30-day sparkline.
  Two extras, both off until switched on: a banner when a limit runs out or comes
  back **while you're away** (Settings ▸ Notifications), and a line when Anthropic,
  OpenAI, GitHub or Cursor reports an outage on its status page (Settings ▸ Usage).
- **Hand a file to an agent** — drag files, an image from the browser, or a
  screenshot thumbnail up to the notch and drop it on a session: its path goes into
  that agent's prompt, escaped the way Terminal escapes a dragged file. It is pasted
  only into a tab AgentBar has verified is that session's own (iTerm2, Terminal,
  WezTerm, tmux), and **Return is never pressed** — you add the words. In any other
  terminal the path is copied and the row says ⌘V. Switch on **Your latest screenshot
  in the island** (Settings ▸ General) and a screenshot from the last three minutes
  waits in the open island's footer, a drag away from any session.
- **A quiet session asks** — a working session with no word from its agent for ten
  minutes (or 20, 30, never — Settings ▸ General) says **quiet 12m?** on its row. A
  question, not an alarm: a long test run is quiet too. One click jumps to it.
- **A failure looks like one** — a turn that errors out shows red and named
  instead of a green "Done", and never plays the finish chime.
- **Precise jump-back** — clicking a session row selects the exact terminal tab
  or split pane the session runs in: iTerm2, Terminal.app, WezTerm and **tmux**
  (pane, window and client — then the terminal hosting it) by tty; kitty (with
  remote control on), Ghostty and the VS Code, Cursor or Zed window best effort.
  Anything else comes forward as the app the agent actually runs in, found by its
  process ancestry rather than guessed from `TERM_PROGRAM`.
- **Turn recaps** — a finished session's row says *what* finished: one line of the
  agent's closing words under "Done", not just a green dot.
- **Activity breadcrumb** — while a session works, the island hero shows its last
  few tool steps ("Reading · Searching · Editing"), so you can tell a session
  that is grinding through files from one that is thinking.
- **Sound cues (opt-in)** — four tiny synthesized retro-console motifs: needs
  approval, question, done, and an answer-confirm tick. Generated in code (no audio
  files), silent while your screen is locked, off until you flip them on in Settings
  or the menu. **Or your own:** drop `permission`, `question`, `done` or `ack`
  (`.wav`, `.aiff`, `.caf`, `.mp3`, `.m4a`, up to 2 MB and 3 s) into
  `~/.agentbar/sounds/` — Settings ▸ General ▸ **Open folder…**.
- **Shortcuts, Raycast, Alfred** — `open agentbar://focus` jumps to the session
  waiting on you; `agentbar://new-task?cwd=…&agent=…&prompt=…` fills the launcher in
  (Return is still yours). No link can approve, deny or answer anything. See
  [docs/url-scheme.md](docs/url-scheme.md).
- **Built-in updates** — a quiet check of GitHub Releases every few hours and after every wake; a new version is
  downloaded, checked against the running app's own signing certificate, and
  installed automatically once nothing is waiting on you and you have stepped away.
  Switch it off in Settings ▸ General to install from **Check for Updates…** instead.
- **Take a break** — the island's ⋯ ▸ **Extras** holds three small games
  and **the Office**, every session at its own desk.
  **Space Bugs** is an arcade shooter: Clawd against a formation of bugs, with a
  score, a best and a few tokens to catch. It steps aside the moment an agent needs
  you — the request shows in its place, and **Back to the break** picks up where you
  left off. Arrows and Space to play, P to pause, Esc to close. Island only.
  **Bug Hunt** is the second: bugs rise out of the grass and you have three shots
  to bring each one down, then the dog fetches it (or laughs when it gets away). Ten
  bugs a round, enough hits to go on, a perfect round for a bonus; Game A flies one
  at a time, Game B two. Aim with the pointer and click, or the arrows and Space. It
  steps aside for your agents exactly like Space Bugs.
  **Dirt Loop** is the third: AgentBar's own character on a motocross bike, hills, jumps
  and pits, against the clock. Up is gas, Down brakes, Left and Right shift its weight,
  which lifts the front wheel on the ground and turns the bike over in the air. A flip
  landed takes a second off, a fall costs two and goes back to the last flag at once.
  Six tracks with three stars each, and one that never ends.
- **Release notes where you'll look for them** — **Settings ▸ What's New** has the
  notes of the update on offer before it installs, and of every release that arrived
  since you last looked, marked **New**. After an update the menu offers
  **What's New in …** for two weeks; nothing opens by itself.
- **Linux too** — the [`agentbar` CLI](#linux-cli) is a full peer of the menu bar app:
  live status, pending approvals, `a`/`d` remote Allow/Deny, digit keys to answer
  questions, waybar module.
- **Nothing else** — no dock icon, no countdown timers, no sounds unless you ask
  for them, nothing that unfolds over your screen on its own. One process, tiny
  footprint.

### Things to try

| Do this | AgentBar does that |
|---|---|
| Give Claude Code, Codex or Copilot a task that runs a command | A **needs approval** card with the exact command (a mini-diff for an edit); **Allow** or **Deny** in one click, no terminal switch |
| **Try an approval** in the welcome window | A made-up request waits at the notch (or in the menu bar) — answer it the way you would a real one, before any agent is wired. Nothing runs |
| **Stop all** or **Rewind** on the welcome tour's *Try it* page | The stopped island and a project's rewind line, on made-up data, with their held buttons. Nothing stops and no file moves |
| Let an agent ask for `rm -rf build && curl … \| sh` | The card says what it reaches — `deletes`, `pipes into a shell`, `network` — in red and amber, with the agent's own one-line reason above it; **Allow** has to be held until it fills, so a stray click answers nothing |
| Switch on ⌥⌘J in **Settings ▸ Shortcuts** | An approval queue on the keyboard: Return allows, Delete denies, N denies with a note, ↑ ↓ pick another, Esc hands the keyboard back |
| Open the island while Claude Code or Codex works | **Over the shoulder:** the last tools it reached for and the last thing it said, live, with the tail of a command that failed, plus its subagents, what the session has cost and its last hour as a thin strip |
| Point at that strip | **What was it doing then:** the time, whether it worked or waited on you, and the steps it took around that minute |
| Set a budget in Settings ▸ Usage | A session that costs more turns its cost chip amber. It only flags; nothing is stopped |
| Come back after a coffee | The pill says what happened while you were away — "away · 1 waiting · 3 done" — once, for a minute and a half |
| Click **Deny with a note…** and type *"use pnpm here, not npm"* | The agent reads the note as the reason and changes course instead of trying the next thing |
| Push the pointer up to the notch | The island opens: every session, what it is doing, and the one that needs you on top |
| Click a session row | Jumps to the exact tab or pane — iTerm2, Terminal, WezTerm, tmux — or brings forward the app it runs in |
| Answer the same prompt the same way five times | The card offers to write it down as a rule; a new rule starts out **watching** and answers nothing until you let it |
| Type `git push --force origin main` into a rule's test field | Says on the spot whether that rule would have taken it, and which clause stopped it |
| Switch on ⌥⌘A / ⌥⌘D in **Settings ▸ Shortcuts** | Allows or denies the newest request from any app |
| **New Task…** in the menu (or ⌥⌘N, once switched on) | A project, an agent and one line of what you want; the agent opens in a terminal with the prompt given |
| Turn on **Hide the island when nothing is running** (or **…while you're away**) | The pill slips out of sight; push the pointer up to the notch to peek. Anything waiting on you keeps it up |
| **Settings ▸ Agents ▸ Show changes…** | Every write AgentBar made into an agent's settings, as a unified diff, with the copy it kept beside the file |
| Flip an agent's switch off in **Settings ▸ Agents** | Shows what it will take out of that agent's settings, then removes only AgentBar's own entries — and leaves them out from then on |
| `agentbar report --agent aider --name Aider --state tool --label Editing --pid $$` | Any tool you run joins the bar under its own name and mark — wrap it in a few lines, no Swift |
| **Your Day…** in the menu or the island's ⋯ | Your day, week or month with your agents on one card: who you were, agent time, the hours (a skyline for a week or a month), your top agent, what changed, your answers; copy it, post it, save it as a video, or print it as a receipt |
| Click the cup in the island's footer | **Keep Mac Awake** while your agents work: the Mac stays up while a session runs and sleeps five minutes after its last turn. Right-click or hold for 15 or 30 minutes, an hour, two, three, eight, a span you type, until a time, or until you say. The time left counts down beside the cup and at the top of its menu, where Add 15 Minutes and Add 1 Hour stretch a timed choice — and a timer that runs out while an agent still works holds on until it finishes. The keyboard goes dark while you're away (and the screen can lock, if you switch that on), it can sleep the Mac when the agents finish, and Settings ▸ Awake Triggers starts it by itself when an agent works, on the charger, with a display, while an app runs, or while an app asks the Mac to stay awake (an export, a download). With the lid closed it keeps going, and when it ends the Mac goes to sleep instead of staying up in your bag |
| Drag a screenshot or a file onto a session in the island | Its path lands in that agent's prompt — pasted into the right tab, never with Return |
| Let a quota window run hot | The meter says when it runs out at this pace — "out ~15:40" — when that is before it resets |
| Right-click a session in the island | **Continue in** another agent: the launcher opens in the same project with a prompt that says where the work got to — Return is still yours |
| Right-click a session ▸ **Effort**, **Model** or **Compact Conversation** | Change how hard a running agent thinks, switch its model, or compact its conversation, in that session only; your defaults stay. For Claude Code with AgentBar's mod, Codex and OpenCode 2, with **Settings ▸ iPhone App ▸ Prompts and tasks from the iPhone** on |
| Right-click a working session ▸ **Stop This Session** | Just that one stops, after the command it is on. The others go on, and it carries on when you write to it. Claude Code, Codex, Gemini and Copilot |
| Click a file in **Session Details…** | Its changed lines unfold under it |
| Fail a test, then fix it | Clawd sweats through the failures and celebrates the comeback — once, a hop and a little confetti |
| Let a session wait on you while you're in another window | Clawd looks toward the terminal that needs you |
| The island's ⋯ ▸ Extras ▸ **Office…** | Every session at its desk; the one waiting on you raises a hand. Click a desk to go there |
| Right-click a Claude Code session ▸ **Replay Last Turn…** | The turn plays back as a little level — errors are pits, waits are gates — and saves as a GIF or video, 16:9 or 9:16 |
| ⌘↩ in the launcher, or right-click a session ▸ **What Comes Next…** | **Line up tasks.** Agents take them one after another: next in line, at a time tonight, or when the limit refills. One at a time in a folder, each started once, and the line stops and says why when one fails or waits on you. Claude Code with AgentBar's mod and any agent in the background can go on in the same conversation; the others start each task as a new one. **Tasks** in the menu shows them all |
| **Search Old Conversations…** in the menu or the island's ⋯, or ⌘F in the launcher | One field over everything you and your agents said on this Mac, in any project: which project, which agent, when, and the line. Click one to read it there. Accents and capitals do not matter, and likely secrets are covered |
| A session whose branch has a pull request | A quiet **PR #123** on its row, with draft, open, merged, closed or checks failing on its page. A click opens it. Off until you switch on **Settings ▸ General ▸ Show each branch's pull request**; needs GitHub's `gh`, signed in |
| **Your Day ▸ Share ▸ Save Receipt…** | The day, week or month as a till slip: tool calls, what you approved and denied, what auto mode stopped, the riskiest stopped command, and the estimated spend if you include it |
| Let Claude Code and Codex edit the same file | **Collision Radar:** both rows say "also editing auth.ts" — a click brings the other session forward |
| **Your Day ▸ Year** (or `open agentbar://year`) | **AgentBar Wrapped 2026** plays in the window, with the Agent Arena; Share saves it as a 9:16 video |
| `agentbar statusline --install` | A line under Claude Code's prompt naming the *other* sessions that wait on you |
| `open agentbar://focus` from Shortcuts or Raycast | Jumps to the session waiting on you — and no link can approve or deny anything |

**What it covers.** Agents: Claude Code and Claude Cowork, Codex, Cursor CLI, Gemini
CLI, GitHub Copilot, Google Antigravity, Qwen Code and OpenCode — plus Cursor cloud
agents, Devin and Codex cloud tasks, and sessions on your own machines over ssh.
Terminals: any — the exact tab in iTerm2, Terminal, WezTerm and tmux, best effort in
kitty, Ghostty and VS Code, Cursor or Zed, and anything else (Warp included) comes
forward as the app the agent runs in. Sessions: as many at once as you run, the one
that needs you first. Approvals: a per-repo history of what you decided, and rules
you wrote, every firing on record. Surfaces: the menu bar, a Dynamic Island under
the notch, or both, pinned to the display you pick. Elsewhere: the
[`agentbar` CLI](#linux-cli) on Linux, and
[AgentBar for Windows](https://github.com/michalstrnadel/AgentBar-Windows), a native
system-tray counterpart on the same `~/.agentbar` hook protocol.

## A tour, and what's new

<p align="center">
  <img src="docs/assets/agentbar-tour.gif?v=2026-10-16" width="640" alt="AgentBar tour: the island under the notch opens on a Claude permission request for git push origin main with Codex and Copilot sessions listed below, one click on Allow; then the welcome window's Menu bar / Dynamic Island / Both choice, then a walk through Settings">
</p>

### Rewind, stop and usage in detail

**Rewind.** Before every turn and before every risky shell command (`rm`, `sed -i`,
`git reset`…), AgentBar snapshots the project (a git checkout) into its own shadow
repository — never your `.git`. Something went wrong? Pick a point and hold the
button: the files come back, and what can't come back (a push, a request) is named.
`agentbar rewind` does the same from a terminal.

**Stop.** One button in the island's corner, or `agentbar stop`: every agent's next
tool call is refused in its own harness's words, and running shell commands freeze
where they are. Hold to resume. **Tripwires** (off until you switch them on) pull
the same brake by themselves: a command looping, spend per hour over a limit, or a
decoy secret being read. A repo's `.agentbar/policy.yml` can refuse paths and
commands; it can never approve one.

**Usage, with pace.** Every quota meter carries a tick where an even pace would
put you, says when you will run out at this rate, and who spent the window.

<img src="docs/assets/usage-pace.png" width="70%" alt="Usage block: Claude 5h 84% with a pace tick, 24% ahead of pace, runs out ~19:21; this 5h: parser 52%, api-gateway 21%">

### New in 1.75: a face of its own

<p align="center">
  <img src="docs/assets/conductor.png" width="62%" alt="The open island under the notch with the character's two lime eyes in a slim band over the rows, looking at a Codex row that needs approval, above a Claude row working and a Copilot row idle">
  <img src="docs/assets/character-faces.png" width="34%" alt="Twenty faces of the character in white and lime: idle, attentive, a short exclamation mark for a request, a nod for a finished turn, a squint for a failed one, startled at a tripwire, flat lines for Stop all, a look back for a rewind, tired lids near a usage limit, proud for Your Day, sleepy, asleep">
</p>

- **When nothing runs, AgentBar's own character keeps watch.** It sits in the menu bar
  item and the resting island, blinks, follows the pointer, and gets sleepy after a
  long quiet. Pick white, lime or your system accent in Settings ▸ General.
  Now and then something earns a short scene: stars for eyes when a long run lands
  clean, `>_` when you start a task from the launcher, once round itself when a usage
  limit is back, a peek from above after a tripwire. A request ends any of them at once.
- **Open the island and it conducts.** A slim band over the rows holds its eyes. They
  point at the request waiting on you, else at the row under the pointer, and its face
  reacts to what just happened: a nod when a turn ends, a squint when one fails, a
  short "!" for a new request, flat lines for Stop all. It is a picture only: clicking
  it does nothing.
- **The island on a screen edge** shows the same eyes in its resting dot, at the dot's
  size.

### New in 1.72

- **Session Details…** — right-click a session for what it changed file by file,
  its rewind points, the commands it ran (pushes and unprotected risky commands
  marked), the stops and trips that hit it, its approvals and its cost.
- **While You Were Away…** — since you left, overnight or the last 24 hours: what
  finished, failed or waits on you, what your rules answered, what tripped, what it
  cost. It begins with at most three sentences, and the iPhone app opens with the same ones.
  `agentbar away` prints the numbers.
- **Going in circles** — when an agent fails the same test again and again, or repeats the same
  few steps, its row says so ("Same test failed 6 times"), on the Mac and the iPhone, with
  **Stop** beside it. Waiting for CI, long builds and subagents do not count
  ([what does](docs/stuck-agents.md)). Claude Code and Codex. A notification while you are away
  is a switch in Settings ▸ Notifications.
- **Protection** (Settings, and `agentbar doctor --protection`) — for each agent,
  what a stop, rewind, tripwires and decoy secrets cover, and where a call still
  gets through, with the fix. If something removes AgentBar's hooks, it says so and
  seals it in the record.
- **Move to Its Own Worktree…** — when two agents collide on one checkout, one click
  gives the session you picked its own worktree and branch and opens the launcher
  there. Nothing in your checkout changes.
- **Jump to any session** from the launcher, and the **dev servers** your agents
  started (`localhost:5173`) on their rows.
- **`agentbar mcp`** — a read-only MCP server, so an agent or Raycast's AI can ask
  what your agents are doing; plus a **Raycast extension** in `integrations/raycast`.
- **Gemini CLI, Cursor and Antigravity quotas** beside Claude and Codex, each behind
  its own switch, off by default.

### New for the end of 2026

<table>
<tr>
<td width="50%" valign="top">

**Collision Radar.** Claude Code in one terminal, Codex in another, both editing
`auth.ts` — whichever writes last wins. AgentBar sees every agent at once, so it
says so on both rows. A click brings the other session forward; nothing is paused.

<img src="docs/assets/collision-radar.gif" width="100%" alt="The island with Claude and Codex in the same checkout: a quiet 'same working tree' line under each row turns into 'also editing auth.ts' with an amber marker when both touch one file">

</td>
<td width="50%" valign="top">

**AgentBar Wrapped 2026.** Your year with agents: hours, approvals, the longest
hands-off run, the night shift, who you were — and an **Agent Arena** of Claude,
Codex, Gemini and Copilot side by side on your own Mac. Saves as a 9:16 video.

<img src="docs/assets/wrapped-2026.gif" width="48%" alt="AgentBar Wrapped 2026 slides on plain paper"> <img src="docs/assets/arena.png" width="48%" alt="Agent Arena: Claude, Codex, Gemini and Copilot side by side">

</td>
</tr>
<tr>
<td width="50%" valign="top">

**`agentbar statusline`.** One line under Claude Code's prompt: which *other*
sessions wait on you, how many work, what's left of your quota.
`agentbar statusline --install` and it's there.

<img src="docs/assets/statusline.png" width="100%" alt="Claude Code's prompt with AgentBar's status line: Codex waits 2m, Gemini asks, 2 working, 5h 38% left">

</td>
<td width="50%" valign="top">

**Replay, shareable.** Any Claude Code turn plays back as a little level — errors
are pits, waits are gates — and saves as a GIF or video, 16:9 or 9:16.

<img src="docs/assets/replay.gif" width="100%" alt="A Replay of one Claude Code turn as a level on paper">

</td>
</tr>
</table>

Every decision is on record, too: the **sealed decision record** links and seals
each approval so `agentbar ledger verify` can tell whether anyone edited it since.

**Why.** More and more of the time, nobody is watching the agent: the prompts are off,
or you are in another tab, or asleep. Then what matters is being able to stop every
agent at once, to see what each one did, and to take it back — for every agent you
run, not only the one whose vendor built an undo. AgentBar sits under whatever runs
your agents and does that. When they do stop to ask, the question no longer waits in
whichever terminal tab they happen to be in: every agent, every session asks in the
menu bar or under the notch, and you answer in a click. Nothing is answered behind your back: only you
do, or a rule you wrote yourself, and every answer is written down.

In short: **stop, rewind and approvals for Claude Code, Codex, Copilot, Cursor and
Gemini CLI on macOS**, in one native menu bar app, free and open source —
with a CLI for Linux.

## Your Day

<p align="center">
  <img src="docs/assets/your-day.gif?v=2026-10-07d" width="300" alt="AgentBar's Your Day card building itself on plain paper: the date, 9h 1m of agent time counting up across 9 sessions, 'The Orchestrator. 3 agents working at once at 9:24.', the day's hours as bars in each agent's colour with the peak marked by a thin line, a row of dots for your prompts and answers under them, and a list: top agent Claude, changed +3,160 −968, your answers 25, your prompts 27">
  &nbsp;
  <img src="docs/assets/your-day.png?v=2026-10-07d" width="300" alt="The same card for a week: 28h 12m of agent time across 21 sessions, seven days as bars with the best day, Wednesday, marked, a dot per day for you, and the list: top agent, changed, your answers, your prompts">
</p>

**Your Day…** — in the menu bar's menu and the island's ⋯ — puts your day with
your agents on one card, the way a year-in-music recap does, built to be read in a
glance and made to be shared. **Week** and **Month** switch it to the last seven or
thirty days.

- **Agent time** first, as the one big number — the time agents were actually
  *working*, not how long their windows were open — and **who you were today** under it
  as a sentence — The Orchestrator, The Night-Shift Conductor, The Marathoner, The
  Delegator, Hands-Off, The Comeback Kid, The Night Owl, The Quick Draw… — with the
  number that earned it.
- **The day as bars**, hour by hour, in the colour of the agent that had each
  hour, with **your peak** — the most agents at once — marked by a thin line, and
  **you** underneath: a dot for every hour you typed prompts or answered requests,
  bigger the more you did. A week marks its best day instead.
- Then a plain list: **your top agent** and its share, **what changed in your
  repos**, **your answers** (how many your rules gave, how long the agents waited
  on you), **your prompts**, **the longest run**, **the busiest hour** and **where
  the work went**. Flat paper and ink — the agents' colours
  appear on their bars and nowhere else.
- **What it cost**, for the day, week, month or year: an estimate at API list prices, not
  what a plan bills. The same figure as on the Usage Report and on the iPhone.
- **Honest numbers, as everywhere in AgentBar**: working time comes from Claude
  Code's own transcript (every prompt and every step is stamped; a silence of more
  than five minutes inside a turn is waiting, not work) or, for other agents, from
  the stretches AgentBar saw them in thinking or tool. A session with neither is
  counted but gets no time. A figure measured on some sessions says so ("9 of 21
  sessions"), and a fact with nothing behind it gets no row rather than a zero. Lines are *what changed in the repo* while the agents ran,
  not a claim about who wrote them.
- **Share it**: **Copy** (⌘C) puts the card on the clipboard; **Share** saves it
  as a story (1080 × 1920) or square PNG, saves it building itself as a 6-second MP4
  or a looping GIF, or hands it to the share sheet. **Project names stay out of
  everything you export** unless you tick **Include Project Names** in that menu, and the
  cost unless you tick **Include Estimated Spend**.
- It never opens by itself. It builds once when it opens, then holds still — a click
  or Space builds it again, Esc closes — and Reduce Motion shows it finished.
- **A week or a month is a skyline**: a column a day, as tall as that day's agent
  time and stacked in the agents' colours, with your prompts as dots on the roofs.
- **Trust Receipt**: **Save Receipt…** or **Copy Receipt** in the Share menu prints
  the same recap as a till slip — tool calls by name, what you approved and denied,
  what your rules answered and auto mode stopped, the riskiest command that was
  stopped (read off the ledger's first 60 characters, so its reach is a lower
  bound), the estimated spend if you include it, and the decision record's
  chain head with whether it still verifies.
- **Crossed paths**: when two sessions edit the same file within ten minutes, Your
  Day says so ("Codex and Claude both edited auth.swift, 4 min apart"), and while
  both are live each row carries an amber chip — "also edited by Codex · 3m". Only
  a chip; nothing opens or stops.
- **Replay**: **Replay the Longest Run…** in the Share menu, or **Replay Last Turn…**
  on a Claude Code session's right-click menu, plays a turn back as a small level in
  the same window — a station per step, a pit Clawd hops for each error, a gate
  where it waited on you, a flag at the end — with play, scrub and the same Share
  menu (image, video, GIF). What the agent said stays out of an export unless you
  include it.
- **New on the card**: the high score (most agents at once) and the longest
  hands-off stretch.
- `agentbar://day`, `agentbar://week` and `agentbar://month` open it from Shortcuts
  or Raycast.

### AgentBar Wrapped

**Your Day ▸ Year** (or `agentbar://year`) is your year with agents as a short run
of slides on the same paper: agent hours, the approvals you gave and how long
agents waited on you, the longest stretch they ran without you, the night shift,
which agents did what, your top projects and who you were this year. It plays once
in the window and saves as a 9:16 video and GIF, or as one card. History keeps a
month of detail, so AgentBar also keeps one line of totals per day
(`~/.agentbar/days.jsonl`: counts and project names, no prompts or commands), and
the card says where that record begins.

**Agent Arena** puts your agents side by side on this Mac — median turn, how often
a turn waited on you, errors, cost per working hour where it is known. Agents with
fewer than ten turns are listed, not ranked. It is a comparison, not a verdict.

## Collision Radar

Run agents side by side and sooner or later two of them edit the same file. Each
row involved gets a line — "also editing auth.ts: Codex · webshop" — on the island
and in the menu, and a quieter one when two sessions share a checkout instead of
working in worktrees of their own (separate worktrees never count). Codex's edits
come from its own rollout, so no hook changed. A click brings the other session's
terminal forward; nothing is paused or answered. Settings ▸ General switches it
off; a banner for a collision that began while you were away is opt-in under
Notifications.

## Keep Mac Awake

<p align="center">
  <img src="docs/assets/keep-awake.gif?v=2026-10-12" width="640" alt="Settings ▸ Awake Triggers: the pointer switches on 'While an app asks the Mac to stay awake — an export, a download, caffeinate in a terminal', next to 'When an agent starts working', 'While plugged in' and 'While an external display is connected'. Then Settings ▸ Keep Awake, where 'Stay awake with the lid closed' is off and the note under it reads 'Turned off by another app or pmset, which turned sleep back on. Switch it on again to resume.'">
</p>

The cup in the island's footer keeps the Mac up **while your agents work** and
lets it sleep five minutes after their last turn. One click starts it, and a
right-click or hold picks 15 or 30 minutes, an hour, two, three, eight, **Other…**
(hours and minutes you type, remembered for the next click), until a time, or until
you turn it off. A countdown offers **Add 15 Minutes** and **Add 1 Hour**. No second keep-awake app to keep, and this one knows when
the agents are done.

- **Starts by itself, if you set it up.** In Settings ▸ Awake Triggers you can
  start it when an agent starts working, while the Mac is plugged in, while an
  external display is connected, while the CPU stays busy, while an app you picked runs, or **while an app
  asks the Mac to stay awake**: an editor exporting, a browser downloading,
  `caffeinate` in a terminal. The menu names the app holding it. System services
  and an agent's own `caffeinate` don't count. Every trigger is off until you
  switch it on, and turning the cup off snoozes a trigger until its condition
  goes away.
- **With the lid closed.** Off unless you switch it on, and it asks for your
  password each time. When it ends (the agents finish, the battery runs low, the
  Mac gets hot, a countdown runs out, AgentBar quits), sleep comes back on. On
  battery it ends at the floor you set rather than pausing, so a closed Mac in a bag
  sleeps instead of waiting for a charger. If the
  lid is shut by then, **the Mac goes to sleep instead of staying up in your
  bag**, unless it is running closed on an external display. If another app or
  `pmset` turns sleep back on underneath it, the menu and Settings say so, and
  one click starts it again.
- **Doesn't cut off working agents.** A timer that runs out while an agent works
  holds on until it finishes, and five minutes after: "Awake past 18:00 · 2 agents
  still working". A request nobody answers holds it for half an hour at most. Switch
  it off in Settings ▸ Keep Awake. When a timed mode ends it can also lock the
  screen, or sleep once the agents are done; and, if you switch it on in Settings ▸
  Notifications, a banner five minutes before the end offers **Add 1 Hour** or
  **Let It Sleep** — only while an agent still works.
- **Sleeps when the agents are done**, if you switch that on: once they finish
  and you've been away five minutes. It waits while another app asks the Mac to
  stay awake, so it never cuts an export or a download short.
- **Pauses by itself**: on battery below the level you set, in Low Power Mode,
  or while another user is signed in. While you're away the keyboard's light goes
  dark, and the screen can lock if you switch that on.

<p align="center">
  <img src="docs/assets/keep-awake-triggers.png?v=2026-10-12" width="560" alt="Settings ▸ Awake Triggers. Start by itself: When an agent starts working (on), While plugged in, While an external display is connected, While an app asks the Mac to stay awake (on), While these apps run with Add App…. Pause or stop by itself: Pause on battery below 20% (on), Pause in Low Power Mode (on), Sleep when the agents are done — once they finish, you've been away five minutes and no app asks to stay awake.">
</p>

## Take a break

Three small games live in the island, under ⋯ ▸ **Extras**. They
open only when you ask, pause the moment you click elsewhere, and step aside the
instant an agent needs you.

Next to them is **the Office**: every session at its own desk in a little pixel
room — who is working, who is done and asleep, subagents as small crabs beside
their desk, and a **raised hand** on the one waiting for you. Click a desk to jump
to that terminal; click a raised hand and the office closes onto its request. It
answers nothing, and since the hand is the signal, it stays open when one of its
desks starts waiting.

<p align="center">
  <img src="docs/assets/space-bugs.gif?v=2026-10-06" width="360" alt="Space Bugs in the island: Clawd's ship at the bottom firing up at a swaying formation of blue, yellow and purple bugs, with the score, best, wave, ships and tokens in a column on the right">
  <img src="docs/assets/bug-hunt.gif?v=2026-10-06" width="360" alt="Bug Hunt: a beagle walks in and jumps into the grass, bugs fly across a blue sky, a crosshair shoots them down, and the beagle pops up from the grass holding the catch; the round, shells, hit bar and score run along the bottom">
</p>

## Clawd's scenes

Clawd shows what Claude is doing, and what it's waiting for. There are **fifteen
scenes**, each chosen from what the session reports and none of them made up. Each plays to the end of its
loop before the next starts, so he doesn't flicker when Claude moves between thinking
and tools.

<p align="center">
  <img src="docs/assets/clawd-scenes.gif?v=2026-10-29" width="760" alt="Fifteen island pills, each with Clawd doing something different: thinking with dots above his head, reading a book, sweeping a magnifier, typing on a laptop, hammering on an anvil, holding a test tube, sweating with drops beside his head, sending waves from an antenna, walking beside a little Clawd, squashing a box shut, walking, a raised hand with an amber exclamation mark, a raised hand with a blue question mark, asleep with a z drifting up, and sad with a tear">
</p>

| Claude is… | Clawd… |
|---|---|
| starting a turn, or quiet for 6 s | faces you and thinks, dots filling in above his head |
| reading (`Read`) | turns the pages of a book |
| searching (`Grep`, `Glob`) | sweeps a magnifier |
| editing (`Edit`, `Write`) | types on a laptop |
| running a command (`Bash`) | hammers on an anvil |
| running tests (a command with `test`, `tests` or `pytest` in it) | holds up a test tube, a bubble rising |
| failing three tool calls in a row | sweats |
| on the web (`WebFetch`, `WebSearch`) | sends waves from an antenna |
| delegating to a subagent | works beside a little Clawd |
| compacting its context | squashes a box shut |
| using any other tool | walks |
| waiting for your approval | raises a hand, with an amber **!** |
| asking you a question | raises a hand, with a blue **?** |
| quiet for 10 minutes | falls asleep, z's drifting up |
| ending a turn in an error, or losing a subagent | is sad for a moment, a tear on his cheek |

They are drawn as text art in the source and rendered at runtime, in both colour
modes. At rest the menu bar never moves, so there Clawd sleeps as a still picture;
only the island, with the mascot's personality on, lets him breathe.

**He's alive, too.** While a session waits on you he looks toward the terminal
window it lives in. He walks faster when an agent is busy and stops to think when
it stalls (the menu bar keeps that pace too — it is information, not ornament). A
small backpack on the pill fills as the context nears compaction. And one thing
earns a celebration: tests going from red to green, or a pull request opened — a
hop and a little confetti in the island, once, never on an ordinary finish, never
with Reduce Motion on. [How they were made, and how to add one →](docs/clawd-scenes.md)

## Requirements

- macOS 12+ (Apple Silicon or Intel) for the menu bar app — or Linux via the
  [`agentbar` CLI](#linux-cli)
- Node.js (for the hook scripts; found via Homebrew paths or your login shell)
- Xcode Command Line Tools to build the macOS app from source

## More ways to install

**Homebrew** — the recommended way:

```bash
brew install --cask michalstrnadel/tap/agentbar
```

**One-liner** — downloads the latest release (or builds from source when none exists):

```bash
curl -fsSL https://raw.githubusercontent.com/michalstrnadel/AgentBar/main/Scripts/install.sh | bash
```

**Via your AI agent** — paste into Claude Code (or any coding agent):

> Install AgentBar: run
> `curl -fsSL https://raw.githubusercontent.com/michalstrnadel/AgentBar/main/Scripts/install.sh | bash`

**From source:**

```bash
git clone https://github.com/michalstrnadel/AgentBar.git && cd AgentBar
./Scripts/build.sh          # add --native if the x86_64 half fails to link
open "build/AgentBar.app"
```

`./Scripts/build.sh` produces a universal binary, which needs a full Xcode: recent
Command Line Tools ship the Swift compatibility libraries for arm64 only, so the
x86_64 half won't link without one. `--native` builds for your Mac alone, which is
all you need to run it yourself.

First launch installs hooks automatically for every supported tool you have —
see the [agent table](#agent-support). New agent sessions appear in the bar from then on;
ones already open started before the hooks and stay out of it until you start another.

**What you'll see the first time:** nothing from Gatekeeper. Releases are signed
with AgentBar's Apple Developer ID and notarized by Apple (from 1.66.0), so the
disk image, the zip, Homebrew and the one-liner all open the app without a warning.
If your projects live in Documents, Desktop or Downloads, macOS asks once whether
AgentBar may read them; that is for the git branch and changes shown on each row,
and nothing leaves your Mac.

**Updating:** the app checks GitHub Releases every few hours (and when the Mac wakes) and updates itself automatically —
it downloads the new version, checks its signature against the running app's own
certificate, and relaunches as it the next time nothing is waiting on you and you have
been away for five minutes (or at the next launch). **Settings ▸ General ▸ Install
updates automatically** turns that off; the menu then offers the update instead, and
**Check for Updates…** works any time. Homebrew users can keep using
`brew upgrade --cask agentbar` — both paths install the same bundle. Either way, what
changed is in **Settings ▸ What's New**, from the changelog the new version carries.

> **What install touches:** hook scripts are copied to `~/.agentbar/hooks/`, hook
> entries are merged into your Claude `settings.json` (`~/.claude` **and** a custom
> `CLAUDE_CONFIG_DIR`, both; existing hooks are preserved), and **`~/.codex/config.toml`
> gets a `notify` line if it has none, plus a hooks block between
> `# >>> agentbar >>>` and `# <<< agentbar <<<`** — everything outside those two
> lines is left byte for byte, and **Codex asks you once** before it runs any of
> it, so writing them decides nothing on your behalf. Then — only for tools you
> already have — hook entries are merged into `~/.cursor/hooks.json`,
> `~/.gemini/settings.json`, `~/.gemini/antigravity{,-cli}/hooks.json` and
> `~/.qwen/settings.json`, and the OpenCode plugin is copied to
> `~/.config/opencode/plugins/agentbar.js`. A config that exists but isn't valid
> JSON is never touched. The Claude SessionStart hook also auto-launches AgentBar
> in the background when a session begins. Hooks are snapshotted per session —
> start a new agent session after installing.

## Linux (CLI)

The protocol is just files (`~/.agentbar`, see [docs/protocol.md](docs/protocol.md))
and the hooks are plain Node — so on Linux, the `agentbar` CLI is the frontend:

```bash
git clone https://github.com/michalstrnadel/AgentBar.git && cd AgentBar
./Scripts/cli/agentbar install-hooks   # wires Claude/Codex/Cursor/Antigravity/Gemini/Qwen/Copilot/OpenCode hooks
sudo ln -s "$PWD/Scripts/cli/agentbar" /usr/local/bin/agentbar   # optional

agentbar                 # session list (same rows as the macOS menu)
agentbar watch           # live view; a = allow, d = deny, 1-9 = answer a question, q = quit
agentbar requests        # pending approvals & questions with the mini-diff / options
agentbar approve --always
agentbar answer Blue     # answer a pending question by option label (or number)
agentbar history         # what finished today (--days N, --json)
agentbar usage           # what's left of each provider's quota
agentbar approvals       # the prompts you keep answering (--days N, --json)
agentbar rules           # the rules you wrote and what each has done (--json)
agentbar forget          # empty the decision ledger
agentbar ledger verify   # has the ledger been edited? exit 0 intact, 1 broken, 2 partly unproven
agentbar statusline --install   # a line under Claude Code's prompt: who else waits on you
agentbar doctor          # why an agent isn't showing up; --json for a bug report
```

**Claude Code status line.** `agentbar statusline --install` puts one line under
Claude Code's prompt saying which *other* sessions wait on you, how many are
working, and what is left of your quota. It never lists the session it is drawn
in and reads without writing. Already have a status line? `--compose` keeps yours
and adds AgentBar's after it; `--force` replaces it; `--uninstall` puts back what
was there. Details: [docs/statusline.md](docs/statusline.md).

`agentbar doctor` is the thing to run when an agent simply never appears. It
re-derives the whole installation from disk — is `node` where the configs say it
is, are the hooks wired, is `~/.agentbar` writable, when did each agent last
report — and answers in the words of the fix. Every check id is listed in
[`docs/diagnostics.md`](docs/diagnostics.md).

Remote Allow/Deny works exactly like on macOS: while `agentbar watch` (or a
`waybar` poll) is running, a Claude Code or Copilot CLI permission prompt appears in the CLI and
your `a`/`d` answers it — and when Claude asks a multiple-choice question, its
options render right in the list and a digit key (or `agentbar answer`) picks one.
With no watcher running, hooks stay silent and the normal terminal prompt appears.

**Rules are listed here, not applied here.** `agentbar rules` reads the same
`~/.agentbar/rules.json` the app does and says what is in it, but only the macOS app
answers from a rule. The check that makes an approving rule safe — the live command,
not its shape — is one table in one language, and a second copy of it in the CLI
would be a second thing to keep byte-identical in the one place where drifting apart
means approving something nobody meant to. The command says so in its own output.

Waybar module:

```jsonc
"custom/agentbar": {
  "exec": "agentbar waybar", "return-type": "json", "interval": 15
}
```

The module's `class` (and `alt`) is one of `permission`, `question`, `working`,
`idle` or `empty`, in that priority order — style them in your waybar CSS; the
text is `✋ n` / `❓ n` / `● n` / the session count.

**Updating:** the CLI has no release channel of its own — `git pull` in the
checkout is the update, and re-run `install-hooks` afterwards so the copies in
`~/.agentbar/hooks/` are refreshed. (On macOS the app does that for you on every
launch; on Linux the CLI *is* AgentBar, so nothing does it behind your back.)

`install-hooks` writes an absolute path to the `node` that will run the hooks,
because a GUI-launched agent's `PATH` can't be relied on. It picks a *stable*
path — `/usr/bin/node`, `/usr/local/bin/node`, `/opt/homebrew/bin/node` or
`~/.local/bin/node` — whenever one of those is the same binary as the `node`
running the CLI, rather than the version-pinned path a version manager resolves
to. A hook config outlives the next `node` upgrade; if it named
`…/node/v20.11.0/bin/node`, every hook would silently stop firing the day you
upgrade. On a version manager with no stable alias it falls back to the running
interpreter, so re-run `install-hooks` after a major `node` change.

The CLI works on macOS too (same protocol, handy over SSH). A native tray app
(StatusNotifierItem) may come later if there's demand.

## Uninstall

To take **one** agent out and keep the rest, don't edit its settings by hand: flip its
switch in **Settings ▸ Agents**, or run `agentbar unwire <id>` (e.g.
`agentbar unwire cursor`). Either one removes exactly AgentBar's entries — keeping a
copy of the file beside it first — and remembers the choice, so the next launch or
`install-hooks` doesn't wire it again. `agentbar wire <id>` undoes it.

To remove everything:

```bash
osascript -e 'quit app "AgentBar"'
rm -rf ~/.agentbar
# remove the AgentBar hook entries (they all reference ~/.agentbar/hooks/):
#   ~/.claude/settings.json (and your CLAUDE_CONFIG_DIR) — delete rules whose command contains "/.agentbar/hooks/"
#   ~/.codex/config.toml       — delete the notify line referencing "/.agentbar/hooks/",
#                                and the block from "# >>> agentbar >>>" to "# <<< agentbar <<<"
#                                (plus any [hooks.state] entry naming that file, which is
#                                 Codex's record of you having accepted them)
#   ~/.cursor/hooks.json       — delete entries whose command references "/.agentbar/hooks/cursor/"
#   ~/.gemini/settings.json    — delete hook groups whose command references "/.agentbar/hooks/gemini/"
#   ~/.gemini/antigravity/hooks.json and ~/.gemini/antigravity-cli/hooks.json
#                              — delete the top-level "agentbar" key
#   ~/.qwen/settings.json      — delete hook groups whose command references "/.agentbar/hooks/claude/"
#   only if you switched the Claude Code mod on: in each Claude settings.json, drop the
#   entry containing "/.agentbar/mods/" from env.CLAUDE_CODE_PLUGIN_DIRS
#   (or run `agentbar unwire claude-mod` before the rm above)
# Copilot and OpenCode are whole files AgentBar owns, so they just go:
rm -f ~/.copilot/hooks/agentbar.json
rm -f ~/.config/opencode/plugins/agentbar.js
./Scripts/cloud/install.sh uninstall   # only if you installed the cloud poller
# the copies AgentBar kept of each settings file before writing it (newest three each);
# copy one back over the original instead if you want that version, then delete the rest:
# (find rather than a glob: zsh refuses a pattern that matches nothing)
find ~/.claude ~/.codex ~/.cursor ~/.gemini ~/.gemini/antigravity ~/.gemini/antigravity-cli \
     ~/.qwen ~/.copilot/hooks ${CLAUDE_CONFIG_DIR:+"$CLAUDE_CONFIG_DIR"} \
     -maxdepth 1 -name '*.agentbar-bak-*' -delete 2>/dev/null
```

Wiping `~/.agentbar` takes `cloud.json` (and its API keys) with it; the poller's
launchd agent has to be booted out separately, which is what the `cloud/install.sh uninstall` line does.

## Agent support

| Agent | Live status | Open | Mascot | Notes |
|---|---|---|---|---|
| Claude Code (CLI + desktop) | full | yes | Clawd the crab | hooks: prompt, tool, permission, stop, lifecycle. Optional [mod](#claude-code-mods) (2.1.287+, **off by default**): what Claude Code ran without asking you, and its live context and quota |
| Claude Cowork (desktop) | working / approval / question / done — **older local mode only** | yes | Clawd the crab | watched, not hooked: Cowork gives each session a throwaway config dir, so there is nothing to install into. `CoworkWatcher` reads the audit log the app writes per session. **Newer desktop builds run Cowork inside a VM that writes no session files on the host — those sessions can't be shown until the app exposes something host-side** |
| Codex CLI | full hooks | yes | knot + braille dot-matrix | hooks auto-installed; **Codex asks once before it runs them** |
| Cursor CLI | working / done | yes | pointer | hooks in `~/.cursor/hooks.json` (auto-wired if Cursor is installed). No remote approval: its hooks can **refuse** a tool call but not approve one — see [what each agent will let somebody else decide](docs/permission-surfaces.md) |
| Gemini CLI | working / done | yes | spark | hooks in `~/.gemini/settings.json` (auto-wired if Gemini is installed). No remote approval, for the same reason as Cursor: `BeforeTool` takes `block`, `deny` or `ask`, and has no `allow` |
| GitHub Copilot CLI | working / done / failed / **approval** | yes | pixel head + dot-matrix | Claude-shaped hooks in `~/.copilot/hooks/agentbar.json` (auto-wired if Copilot is installed; needs CLI 1.0.67+ and a fresh session — it reads hook config only at startup). **Remote Allow/Deny** via its `permissionRequest` hook; no "Always", which its output contract has no room for |
| Qwen Code | working / done / failed | yes | Q ring | Claude-style hooks in `~/.qwen/settings.json` (auto-wired if Qwen is installed); remote approval waits until its decision contract is verified |
| OpenCode | working / approval / done / failed | yes | prompt chevron | plugin in `~/.config/opencode/plugins/` (auto-installed if OpenCode is installed), for OpenCode 2 and for 1.4 or later. It observes; in OpenCode 2 it also changes a session's effort or model or compacts it when you pick that |
| Google Antigravity | working / done | yes | pixel rainbow arch + dot-matrix | hooks in `~/.gemini/antigravity{,-cli}/hooks.json` (auto-wired); desktop 2.3.x only honors per-workspace `.agents/hooks.json`, and only `PostToolUse` fires — quiet sessions decay to done |
| Devin (cloud) | working / blocked / finished / suspended | yes | D letterform | no local process at all — rows come from the [cloud poller](Scripts/cloud/), clicking opens the exact thread in Devin Desktop (or the web) |
| Your own agent | idle / working / question / done / failed | yes | generic letter mark + its name | anything else: wrap it with `agentbar report --agent <id> --name <Name> --state …` or write the [file protocol](docs/protocol.md#bring-your-own-agent) directly. Ready-made, wired by hand: [Aider](Scripts/hooks/aider/) (a wrapper on its notification command), [goose](Scripts/hooks/goose/) (a hooks plugin), [Cline](Scripts/hooks/cline/) (its task hooks, extension and CLI), [Amp](Scripts/hooks/amp/) (a plugin). No approvals — a report has no hook waiting on the answer |

Hook readiness: Claude Code, Codex (`config.toml`), Cursor (`hooks.json`), Gemini
(`settings.json`), Antigravity (`hooks.json`), Qwen Code (`settings.json`),
Copilot CLI (`hooks/agentbar.json`), and OpenCode (plugin) hooks all install
automatically at launch (idempotently — every launch re-checks, nothing is
duplicated) for the tools you have. Copilot reads its hook config once at
startup, so a session already open won't report until you restart it.

Which of them you can actually answer *for* is a shorter list than which of them
report, and the difference is the vendor's, not AgentBar's:
[what each agent will let somebody else decide](docs/permission-surfaces.md)
records it per agent, measured, with the version each answer was measured against.

## Claude Code mods

Claude Code 2.1.287 and later loads **mods**: plugins whose code runs inside Claude
Code itself and sees every tool call — including the ones it settles without ever
showing you a prompt, because a rule in your settings or your permission mode already
said yes. AgentBar's hooks only hear about the prompts; the AgentBar mod hears about
the rest.

**What it does.** For each Claude Code session it writes one small file to
`~/.agentbar/mods.d/` ([format](docs/protocol.md#modsd--what-claude-code-decided-without-asking-and-what-it-measures)):
the calls Claude Code allowed or refused on its own — by which rule, by your mode, by a
hook, or by **auto mode instead of asking you** — and Claude Code's own figures for the
context window and the five-hour and weekly limits. A call another mod is holding for
you in its own pane (blast-radius does that for `rm -r`) shows up in AgentBar as a
session waiting on you, "Held before it runs: …", instead of looking busy. AgentBar turns each of those decisions into a line of your record
(**Settings ▸ Claude Code ▸ Answered without you**) and shows the quota without asking
Anthropic's servers.
Read-only tools (Read, Grep, Glob and the like) are left out: they change nothing.

**What it never does.** It answers nothing, holds nothing and changes nothing: every
hook passes Claude Code's own result through untouched. It writes only into
`~/.agentbar`, and sends nothing anywhere. The one thing it can draw — a line above
your prompt when *another* session is waiting on you — stays off until you switch
on **Settings ▸ Claude Code ▸ Show other agents waiting** (it writes
`~/.agentbar/mods/config.json`, which the mod reads).

**Turning it on.** **Settings ▸ Agents ▸ Claude Code mod**, or `agentbar wire claude-mod`
on Linux. Like every other switch it shows the change first: one entry in
`env.CLAUDE_CODE_PLUGIN_DIRS` of each Claude `settings.json`, beside any plugin
directories of your own, with the file kept as it was beside it. Start a new Claude
Code session afterwards — a mod loads at session start. Off again takes exactly that
entry back out (`agentbar unwire claude-mod`). On a Claude Code older than 2.1.287 the
switch stays disabled and says so.

**Plugins that can answer for you.** A mod is not the only thing that can settle a
prompt before AgentBar sees it: any plugin with a `PreToolUse` or `PermissionRequest`
hook can, and so can a mod hooked on `tool.call` or `tool.check`. **Settings ▸ Claude Code ▸
Claude Code plugins that can answer for you** lists every enabled plugin that could,
with a sentence on what it can do ("can hold or refuse Bash commands before they run"),
and names the rest that are loaded. Nothing there is a problem — it is so that a prompt
which never came is never a mystery. `agentbar doctor` prints the same list.

**More mods, no app needed.** [agentbar-mods](https://github.com/michalstrnadel/agentbar-mods)
is a separate marketplace of eight small Claude Code mods: fleet, wrapped,
collision-radar, awake, blast-radius, forecast, clawd and receipt. Each works on its own
inside Claude Code; with AgentBar's hooks installed they also see your Codex, Gemini,
Cursor and other sessions. Like the mod above, none of them answers anything.

```bash
claude plugin marketplace add michalstrnadel/agentbar-mods
claude plugin install fleet@agentbar-mods
```

## Cloud agents

Runs that live on a vendor's infrastructure — **Cursor cloud agents**, **Devin
sessions**, **Codex cloud tasks** — have no local pid, tty, or hook, but they are
sessions all the same. The optional [`Scripts/cloud/`](Scripts/cloud/) poller
mirrors them into the bar as protocol rows (`entrypoint: "cloud"` plus a `url`);
a row click opens the run where it actually lives: the `cursor://` run deep
link, the exact thread in Devin Desktop (via its ACP URL handler, with the web
thread as the handler's own fallback), or the task on chatgpt.com. Cloud rows
never grow approval affordances — there is no local hook an answer could reach.

```bash
./Scripts/cloud/install.sh    # launchd agent + a starter ~/.agentbar/cloud.json
```

Cursor and Devin poll their REST APIs with keys from their dashboards; Codex
rides the `codex` CLI's existing login. Vendors fail independently — one expired
key collapses that vendor to a single clickable "check API key" row and never
touches the others. Setup, config, and lifecycle rules: [Scripts/cloud/README.md](Scripts/cloud/README.md).

**Your own machines, too.** The same poller can read a devbox or a GPU server over
`ssh` (off until you list hosts in `cloud.json`): the host runs AgentBar's hooks via
the Linux CLI, and its sessions appear here as `gpu: my-repo`, a click opening
`ssh://gpu`. Read-only — a remote session waiting on permission says so and is
answered where it runs.

## Dynamic Island

<p align="center">
  <img src="docs/assets/edge-island.gif" width="520" alt="The island on the right edge of the screen: a small black bump with three colored dots; the pointer arrives and Clawd appears with a count, then a rail with a usage ring for Claude, Codex and Copilot; a card with what is left of Claude's limits slides down to Codex, and everything folds back into the dots">
  <br><sub><b>New in 1.69: the island on a screen edge</b> — drawn by the app's own code, with example numbers</sub>
</p>

Instead of (or alongside) the menu bar item, AgentBar can live as a pill just under
the notch:

- **At rest it's tiny** — the mark of whichever agent is working, plus one line of
  what it's doing, plus a count once two or more sessions are live. Nothing running,
  and it shrinks to the mark alone. It never grows on its own: even a pending
  approval stays a pill that says *approve?*.
- **Or out of sight until you want it** *(both off by default)* — **Settings ▸
  General ▸ Hide the island when nothing is running** lets the pill slip away and
  come back with the next session; **…while you're away** hides it after three
  minutes without keyboard or mouse, even with agents working, and the first touch
  brings it back. Push the pointer up to the notch and a hidden pill peeks out, which
  is also how Settings stays reachable in Island-only mode. Anything waiting on you
  keeps it up — a pending approval, question or plan — and it still never opens by
  itself.
- **Or on a screen edge** — **Appearance… ▸ Island sits** puts it halfway down the
  right or left edge instead, or in several places at once, on any Mac with or
  without a notch. At rest it is a black bump with a dot per agent at work, in that
  agent's color (red for one that failed). Bring the pointer to it for the mascot and
  the session count; rest there and a rail opens with a ring per agent: how much of
  its limit is used, or just what it is doing when the provider publishes no limit.
  Point at a ring for its card, pin the card to keep it out, click the ring for the
  whole panel. Something waiting on you raises Clawd's hand there and opens nothing;
  go to it and the approval card is the first thing out.
- **Push the pointer up to the notch and it opens** — whatever needs you leads as
  a boxed hero row: what you asked for ("You: fix the auth bug in middleware"), a
  coloured status line, and chips naming the agent, model, the terminal (or app)
  it lives in and how long it's been at it. The other sessions follow as quiet
  one-liners named by their task. Click a row to jump to that session. The
  collapsed pill itself is click-through and never opens by accident: tab strips
  and toolbars living at the top of a maximized window stay fully usable under it.
- **Answer right there** — a waiting approval is a proper *Permission Request*
  card: the tool and its target, the mini-diff with **+3 −1** counts, **Allow** /
  **Deny** in front and *Always allow* / *Answer in terminal* quiet beside them.
  Your answer flashes back in the pill — **✓ Allowed** — as the panel folds away.
  An **AskUserQuestion** shows the actual options as tappable cards; several
  questions become a wizard, one at a time, with a **2/4** mark and **‹ Back**.
  An **ExitPlanMode** shows the whole plan as formatted Markdown with
  **Keep planning** / **Approve plan**. A failed turn says *failed* in red and
  stays silent — no green tick, no chime.
- **The day along the bottom** *(off by default)* — **Appearance… ▸ Today, along the
  bottom** has two switches you can take separately. **The day's total** is one line:
  *"12 sessions · 3h 40m · 4.1M tokens"*. **A bar per session** draws today's finished
  sessions oldest-first, wider the longer each worked, in the agent's colour, red for
  what failed and half-lit for one nobody could time — point at a bar for its project,
  working time, tokens and what changed in its repo. Both are off until you ask, because
  the strip costs height and a day spent in a single agent draws one long bar that
  does not earn it.
- **A mascot with a little life in it** *(on for a new install)* — on the island only,
  never in the menu bar. At rest, Clawd's eyes follow the pointer as it comes near and blink now and then;
  click a mark in the open panel and it squishes (three quick clicks make it dizzy)
  — the mark is for poking, the rest of the row still jumps to the session. A long
  task finishing gets a short sparkle in the pill: only after a minute and a half of
  work, at most once per session every fifteen minutes, so a conversation of quick
  turns never sets it off. No sounds of its own. It starts on for a new
  install and stays off for one that had AgentBar before, where a click on the mark
  used to jump to the session; **Settings ▸ General ▸ Let the mascot react** is the
  switch either way, and Reduce Motion keeps it off whatever the switch says.
- **It scrolls when it must** — the panel is sized to its content, and past the
  screen limit the rows scroll while the day's strip, the **⋯** menu and the quota
  line stay pinned along the bottom.
- **No notch, or an external display?** Same panel, centred at the top of whichever
  screen your pointer is on. It stays put over fullscreen windows — that is where
  the agents are actually running — and it never takes focus, so you can keep
  typing in your editor with the panel open. The pill is 30pt tall and only opens
  when you point at it.
- **Or pin it to one display.** Following the pointer is right for a laptop and
  wrong for a fixed desk, where a status surface that moves is one you have to
  look for. **Island on:** in the welcome window draws every connected display —
  a laptop for the built-in one, notch included — and one click pins the island
  there for good. A pinned display that gets unplugged falls back to the pointer
  and re-pins itself when it returns, so AgentBar never goes missing.

In Island-only mode the menu bar item is hidden, so the panel's **⋯** button carries
everything the menu bar's own menu ends with — Icon Color, Sounds, Appearance,
Diagnostics, Settings, updates, Send Feedback and Quit — and starts with Today,
Your Day…, New Task…, Take a break and the Office. Both menus are drawn from one list, so
neither can lose a row the other has.

### Appearance

All of it lives in one window — **Appearance…** in the menu, and the same window
you get on first launch. The preview above the buttons is the real mascot driven
through the real code, not a picture of one, so it animates exactly as the bar will.

<p align="center">
  <img src="docs/assets/welcome-appearance.png?v=2026-12-22" width="430" alt="AgentBar's Welcome window, which is also its Appearance window: a live mascot preview, the Menu bar / Dynamic Island / Both picker with Dynamic Island chosen, 'Island sits:' with Under the notch and Right edge ticked, an 'Island on:' row of drawn displays with 'Follow pointer' selected, the 'Today, along the bottom' switches, the Colorful / Monochrome icon colour choice, the list of agents whose hooks are wired up, and a 'Try an approval' button">
</p>

**Island sits:** is where on the screen: under the notch, the right edge, the left
edge, or more than one. Every place shows the same sessions, so you answer in
whichever is closer.

**Island on:** draws your displays rather than listing them — a laptop for the
built-in one, notch included, a monitor on a stand for the rest. Click one and the
island stays there instead of following the pointer around, which is what a fixed
multi-monitor desk wants. Unplug a pinned display and the island falls back to the
pointer until it's back; the choice is remembered, and it is keyed to the display's
UUID, so a monitor that comes back under a different display ID is still recognised
as the same one.

## Remote Allow/Deny

<p align="center">
  <img src="docs/assets/approval-menu.png?v=2026-10-16" width="480" alt="AgentBar menu with a pending Claude Code permission request: the myapp row with a yellow dot and 'needs approval', the requested command, and an inline ✓ Allow / ✓ Always / ✕ Deny / ⌨ Terminal button strip; below it a Claude and a Codex session working, the quota meters, Today, Your Day… and New Task…">
</p>

When a Claude Code or Copilot CLI session asks for permission, the request appears right under the
yellow "needs approval" row: what's requested (e.g. `Bash: git push origin main`; full
input in the tooltip) plus an inline button strip — **✓ Allow**, **✓ Always** (only
when Claude Code suggests a rule; the rule is in the tooltip), **✕ Deny**, and
**⌨ Terminal** / **⧉ Claude app** to answer in the session's own UI instead. Clicking
the session row does the same hand-off. Decisions return through Claude Code's PermissionRequest hook,
so the terminal prompt never appears; if AgentBar isn't running, quits mid-wait, or
you ignore the request for 10 minutes, the prompt shows in the terminal exactly as
before. (Known cosmetic issue: the terminal dialog can flash briefly even when
approved from the menu — upstream [claude-code #12176](https://github.com/anthropics/claude-code/issues/12176).)
Every way this can fail ends at the agent's own prompt, never at an approval. The
[contract](docs/contract.md) lists each failure path, and a test checks every one before each release.

**Codex answers natively too**, since 1.28.0. It speaks Claude's hook dialect, so
the same scripts serve it, and a Codex prompt arrives as a real card with real
buttons — and in the ledger, and under the rules you wrote. Two things are its own.
There is no **✓ Always**: Codex has no channel for a standing rule, so an "always"
would quietly be a one-shot allow and the button is not offered. And **Codex asks
you once before it will run a hook at all** — until you accept, the hooks do
nothing and Diagnostics says so; AgentBar will not sign that acceptance for you.

Agents with no decision hook still offer *Approve in terminal (sends keystroke)*,
and so do Codex sessions that were running before the hooks were accepted —
AgentBar brings the session's own tab forward and presses the approval key. It waits for that tab to be confirmed by tty and sends nothing if it
can't be found, so a keystroke never lands in a tab it couldn't verify — in tmux
that means both the pane and the outer terminal's tab; on terminals with no tab
targeting (Warp, Ghostty, kitty) it falls back to the app and types nothing.
Before every key it checks again that the terminal is the frontmost app and that
no modifier is held: it waits up to 2 s for a terminal still coming forward and
briefly for ⌘/⇧/⌃/⌥ to be let go, and if either never happens it sends nothing and
the prompt stays yours. Keys go out with no modifier flags, 50 ms apart.
Best-effort by design, and it needs the Accessibility permission (the menu item
offers to open System Settings until it's granted).

**Copilot CLI answers natively too**, through its `permissionRequest` hook — no
keystroke and no Accessibility permission. Two differences from Claude. There is no
**✓ Always**: GitHub's output contract is `{behavior, message, interrupt}`, with no
channel for a standing rule, so an "always" would quietly be a one-shot allow and
the button is simply not offered. And a session that was *already running* when
AgentBar installed the hook still falls back to keystrokes — Copilot reads hook
config only at startup, so remote approval begins with the next `copilot` session.

**Approving a plan** works the same way, for a different reason: Claude Code
ignores a hook's *allow* at the plan dialog, because approving a plan also
picks the next permission mode — something a hook decision can't express. So
**Approve plan** selects the session's exact tab and answers the dialog there.
It needs Accessibility, and a terminal AgentBar can aim (iTerm2, Terminal.app,
WezTerm); anywhere else the button hands you the dialog instead of typing into
a tab it cannot verify. **Keep planning** needs none of that — it goes through
the hook as an explicit "refine this first".

### Shown, shared, tried out

- **An agent can show you something.** `agentbar show result.png`, or `agentbar show 3000`
  for a page it is serving, puts the picture on the session's row as **Open Last Picture**
  ([docs/show.md](docs/show.md)).
- **You can share a local page.** Right-click a session, **Share localhost:3000…**, and you
  have a public link for 5 minutes to 4 hours. Only you can open one, and either menu stops
  it. Needs `cloudflared` ([docs/share.md](docs/share.md)).
- **Agents can have a computer for one piece of work:** a small Linux screen and browser on
  your Mac, with a copy of the project and without its secrets, gone when it closes. Needs
  OrbStack or Docker ([docs/computer.md](docs/computer.md)).

The last two are off until you switch them on in **Settings ▸ Sharing & Computers**.

### On your phone

**Settings ▸ Phone** sends what waits on you to your phone through
[ntfy](https://ntfy.sh), and you answer it there. Off by default. Install the ntfy
app, scan the code on the page, and press **Send a Test**: it measures the way
there and back. By default a push goes out only while you are away — the screen
locked, or two minutes without the keyboard or mouse.

<p align="center">
  <img src="docs/assets/phone-approvals.gif?v=2026-10-20" width="400" alt="Settings ▸ Phone with Send requests to my phone on, When I'm Away and Include the command on; then a phone's lock screen gets 'Codex needs approval — Codex in webshop: git push origin fix/cart-total' with Allow and Deny buttons">
</p>

Allow comes only with a shell command short enough to read whole on a phone. An
edit, a plan, a long command, or anything with **Include the command** off gets
Deny only, and the rest is answered at the Mac. Questions are never pushed. A tap
answers exactly the request it was sent for, once, and is written down as your
decision (`via: "phone"`).

The topic name is the key — anyone who knows it can read what is sent and answer
it. It is 130 random bits; **New Topic…** replaces it, and **Change…** points
AgentBar at your own ntfy server with an access token. Nothing leaves the Mac while
the switch is off. On iPhone, ntfy shows the buttons inside its app rather than on
the banner. Details in [SECURITY.md](SECURITY.md#approvals-on-the-phone).

### The iPhone app

AgentBar for iPhone is coming to the App Store; until then it is in a closed test. It shows your agents, lets you allow with
Face ID, deny, stop one or all and rewind, and can prompt a session or start one in the
background. You can change an agent's model and effort, read what it changed line by line,
open the documents it wrote and the artifacts it published, send it a photo and search old
conversations. Line up tasks for the night, and what you write while an agent works waits its
turn where you can see it. Or talk: say it, pause, and the answer is read to you. Every
notification stays in one list, and Stats adds up a day, a week, a month or a year. The
Dynamic Island says who waits and what for, and AgentBar on Apple Watch shows it on your wrist, where you can deny and stop but never allow.
The Mac's side is in this release and off: **Settings ▸ iPhone App**. It listens to nothing
until you switch it on there. In the test? [docs/iphone.md](docs/iphone.md). What protects it:
[SECURITY.md](SECURITY.md#the-iphone-app). Without it, the pushes above reach any phone.

## How it works

Tiny hook scripts (Node.js) write one JSON file per session to `~/.agentbar/state.d/`.
The app watches that folder and renders. No daemons, and no listening socket unless you
let an iPhone connect; the only network traffic is the update check against GitHub
Releases — plus, only if you switch **Settings ▸ Usage** on, Claude's quota from
`api.anthropic.com` or `claude.ai`, and the public status pages of Anthropic, OpenAI,
GitHub and Cursor (each its own switch).
Three more switches on the same page, all off by default, ask for Gemini CLI's quota at
`cloudcode-pa.googleapis.com`, Cursor's usage at `api2.cursor.sh` and Antigravity's
quota at `daily-cloudcode-pa.googleapis.com` (`cloudcode-pa` for Google Cloud
accounts), each with the login that tool stored on this Mac, never refreshed and never
sent anywhere else. **Show each branch's pull request** in Settings ▸ General, off by default,
asks GitHub through your own `gh`, and only a merge you hold a button for on your iPhone changes
anything there ([SECURITY.md](SECURITY.md#pull-requests)). **Settings ▸ Phone**, **iPhone App** and **Sharing & Computers** reach the
network only once you switch them on.
Spend in the usage report is read from the agents' own logs on this Mac.
Permission approvals use two more folders of the same protocol: the blocking hook
writes `requests.d/`, the app answers into `answers.d/`. The contract is
[docs/protocol.md](docs/protocol.md); everything outside the Swift app (hooks,
bridges, the OpenCode plugin, the CLI) is covered by five bash test suites that
run on Linux and macOS — see [docs/testing.md](docs/testing.md).

## Troubleshooting

- **No sessions appear** — hooks load when a session starts: open a *new* agent
  session after installing. If you use a custom `CLAUDE_CONFIG_DIR`, see
  [issue #4](https://github.com/michalstrnadel/AgentBar/issues/4).
- **Cowork sessions don't appear** — newer Claude desktop builds run Cowork inside
  an isolated VM: the session's audit log lives on the VM's disk image, so nothing
  exists on the host for AgentBar to read. Upstream limitation; sessions from the
  older host-side "local mode" still show.
- **Still nothing** — the installer needs `node`; if none is found the Claude hooks
  are skipped (logged to Console.app). Install Node.js and relaunch AgentBar.
- **Codex rows never show** — if `~/.codex/config.toml` already had a `notify`
  entry, AgentBar deliberately leaves it alone; wire `Scripts/hooks/codex/notify.js`
  into your existing notify chain manually.
- **Keystroke approval does nothing** — grant AgentBar the Accessibility permission
  (the menu item offers to open System Settings).
- **macOS says it "cannot verify AgentBar is free of malware"** — that is a
  release from before 1.66.0, signed with the project's own certificate rather than
  notarized. Download the current one from
  [Releases](https://github.com/michalstrnadel/AgentBar/releases/latest): it is
  notarized and opens without the dialog. A copy older than 1.65.1 cannot update
  itself across that change, so it needs this one download by hand.
- **`brew outdated` reports an old AgentBar version** — the in-app updater swaps
  `/Applications/AgentBar.app` without telling Homebrew, so brew's install record
  lags behind after an in-app update. Run `brew upgrade --cask agentbar` to
  re-sync; both update paths install the exact same release bundle, so nothing
  is lost either way.

## Roadmap

What is being found out and what is being built: [ROADMAP.md](ROADMAP.md).

## License

MIT — see [LICENSE](LICENSE). Third-party marks: see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

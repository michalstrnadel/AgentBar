# `agentbar statusline` — the line under Claude Code's prompt

![The AgentBar status line under Claude Code's prompt](assets/statusline.png)

Claude Code runs a command of your choosing as its **status line** and prints
whatever it says in a row of its own under the prompt. `agentbar statusline` is
such a command. It says, in this order of importance:

1. **Other sessions that wait on you** — `⏳ Codex waits 2m · api/` — an approval
   first, then a question (`asks`), then a Claude Code session whose mod reports a
   command held before it runs (`holds a command`); within each, whoever has waited
   longest. **Never the session it is drawn in**: that row is recognised by its
   `session_id` (Claude Code passes it on stdin), or, run by hand with no id, as the
   Claude row in the same directory.
2. **How many other agents are working** — `● 2 working`.
3. **What is left of the quota**, if anything on this machine knows it — the
   tightest window, `5h 38% left`. Claude Code's own figures for this session come
   first (`rate_limits` in what it passes on stdin, on Pro/Max plans after the first
   reply), then the newest ones the Claude Code mod wrote to `mods.d/`. It calls no
   server and never opens the Keychain. A window past its reset says nothing.
4. **A small Clawd** — `▐▛█▜▌`, lit while anything else is going on, dim when all
   is quiet.

When the row is too narrow (Claude Code sets `COLUMNS`; the line keeps 4 columns
spare as its docs ask) things go from the bottom of that list: Clawd, then the
quota, then the working count, then the waits after the first, which become
`+2 waiting`. The first wait is cut short, never dropped.

It is plain text with ANSI colour. `NO_COLOR` (any non-empty value), `TERM=dumb` or
`--no-color` turn colour off.

## What it promises

- **It reads and never writes.** Not `state.d`, not `history.jsonl`, not the
  watcher heartbeat — unlike `agentbar status`, it does not even prune a dead row.
  A row it cannot read is simply not there.
- **It never fails.** Anything unexpected prints an empty line and exits 0, which
  Claude Code shows as no line at all. No `~/.agentbar` is an empty line too.
- **It is quick, and done on time whatever happens.** The work itself is a few
  milliseconds; most of the run is node starting. It reads at most 64 rows and
  stops reading after 200 ms; a stdin nobody closes is waited on for 120 ms; by
  280 ms it has printed what it has and exited.
- **It is off until you install it.** The app never installs it, `install-hooks`
  never installs it, no link can. It is there because you ran the command below.

It is not the Claude Code mod's band (`Scripts/mods/claude`): the band is drawn by
the mod, appears only while another session waits, and has a button. This is a
status line you chose, always there, with nothing to click.

## Installing

```bash
agentbar statusline --install            # adds statusLine to Claude Code's settings
agentbar statusline --install --compose  # you already have a status line: keep it, add ours after it
agentbar statusline --install --force    # you already have one: replace it
agentbar statusline --uninstall          # take it out (a composed line gets yours back)
```

`--install` writes into every Claude Code config directory `install-hooks` writes
to and that exists — `~/.claude`, `CLAUDE_CONFIG_DIR` (when it is inside your
HOME, or `AGENTBAR_ALLOW_CONFIG_OUTSIDE_HOME=1` says so), the one the macOS
installer remembered, and any `~/.claude-*` that already carries AgentBar's hooks.
Each change is printed as a diff and the file is kept beside itself first
(`settings.json.agentbar-bak-<time>`, the last three), exactly as `install-hooks`
does. A settings file that does not parse is left untouched.

The entry it writes:

```json
"statusLine": {
  "type": "command",
  "command": "\"/usr/local/bin/node\" \"/path/to/agentbar\" statusline",
  "refreshInterval": 10
}
```

`refreshInterval` is what lets an idle session hear that another one started
waiting: Claude Code otherwise re-runs a status line only on its own events.

**A status line you already have is never replaced without being asked.** Plain
`--install` refuses, names it, and exits 1. `--force` replaces it (the old file is
kept as above). `--compose` keeps it: our command runs yours through `/bin/sh` with
the same JSON on stdin, gives it up to 2 seconds, and puts AgentBar's segment after
its last line — or on a line of its own when that one is already wide. Your command
travels inside ours (`--compose '<your command>'`), along with `--added-refresh`
when install added the `refreshInterval`, so `--uninstall` puts back exactly what
was there.

Refused under a custom `AGENTBAR_HOME`, like `install-hooks`: the line Claude Code
runs would read `~/.agentbar`, not that root.

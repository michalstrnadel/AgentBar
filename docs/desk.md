# Desks: agents in the background

A desk is an agent's session that AgentBar started itself, with no window: a terminal on this
Mac that nobody has to keep open. You start one from the iPhone app, watch its screen there and
type at it, whichever agent it is. Code: `Sources/AgentBar/Desk/`.

## Using one

1. On the Mac: Settings ▸ iPhone App. Once your iPhone is paired, switch on **Prompts and tasks from the iPhone** there.
2. On the phone: a new session, a project, an agent, and what it should do. **In the
   background** is a desk. **In its own copy** adds a git worktree beside the repository,
   branch `lane/<agent>-<id>`, by the same rules as Move to Its Own Worktree.
3. Its screen opens on the phone. Type or dictate a line, or use the keys a phone does not
   have. When the agent shows a numbered menu or asks yes or no, the answers are buttons
   above the keyboard. Two fingers make the text larger, and holding it selects and copies.
   Scrolled up, the screen stands still until you go back to the end. Turned sideways, the
   lines have the whole width. A line you began is still there when you come back.
4. On the Mac it is an ordinary row. A click opens it in your terminal (in Terminal when
   yours takes no command, like Warp). Ctrl-] or closing the window leaves it running. The
   row's menu says **Runs in the Background**, with **End This Session** under it.

The task goes along on the agent's command line, as an option where the agent wants one
(`copilot --interactive=…`, `qwen --prompt-interactive=…`, `opencode --prompt=…`: `promptOption`
in `Agents.swift`). An agent that takes none starts empty and says so; type the task at its
desk. The same goes for an agent's first question about trusting a new folder: it is on the
screen, and it is yours to answer.

```
agentbar desk [list] [--json]
agentbar desk attach [id]     # Ctrl-] leaves it running
agentbar desk end [id]
```

The id may be cut short, and left out when only one runs.

## How it is built

- **One process per desk.** The app runs its own binary under the name `agentbar-desk` (a
  link in `~/.agentbar/desks/`) in a session of its own. That process opens the
  pseudo-terminal, runs the agent in it through your login shell, draws the screen, and
  listens on `desks/<id>.sock`. Quitting, updating or crashing the app does not touch it. The
  name matters: hooks ask whether a process called AgentBar runs to know whether anybody can
  answer, and a desk cannot.
- **The screen is worked out on the Mac** (`TerminalEmulator`), so the phone gets lines of
  coloured text rather than a byte stream. It covers what agents, vim, less and shells
  use: 16, 256 and true colour, scroll regions, the alternate screen, wide characters and
  emoji, bracketed paste, synchronized output, and answers to the questions programs ask
  their terminal. It does not cover pictures (sixel), mouse reports from the phone, or
  the newer keyboard protocols, which it leaves unanswered so that agents use the plain one.
- **60 columns by 40 rows.** Sixty is what a phone held upright shows at a readable size, and
  agents still lay themselves out properly at it. While a terminal on the Mac shows the desk,
  that window sets the size, and the phone gets its wider lines; afterwards it is 60 again.
- **Pictures, not a flood.** At most ten a second, only when something changed, never half a
  frame of a program that says it is still drawing, and fewer when they are heavy. Each
  carries up to 200 lines above the screen. An alternate screen has none.
- **Which row is which** is worked out from processes: the pid an agent's hook writes is the
  desk's agent, or runs under it. Approvals, Stop all, rewind and the rest work through the
  hooks as for any session.
- **Typing** is text, a quarter of a second, then the key, because Codex takes a Return right
  behind fast text as part of it. A *prompt* (the session's own prompt field) is stricter: its
  Return waits up to three seconds until the text can be seen on the screen.
- **Ending** is a hang-up to everything the agent started and everything on its terminal, a
  request to end after three seconds, and a kill after five. A worktree is never removed: it
  holds work.
- **Sleep.** A desk keeps no Mac awake. Settings ▸ Awake Triggers has *an agent working*.

The app and a desk may be of different versions after an update, so `DeskWire` only ever adds
to what the two say. What is protected from whom: [SECURITY.md](../SECURITY.md#background-sessions-desks).

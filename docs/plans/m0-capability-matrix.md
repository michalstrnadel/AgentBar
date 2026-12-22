# Capability matrix (v2)

What each harness gives v2's features, and how we know. It grows with each
milestone's PR instead of being written up front (v2 plan, §1). **Measured** means a
test drives the real hook script with the harness's own payload shape; **wired**
means the code path exists and is covered by fixtures, but nobody has yet watched it
on the current binary; **—** means not possible through hooks, with the reason.

Last updated: 2026-12-19 (M1).

## Rewind (M1)

| Harness | Turn point | Point before a risky shell command | Tape | How we know |
|---|---|---|---|---|
| Claude Code | `UserPromptSubmit` → detached | `PreToolUse` `Bash`, ≤ 300 ms | yes | measured: `Scripts/test/rewind-test.sh` drives `claude/update.js` |
| Codex CLI | `UserPromptSubmit` (shared script via `codex/hook.js`) | `PreToolUse` shell | yes | wired (same script as Claude, `AGENTBAR_AGENT=codex`) |
| Copilot CLI | prompt event (shared script) | `PreToolUse` `bash` | yes | wired (shared script; tool name matched case-insensitively) |
| Qwen Code | prompt event (shared script) | `PreToolUse` `run_shell_command` | yes | wired (shared script) |
| Gemini CLI | `BeforeAgent` | `BeforeTool` `run_shell_command` | yes | wired (`gemini/gemini.js`) |
| Cursor / Grok Build | first `preToolUse` after done/idle stands in for the turn | `preToolUse` shell | yes | wired (`cursor/cursor.js`; no prompt event registered) |
| OpenCode | user `message.updated` | `tool.execute.before` `bash` (in-process, ≤ 300 ms) | yes | wired (`opencode/agentbar.js`, loads the installed engine) |
| Antigravity, Aider, Amp, Cline, goose | — | — | — | no pre-tool hook AgentBar uses yet; the work tree is still covered by another harness's points in the same repo |
| Cloud agents (Cursor cloud, Devin, Codex cloud) | — | — | — | not on this Mac |
| Raycast Agents | unknown: its docs don't say whether it runs the CLIs with the user's settings | unknown | unknown | **to measure** (needs the Raycast Agents app and an account) |

Performance (incremental point, `Scripts/test/rewind-perf.sh`, M-series Mac,
2026-12-19): 546 files p50/p95 61/68 ms · 10k files 95/109 ms · 50k files 149/170 ms.
First point of a project: 0.9 s / 4.6 s / 24 s, always detached.

Limits, said plainly:
- Only git work trees; never `~` or `/`.
- Files the project's `.gitignore` ignores are neither kept nor restored.
- A command that is not in the risky table (a script that deletes files itself)
  is covered by the turn's point only, not by a point of its own.
- A first point in a large project cannot finish inside 300 ms; that command runs
  unprotected and the tape says so.

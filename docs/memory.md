# What the agents remember

The iPhone app lists the files the agents on this Mac read to know you and your projects,
from all of them in one place, and lets you change the ones you could change yourself.
Code: `AgentMemoryPlaces` (where), `AgentMemoryStore` (what is there), `AgentMemoryText`
(its name and links), `AgentMemorySave` (changing it), `SecretMask`.

## Where it looks

Only places the agents document. An agent is named on a file only if this Mac has it
(its folder exists, or it has run here), unless nobody here reads the file.

**Everywhere**

| Agent | Files |
|---|---|
| Claude Code | `CLAUDE.md` and `rules/**/*.md` in every config folder AgentBar knows: `~/.claude`, `~/.claude-*`, `CLAUDE_CONFIG_DIR`. Your organization's `/Library/Application Support/ClaudeCode/CLAUDE.md`, to read |
| Codex | `~/.codex/AGENTS.override.md`, or else `AGENTS.md` (`CODEX_HOME`). `memories/*.md` and `memories_v2/*.md`, to read: Codex writes them itself. `memories*.sqlite` is listed and cannot be shown |
| Gemini | `~/.gemini/GEMINI.md`, or the names in `context.fileName` of its settings |
| Antigravity | `~/.gemini/{AGENTS,GEMINI}.md`, `~/.gemini/config/{AGENTS,GEMINI}.md`, `~/.gemini/config/rules/*.md` |
| Copilot CLI | `~/.copilot/copilot-instructions.md`, `~/.copilot/instructions/**/*.instructions.md` (`COPILOT_HOME`) |
| Qwen Code | `~/.qwen/QWEN.md` |
| OpenCode | `~/.config/opencode/AGENTS.md`; without one it reads `~/.claude/CLAUDE.md` |
| Cursor | Its user rules live in its own settings, not in a file |

**Per project**, for the 40 most recent folders sessions ran in. A project is the git
repository; a worktree counts as the repository it belongs to.

| Agent | Files |
|---|---|
| Claude Code | `CLAUDE.md`, `.claude/CLAUDE.md`, `CLAUDE.local.md`, `.claude/rules/**/*.md`; `AGENTS.md` when there is no `CLAUDE.md` here or above. Its own notes: `projects/<project>/memory/*.md` with `MEMORY.md` as the index, or your `autoMemoryDirectory` |
| Codex | `AGENTS.override.md`, or else `AGENTS.md` |
| Cursor | `AGENTS.md`, `.cursor/rules/**/*.mdc` |
| Gemini | `GEMINI.md`, or the names in its settings |
| Antigravity | `AGENTS.md`, `GEMINI.md`, the same two in `.agents/`, `.agents/rules/*.md` |
| Copilot CLI | `AGENTS.md`, `CLAUDE.md`, `.claude/CLAUDE.md`, `GEMINI.md`, `.github/copilot-instructions.md`, `.github/instructions/**/*.instructions.md` |
| Qwen Code | `AGENTS.md`, `QWEN.md`, `.qwen/QWEN.local.md` |
| OpenCode | `AGENTS.md`, or else `CLAUDE.md` |

The folders between a project and your home folder are looked in too, for the agents that
do so. Not covered: files named by `@imports` alone, `project_doc_fallback_filenames`,
a project's own `autoMemoryDirectory`, Qwen's automatic notes, and instruction files in
subfolders no session ran in.

## One file is one memory

Links are followed to the end, and a file several agents reach is one entry with all of
them on it. Its name is `name` in the front matter when that is words, or the first
heading, or the file's name; its line is `description`, or the first sentence. `[[name]]`
finds a note in the same folder; a Markdown link and an `@import` find any file on the list.

At most 400 files; past that the oldest notes go. A file is read again only when it changed.

## Reading and changing

The phone names a memory by an id from the Mac's list. It never sends a path.

A change is signed behind Face ID and replaces exactly the text that was read: if the file
on disk is any other, nothing is written. It goes to the file a link leads to, in one step,
with its permissions kept. The old text stays in `~/.agentbar/memory-backups/`
(`<time>-<id>-<name>`, only you can open it, the newest 60); to go back, copy it over the
file. The ledger gets a row naming the file, not what it says.

These can only be read, and the phone is told why: what your organization sets, what an
agent generates, what is not UTF-8 text, belongs to someone else, is read only, is over
200 KB, is one file under several hard links, is a link out of its project, or holds what
looks like a secret. Secrets are covered with `[hidden secret]` before anything is sent.

A repository or a notes folder may hold a link somebody else made. It is followed out only
to a `.md` or `.mdc` file in your home folder that is not in a hidden folder, and that one
is read only. Any other is not listed.

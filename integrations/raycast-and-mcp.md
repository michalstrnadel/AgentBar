# Raycast extension and MCP server

Two ways to ask AgentBar what your agents are doing without opening it. Both only
read. Neither can approve, deny or answer a request, stop or resume agents, rewind,
write a rule or change a setting. Those stay clicks in AgentBar (rule 3 in
`CLAUDE.md`).

## `agentbar mcp`: an MCP server on stdio

`Scripts/cli/agentbar mcp` speaks the Model Context Protocol (JSON-RPC 2.0, one
message per line on stdin/stdout). It has no dependencies, and it reads the same
state root as the CLI (`~/.agentbar`, or `AGENTBAR_HOME`). It changes nothing there,
not even a dead session row, which other commands would tidy away.

| Tool | Arguments | Returns |
|---|---|---|
| `list_sessions` | none | live sessions: agent, state, whether it waits on you, project, folder, branch, and a collision if there is one |
| `get_usage` | none | quota windows (left, reset, pace) and spend for today, 7 days and 30 days: the same data as `agentbar usage --json` |
| `recent_decisions` | `limit`, `days` | newest ledger rows: tool, allow or deny, and who answered (you, a rule you wrote, or the agent's own settings) |
| `rewind_points` | `path`, `limit` | rewind points of the project that contains `path`, or every project's newest point. Listing only |
| `collisions` | none | two agents that edited the same file within ten minutes |
| `recent_trips` | `limit` | tripwire trips (policy, loop, burn, canary), sealed in the ledger or still pending |
| `is_paused` | none | whether you pressed stop, since when, and by what |

Every tool is marked `readOnlyHint: true`. The plan (`docs/plans/v2-plan.md` §5.6)
allows write tools only once a switch for them exists in Settings, and never
`resume`. That switch doesn't exist yet, so the server has no `stop` tool either.

Wire it into a client:

```bash
claude mcp add agentbar -- /path/to/AgentBar/Scripts/cli/agentbar mcp
```

For any client configured with JSON:

```json
{ "mcpServers": { "agentbar": { "command": "/path/to/AgentBar/Scripts/cli/agentbar", "args": ["mcp"] } } }
```

The script needs `node` on the client's `PATH`. If the client starts it with a short
`PATH`, set `"command": "/opt/homebrew/bin/node"` and pass the script path as the
first argument. Tests: `Scripts/test/mcp-test.sh`.

## Raycast extension (`integrations/raycast`)

| Command | Does |
|---|---|
| **Agents** | Lists live sessions: the ones waiting on you first, then the working ones, then the rest. Enter runs `agentbar://focus?session=<id>`, which brings the session's terminal forward and nothing else. A waiting card stays on the island, where you can still answer it. Also: Show in Finder, Copy Path, Open Your Day, Refresh. |
| **Usage** | Shows how much of each limit is left, when it resets, and when you'll run out at the current pace, plus spend for today, 7 days and 30 days. |
| **New Task** | Runs `agentbar://new-task?prompt=…`. The launcher opens with the prompt filled in. Nothing starts until you press Return there. |

Agents and Usage run `agentbar status --json` and `agentbar usage --json`. If you
leave the **agentbar CLI** preference empty, the extension looks in
`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` and `~/bin`. The links need
the macOS app. Usage shows the app's numbers only if the app has run in the last
ten minutes. Otherwise it shows what the CLI can read by itself.

Install it locally:

```bash
ln -s "$PWD/Scripts/cli/agentbar" /usr/local/bin/agentbar   # or set the preference
cd integrations/raycast
npm install
npm run dev        # ray develop: imports the extension into Raycast and watches it
```

`npm run dev` adds the extension to Raycast, and it stays there after you stop the
command. `npm run lint` and `npm run build` check it. Before you submit it to the
Store, set `author` in `package.json` to a Raycast handle that exists: `ray lint`
checks it against raycast.com, and the placeholder `michalstrnadel` has no account
there yet (404). `CHANGELOG.md` (the Store's format) and `package-lock.json` are in
place; the Store's screenshots (`metadata/`, 2000×1250, taken with Raycast's own
window capture) still need Raycast running.
`node_modules/` is ignored. Don't commit it.

Not measured yet: whether sessions started from Raycast Agents fire AgentBar's hooks
and get rewind snapshots (v2-plan §5.6, the first M6 check). Raycast Agents is a
separate Mac app that needs a Raycast account and a Claude or ChatGPT plan; its public
pages (2026-12-17) say agents "run on your Mac" and import Claude Code and Codex
threads, but not whether it launches the `claude` and `codex` binaries with the
user's own settings. If it does, the hooks fire; if it drives the models itself or
starts the CLIs with settings of its own, nothing does, and AgentBar shows nothing.
The result goes in `docs/plans/m0-capability-matrix.md`.

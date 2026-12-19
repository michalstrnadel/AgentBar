import { Action, ActionPanel, Color, Icon, Keyboard, List, open, showToast, Toast } from "@raycast/api";
import { usePromise } from "@raycast/utils";
import { agentbarJSON, CLIMissing, links } from "./cli";

// One row of `agentbar status --json` (docs/protocol.md, state.d).
interface Session {
  id: string;
  agent?: string;
  agent_name?: string;
  state?: string;
  label?: string;
  project?: string;
  cwd?: string;
  started_at?: number;
  ts?: number;
  entrypoint?: string;
}

const NAMES: Record<string, string> = {
  claude: "Claude",
  codex: "Codex",
  gemini: "Gemini",
  cursor: "Cursor",
  copilot: "Copilot",
  antigravity: "Antigravity",
  qwen: "Qwen",
  opencode: "OpenCode",
  devin: "Devin",
};

const STATES: Record<string, { text: string; color: Color }> = {
  permission: { text: "Needs approval", color: Color.Yellow },
  question: { text: "Asks you", color: Color.Blue },
  thinking: { text: "Thinking", color: Color.Green },
  tool: { text: "Working", color: Color.Green },
  error: { text: "Failed", color: Color.Red },
  done: { text: "Done", color: Color.SecondaryText },
  idle: { text: "Idle", color: Color.SecondaryText },
};

const waiting = (s: Session) => s.state === "permission" || s.state === "question";
const working = (s: Session) => s.state === "thinking" || s.state === "tool";
const who = (s: Session) => s.agent_name || NAMES[s.agent || ""] || s.agent || "Agent";

function since(sec?: number): string | undefined {
  if (!sec) return undefined;
  const m = Math.max(0, Math.round((Date.now() / 1000 - sec) / 60));
  return m < 1 ? "<1m" : m < 60 ? `${m}m` : `${Math.floor(m / 60)}h ${m % 60}m`;
}

function Row({ s, reload }: { s: Session; reload: () => void }) {
  const st = STATES[s.state || ""] || { text: s.state || "?", color: Color.SecondaryText };
  const local = s.entrypoint !== "cloud";
  return (
    <List.Item
      key={s.id}
      icon={{ source: Icon.CircleFilled, tintColor: st.color }}
      title={s.project || "session"}
      subtitle={s.label || st.text}
      keywords={[who(s), s.agent || "", s.cwd || ""]}
      accessories={[{ tag: { value: st.text, color: st.color } }, { text: since(s.started_at) }, { text: who(s) }]}
      actions={
        <ActionPanel>
          {local && (
            // A focus brings the terminal forward and changes nothing else; a
            // waiting card stays on the island, answerable where it was.
            <Action title="Go to Session" icon={Icon.Terminal} onAction={() => open(links.focus(s.id))} />
          )}
          {s.cwd && <Action.ShowInFinder path={s.cwd} />}
          {s.cwd && <Action.CopyToClipboard title="Copy Path" content={s.cwd} />}
          <Action
            title="Open Your Day"
            icon={Icon.Calendar}
            shortcut={{ modifiers: ["cmd"], key: "d" }}
            onAction={() => open(links.day)}
          />
          <Action
            title="Refresh"
            icon={Icon.ArrowClockwise}
            shortcut={Keyboard.Shortcut.Common.Refresh}
            onAction={reload}
          />
        </ActionPanel>
      }
    />
  );
}

export default function Agents() {
  const { data, isLoading, error, revalidate } = usePromise(() => agentbarJSON<Session[]>("status"), [], {
    onError: (e) => {
      showToast({ style: Toast.Style.Failure, title: "Could not read AgentBar", message: e.message });
    },
  });
  const ss = data || [];
  const groups: [string, Session[]][] = [
    ["Waiting on You", ss.filter(waiting)],
    ["Working", ss.filter(working)],
    ["Other", ss.filter((s) => !waiting(s) && !working(s))],
  ];
  return (
    <List isLoading={isLoading} searchBarPlaceholder="Filter sessions by project, agent or folder">
      {error ? (
        <List.EmptyView
          icon={Icon.Warning}
          title={error instanceof CLIMissing ? "agentbar CLI not found" : "Could not read AgentBar"}
          description={error.message}
        />
      ) : (
        <List.EmptyView icon={Icon.CheckCircle} title="No agent sessions" description="Nothing is running right now." />
      )}
      {groups.map(([title, rows]) =>
        rows.length ? (
          <List.Section key={title} title={title} subtitle={String(rows.length)}>
            {rows.map((s) => (
              <Row key={s.id} s={s} reload={revalidate} />
            ))}
          </List.Section>
        ) : null,
      )}
    </List>
  );
}

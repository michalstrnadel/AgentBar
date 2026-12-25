import { Action, ActionPanel, Color, Icon, List, open } from "@raycast/api";
import { getProgressIcon, usePromise } from "@raycast/utils";
import { agentbarJSON, CLIMissing, links } from "./cli";

// `agentbar usage --json`: the app's snapshot (usage.json, with spend from
// cost-summary.json) when the app wrote one in the last ten minutes, else what the
// CLI reads on its own (Codex's rollout, Copilot's ledger).
interface AppWindow {
  name: string;
  usedPercent: number;
  resetsAt?: number; // ms
  expired?: boolean;
  pace?: { delta?: number; runsOutAt?: number; sentence?: string };
  forecast?: { runsOutAt?: number; perHour?: number };
}
interface Provider {
  provider: string;
  text?: string;
  stale?: boolean;
  asOf?: number;
  note?: string;
  windows: AppWindow[];
}
interface Ranked {
  name: string;
  cost: number;
  tokens: number;
  unpriced?: number;
}
interface Spend {
  cost: number;
  tokens: number;
  unpriced?: number; // tokens without a known price, not in cost
  models: Ranked[];
  projects: Ranked[];
}
interface Usage {
  providers?: Provider[];
  spend?: { today: Spend; last7: Spend; last30: Spend };
  codex?: { windows: { name: string; used: number; resetsAt?: number }[]; credits?: string | null } | null;
  copilot?: { nano?: number; tokens?: number; needsSqlite?: boolean } | null;
}

const dollars = (v: number) => "$" + (v >= 100 ? Math.round(v).toLocaleString("en-US") : v.toFixed(2));
const compact = (n: number) => n.toLocaleString("en-US", { notation: "compact", maximumFractionDigits: 1 });
const spent = (s: { cost: number; tokens: number; unpriced?: number }) =>
  !s.unpriced
    ? dollars(s.cost)
    : s.unpriced >= s.tokens || s.cost < 0.005
      ? `${compact(s.tokens)} tokens`
      : `over ${dollars(s.cost)}`;
const clock = (ms: number) => {
  const d = new Date(ms);
  const sameDay = d.toDateString() === new Date().toDateString();
  return sameDay
    ? d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })
    : d.toLocaleString([], { weekday: "short", hour: "2-digit", minute: "2-digit" });
};
const tint = (used: number) => (used >= 95 ? Color.Red : used >= 80 ? Color.Yellow : Color.Green);

function WindowItem({ id, provider, w, stale }: { id: string; provider: string; w: AppWindow; stale?: boolean }) {
  const used = Math.max(0, Math.min(100, w.usedPercent));
  const left = `${Math.round(100 - used)}% left`;
  const runsOut = w.forecast?.runsOutAt || w.pace?.runsOutAt;
  return (
    <List.Item
      id={id}
      icon={w.expired ? Icon.Circle : getProgressIcon(used / 100, tint(used))}
      title={provider}
      subtitle={w.name}
      accessories={[
        ...(runsOut && !w.expired && !stale
          ? [{ tag: { value: `runs out ~${clock(runsOut)}`, color: Color.Yellow } }]
          : []),
        { text: w.expired ? "window reset" : left },
        ...(w.resetsAt && !w.expired ? [{ text: `resets ${clock(w.resetsAt)}` }] : []),
        ...(stale
          ? [{ text: "stale", tooltip: "The newest numbers AgentBar has; the provider did not answer lately." }]
          : []),
      ]}
      actions={<Actions />}
    />
  );
}

function Actions() {
  return (
    <ActionPanel>
      <Action title="Open Usage Settings" icon={Icon.Gear} onAction={() => open(links.settings("usage"))} />
      <Action title="Open Your Day" icon={Icon.Calendar} onAction={() => open(links.day)} />
    </ActionPanel>
  );
}

export default function UsageCommand() {
  const { data, isLoading, error } = usePromise(() => agentbarJSON<Usage>("usage"), []);
  const u = data || {};
  return (
    <List isLoading={isLoading}>
      {error ? (
        <List.EmptyView
          icon={Icon.Warning}
          title={error instanceof CLIMissing ? "agentbar CLI not found" : "Could not read AgentBar"}
          description={error.message}
        />
      ) : (
        <List.EmptyView
          icon={Icon.BarChart}
          title="No limits to show"
          description="Open AgentBar once so it can write a fresh snapshot."
        />
      )}
      {u.providers && (
        <List.Section title="Limits">
          {u.providers.flatMap((p) =>
            p.windows.length
              ? p.windows.map((w, i) => (
                  <WindowItem
                    key={`${p.provider}-${i}`}
                    id={`${p.provider}-${i}`}
                    provider={p.provider}
                    w={w}
                    stale={p.stale}
                  />
                ))
              : [<List.Item key={p.provider} title={p.provider} subtitle={p.text || p.note} actions={<Actions />} />],
          )}
        </List.Section>
      )}
      {u.codex && (
        <List.Section title="Limits">
          {u.codex.windows.map((w, i) => (
            <WindowItem
              key={`codex-${i}`}
              id={`codex-${i}`}
              provider="Codex"
              w={{
                name: w.name,
                usedPercent: w.used,
                resetsAt: w.resetsAt ? w.resetsAt * 1000 : undefined,
                expired: !!w.resetsAt && w.resetsAt * 1000 <= Date.now(),
              }}
            />
          ))}
          {u.codex.credits && <List.Item title="Codex" subtitle={u.codex.credits} />}
        </List.Section>
      )}
      {u.copilot && !u.copilot.needsSqlite && (
        <List.Section title="Today">
          <List.Item
            title="Copilot"
            accessories={[
              { text: `${((u.copilot.nano || 0) / 1e9).toFixed(2)} AIU` },
              { text: `${u.copilot.tokens || 0} tokens` },
            ]}
          />
        </List.Section>
      )}
      {u.spend && u.spend.last30.tokens > 0 && (
        <List.Section title="Spend" subtitle="estimated at API list prices from this Mac's agent logs">
          {(
            [
              ["Today", u.spend.today],
              ["Last 7 Days", u.spend.last7],
              ["Last 30 Days", u.spend.last30],
            ] as [string, Spend][]
          ).map(([title, s]) => (
            <List.Item
              key={title}
              icon={Icon.Coins}
              title={title}
              subtitle={spent(s)}
              accessories={[
                ...(s.models[0] ? [{ text: `${s.models[0].name} ${spent(s.models[0])}` }] : []),
                ...(s.projects[0] ? [{ text: `${s.projects[0].name} ${spent(s.projects[0])}` }] : []),
              ]}
              actions={<Actions />}
            />
          ))}
        </List.Section>
      )}
    </List>
  );
}

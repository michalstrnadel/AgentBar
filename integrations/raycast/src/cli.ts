import { getPreferenceValues } from "@raycast/api";
import { execFile } from "node:child_process";
import { accessSync, constants } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

// The extension reads AgentBar the way a terminal does: through the `agentbar` CLI
// and its --json output. Only reading verbs are ever run from here (status, usage);
// anything that answers, stops or changes a setting stays a click in AgentBar.
const READ_VERBS = new Set(["status", "usage"]);

// Raycast starts commands with a short PATH, and the CLI is a node script.
const EXTRA_PATH = ["/opt/homebrew/bin", "/usr/local/bin", join(homedir(), ".local/bin"), join(homedir(), "bin")];

function executable(p: string): boolean {
  try {
    accessSync(p, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

export function cliPath(): string | null {
  const { cliPath } = getPreferenceValues<{ cliPath?: string }>();
  const chosen = (cliPath || "").trim().replace(/^~(?=\/)/, homedir());
  if (chosen) return executable(chosen) ? chosen : null;
  for (const dir of EXTRA_PATH) {
    const p = join(dir, "agentbar");
    if (executable(p)) return p;
  }
  return null;
}

export class CLIMissing extends Error {
  constructor() {
    super("The agentbar CLI was not found. Set its path in the extension's preferences.");
  }
}

export function agentbarJSON<T>(verb: "status" | "usage"): Promise<T> {
  if (!READ_VERBS.has(verb)) return Promise.reject(new Error(`${verb} is not a reading verb`));
  const cli = cliPath();
  if (!cli) return Promise.reject(new CLIMissing());
  const env = { ...process.env, PATH: [...EXTRA_PATH, process.env.PATH || "/usr/bin:/bin"].join(":"), NO_COLOR: "1" };
  return new Promise((resolve, reject) => {
    execFile(cli, [verb, "--json"], { env, timeout: 15_000, maxBuffer: 8 * 1024 * 1024 }, (error, stdout, stderr) => {
      if (error) return reject(new Error((stderr || error.message).trim()));
      try {
        resolve(JSON.parse(stdout) as T);
      } catch {
        reject(new Error("agentbar printed something that is not JSON"));
      }
    });
  });
}

// agentbar:// links only show things (docs/url-scheme.md): a link can bring a
// session's terminal forward or fill in the launcher, never answer anything.
export const links = {
  focus: (session?: string) =>
    session ? `agentbar://focus?session=${encodeURIComponent(session)}` : "agentbar://focus",
  newTask: (prompt?: string) =>
    prompt && prompt.trim()
      ? `agentbar://new-task?prompt=${encodeURIComponent(prompt.trim().slice(0, 2000))}`
      : "agentbar://new-task",
  day: "agentbar://day",
  settings: (page?: string) => (page ? `agentbar://settings/${page}` : "agentbar://settings"),
};

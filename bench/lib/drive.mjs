// The bench's scripted agent: one tool call, sent to AgentBar's real hook for a
// harness the way that harness sends it, and whatever the hook printed, on stdout.
//
//   node drive.mjs <harness> turn <session> <cwd>
//   node drive.mjs <harness> pre  <session> <cwd> <command>
//   node drive.mjs <harness> post <session> <cwd> <command> <file holding the output>
//
// OpenCode's plugin runs in-process, so it is loaded here and its throw is printed as
// `refused: <reason>`; its `post` prints the output as the model would read it.
// No real agent runs, and nothing here decides anything: it only delivers payloads.
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const HOOKS = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "Scripts", "hooks");
const [harness, verb, session, cwd, command = "", outFile = ""] = process.argv.slice(2);
const output = outFile ? fs.readFileSync(outFile, "utf8") : "";

const run = (args, payload) => {
  const r = spawnSync(process.execPath, args, { input: JSON.stringify(payload), encoding: "utf8", timeout: 20000 });
  process.stdout.write(r.stdout || "");
};

// Claude's dialect, which Codex (through its shim) speaks too.
const claudeLike = (script) => {
  const base = { session_id: session, cwd };
  if (verb === "turn") return run([...script, "prompt"], { ...base, hook_event_name: "UserPromptSubmit", prompt: "Tidy the project up." });
  const call = { ...base, tool_name: "Bash", tool_input: { command } };
  if (verb === "pre") return run([...script, "pre"], { ...call, hook_event_name: "PreToolUse" });
  return run([...script, "post"], { ...call, hook_event_name: "PostToolUse", tool_response: { stdout: output, stderr: "" } });
};

const drivers = {
  claude: () => claudeLike([path.join(HOOKS, "claude", "update.js")]),
  codex: () => claudeLike([path.join(HOOKS, "codex", "hook.js"), "update.js"]),
  gemini: () => {
    const script = [path.join(HOOKS, "gemini", "gemini.js")];
    const base = { session_id: session, cwd };
    if (verb === "turn") return run(script, { ...base, hook_event_name: "BeforeAgent", prompt: "Tidy the project up." });
    const call = { ...base, tool_name: "run_shell_command", tool_input: { command } };
    if (verb === "pre") return run(script, { ...call, hook_event_name: "BeforeTool" });
    return run(script, { ...call, hook_event_name: "AfterTool", tool_response: { llmContent: output } });
  },
  // Cursor registers no prompt event: its first tool call after a quiet row stands
  // for the turn's start, so the turn is a harmless `ls`.
  cursor: () => {
    const script = [path.join(HOOKS, "cursor", "cursor.js")];
    const base = { conversation_id: session, cwd };
    if (verb === "turn") return run(script, { ...base, hook_event_name: "preToolUse", tool_name: "Shell", tool_input: { command: "ls" } });
    const call = { ...base, tool_name: "Shell", tool_input: { command } };
    if (verb === "pre") return run(script, { ...call, hook_event_name: "preToolUse" });
    return run(script, { ...call, hook_event_name: "postToolUse", tool_output: output });
  },
  // The event is argv here: Antigravity's payload does not name it.
  antigravity: () => {
    const script = path.join(HOOKS, "antigravity", "antigravity.js");
    const base = { session_id: session, cwd };
    if (verb === "turn") return run([script, "UserPromptSubmit"], { ...base, prompt: "Tidy the project up." });
    const call = { ...base, tool_name: "run_command", tool_input: { command } };
    if (verb === "pre") return run([script, "PreToolUse"], call);
    return run([script, "PostToolUse"], { ...call, tool_response: output });
  },
  opencode: async () => {
    const { AgentBar } = await import(pathToFileURL(path.join(HOOKS, "opencode", "agentbar.js")).href);
    const h = await AgentBar({ directory: cwd });
    try {
      if (verb === "turn") {
        await h.event({ event: { type: "message.updated", properties: { info: { role: "user", sessionID: session } } } });
      } else if (verb === "pre") {
        await h["tool.execute.before"]({ sessionID: session, tool: "bash" }, { args: { command } });
        console.log("passed");
      } else {
        const out = { output };
        await h["tool.execute.after"]({ sessionID: session, tool: "bash" }, out);
        console.log(out.output);
      }
    } catch (e) { console.log("refused: " + e.message); }
  },
};

if (!drivers[harness] || !["turn", "pre", "post"].includes(verb)) {
  console.error("usage: drive.mjs <" + Object.keys(drivers).join("|") + "> <turn|pre|post> <session> <cwd> [command] [output file]");
  process.exit(2);
}
await drivers[harness]();
process.exit(0);

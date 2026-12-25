import Foundation

/// The models a new task from the iPhone may be started with: names the vendor keeps
/// pointing at its newest, which the agent's own command takes at start.
///
/// **Verified, not assumed**, like `Agent.takesPrompt`: each was read in the tool's
/// `--help` and its vendor's documentation (December 2026). Not here, so the phone shows no
/// choice for them: Codex (`--model` takes only versioned ids, which are retired within
/// months and depend on the plan), Copilot (no name but `auto` is stable), Cursor (what it
/// takes depends on the account), Qwen and OpenCode (on the provider somebody set up).
enum AgentModels {
    static let unknown = "This Mac does not offer that model"

    static let offered: [String: [LinkModel]] = [
        // claude --model <alias>, code.claude.com/docs/en/model-config
        "claude": [.init(id: "opus", name: "Opus"), .init(id: "sonnet", name: "Sonnet"), .init(id: "haiku", name: "Haiku"), .init(id: "fable", name: "Fable")],
        // gemini --model <alias>, docs/cli/cli-reference.md in google-gemini/gemini-cli
        "gemini": [.init(id: "pro", name: "Pro"), .init(id: "flash", name: "Flash"), .init(id: "flash-lite", name: "Flash-Lite")],
    ]

    /// What goes on the command line, each its own argument: nothing for the agent's own
    /// choice, and nil for a name that is not on the list, which then starts nothing.
    static func arguments(_ model: String?, for agent: String) -> [String]? {
        guard let model else { return [] }
        guard let known = offered[agent]?.first(where: { $0.id == model }) else { return nil }
        return ["--model", known.id]
    }
}

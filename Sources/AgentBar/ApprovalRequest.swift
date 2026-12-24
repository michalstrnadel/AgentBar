import Foundation

/// One pending permission request, decoded from `~/.agentbar/requests.d/*.json`
/// (written by the blocking permission hook while it waits for the user's answer).
struct ApprovalRequest {
    let fileName: String            // shared key: the answer file must use the same name
    let sessionId: String
    let agentID: String
    /// `agent_name`, cleaned as `Session.displayName` cleans it; "" when absent.
    let agentName: String
    let toolName: String
    let display: String             // one line, e.g. "Bash: git push origin main"
    let toolInputPretty: String     // full tool input for the tooltip
    /// The directory the session is working in, straight from the hook. Empty for
    /// a request written before 1.28.0 (or by a host that sends none) — readers
    /// fall back to joining through `state.d` on `sessionId`, which is what every
    /// reader had to do before this field existed.
    let cwd: String
    /// The file an edit or write names, straight from the hook. Empty for
    /// anything that names none and for an older hook; readers then parse it out
    /// of `toolInputPretty`, which only works while that is under its 4 KB cap.
    let filePath: String
    let ruleSuggestion: [String: Any]?  // Claude-supplied; passed back verbatim on Always allow
    let context: Context?           // structured detail for the inline mini-diff / command
    /// What the agent says it is doing and why, in its own words — Claude Code's
    /// Bash `description` ("Run the test suite"). Empty when the agent sent none;
    /// never made up here, because a sentence AgentBar wrote would read as the
    /// agent's and could be wrong about the command under it.
    let intent: String
    /// Which subagent asked, when one did (`agent_type`, e.g. "code-reviewer", and
    /// its id). Empty for the session's own thread.
    let agentType: String
    let subagentId: String
    let pid: Int32                  // the waiting hook's parent (the claude process)
    let hookPid: Int32              // the waiting hook itself; primary liveness handle
    let ts: TimeInterval
    /// A string in the file began with U+FEFF, which JSONSerialization silently drops
    /// from the front of every string it decodes — so the command this struct holds
    /// is not, byte for byte, the one that will run: `\u{FEFF}git status` decodes as
    /// `git status` and runs a program called `\u{FEFF}git`. A rule may not approve
    /// anything from such a file (`RuleEngine.refusal`).
    let droppedInvisible: Bool

    /// What's being approved, in enough detail to render inline without the terminal.
    enum Context {
        case bash(String)                              // full command
        /// Edit/MultiEdit: the first edit, how many more, the next few of them, and
        /// whether any replaces every occurrence rather than one.
        case diff(old: String, new: String, more: Int, rest: [Edit] = [], all: Bool = false)
        case write(String, target: WriteTarget? = nil) // Write content preview
        case question([Question])                      // AskUserQuestion — answerable in place
        case plan(String)                              // ExitPlanMode — the plan markdown

        struct Edit: Equatable {
            let old: String
            let new: String
        }

        /// What a Write does to the file it names: makes it, or replaces how much.
        struct WriteTarget: Equatable {
            /// Nil when the hook could not tell.
            var exists: Bool?
            var oldLines: Int?
            var lines: Int

            /// "new file · 42 lines", "replaces 120 lines with 42".
            var text: String {
                let n = "\(lines) line\(lines == 1 ? "" : "s")"
                switch exists {
                case false?: return "new file · \(n)"
                case true?:
                    if let old = oldLines { return "replaces \(old) line\(old == 1 ? "" : "s") with \(lines)" }
                    return "overwrites the file · \(n)"
                case nil: return n
                }
            }
        }

        /// One AskUserQuestion entry, options included, so a frontend can offer
        /// the same choices the terminal wizard does.
        struct Question {
            let question: String
            let header: String
            let options: [(label: String, description: String)]
            let multiSelect: Bool
        }
    }

    /// "code-reviewer" when a subagent asked; nil for the session's own thread.
    /// A session started with `--agent` sends a type with no id, and that is the
    /// session itself, not a subagent of it.
    var subagent: String? {
        subagentId.isEmpty ? nil : (agentType.isEmpty ? "subagent" : agentType)
    }

    /// Whose request this is, for card titles and banners.
    var agent: Agent { Agent.byID(agentID, name: agentName) }

    /// The decoded questions when this request is an answerable AskUserQuestion.
    var questions: [Context.Question]? {
        if case .question(let qs) = context { return qs }
        return nil
    }

    /// A plan review has its own answer semantics (a hook allow can't approve
    /// it), so the check keys on the tool — a plan whose text failed to decode
    /// must not degrade into a generic Allow/Deny card that lies about Allow.
    var isPlanRequest: Bool { toolName == "ExitPlanMode" }

    /// The line each edit of a diff begins on, 0 where the hook did not find it.
    let editLines: [Int]

    /// Which request this file currently holds. File names repeat across the
    /// tools of one turn, and `ts` has one-second resolution, so the waiting
    /// hook's pid is what actually separates two of them.
    var identity: String { "\(ts):\(hookPid)" }

    /// The plan markdown when this request is an ExitPlanMode review.
    var planText: String? {
        if case .plan(let text) = context { return text }
        return nil
    }

    init?(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        fileName        = fileURL.lastPathComponent
        sessionId       = o["sessionId"] as? String ?? ""
        agentID         = o["agent"] as? String ?? "claude"
        agentName       = Session.displayName(o["agent_name"])
        toolName        = o["toolName"] as? String ?? ""
        display         = o["display"] as? String ?? (o["toolName"] as? String ?? "request")
        toolInputPretty = o["toolInputPretty"] as? String ?? ""
        cwd             = o["cwd"] as? String ?? ""
        filePath        = o["filePath"] as? String ?? ""
        ruleSuggestion  = o["ruleSuggestion"] as? [String: Any]
        context         = Self.decodeContext(o["context"] as? [String: Any])
        editLines       = ((o["context"] as? [String: Any])?["at"] as? [Any] ?? []).prefix(5).map { max(0, ($0 as? NSNumber)?.intValue ?? 0) }
        intent          = Self.oneLine((o["context"] as? [String: Any])?["description"] as? String ?? "")
        agentType       = Self.oneLine(o["agentType"] as? String ?? "")
        subagentId      = o["agentId"] as? String ?? ""
        // Same guard as Session.pid: a malformed pid degrades to 0 (no liveness
        // handle, expiry prune applies), never traps on an Int32 overflow.
        pid             = max(0, Int32(exactly: o["pid"] as? Int ?? 0) ?? 0)
        hookPid         = max(0, Int32(exactly: o["hookPid"] as? Int ?? 0) ?? 0)
        ts              = o["ts"] as? TimeInterval ?? 0
        // Only a string's FIRST character is dropped (it is read as a byte-order mark);
        // one anywhere else is kept and seen. Raw, or as an escape in any case; an
        // escaped quote followed by one reads as one too, which costs a prompt.
        droppedInvisible = data.range(of: Data([0x22, 0xEF, 0xBB, 0xBF])) != nil
            || String(decoding: data, as: UTF8.self).range(of: "\"\\ufeff", options: .caseInsensitive) != nil
    }

    /// Line breaks and runs of blanks folded to single spaces, ends trimmed: the
    /// intent is drawn on one line, and a line break inside it would push the
    /// command it describes off the card.
    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func decodeContext(_ c: [String: Any]?) -> Context? {
        guard let c, let kind = c["kind"] as? String else { return nil }
        switch kind {
        case "bash":  return .bash(c["command"] as? String ?? "")
        case "diff":  return .diff(old: c["old"] as? String ?? "",
                                   new: c["new"] as? String ?? "",
                                   more: c["more"] as? Int ?? 0,
                                   rest: (c["rest"] as? [[String: Any]] ?? []).prefix(4).map {
                                       Context.Edit(old: $0["old"] as? String ?? "", new: $0["new"] as? String ?? "")
                                   },
                                   all: c["all"] as? Bool ?? false)
        case "write":
            let lines = (c["lines"] as? NSNumber)?.intValue
            let target = lines.map {
                Context.WriteTarget(exists: c["exists"] as? Bool,
                                    oldLines: ((c["oldLines"] as? NSNumber)?.intValue).map { max(0, $0) },
                                    lines: max(0, $0))
            }
            return .write(c["preview"] as? String ?? "", target: target)
        case "question":
            let qs = (c["questions"] as? [[String: Any]] ?? []).map { q in
                Context.Question(
                    question: q["question"] as? String ?? "",
                    header: q["header"] as? String ?? "",
                    options: (q["options"] as? [[String: Any]] ?? []).map {
                        (label: $0["label"] as? String ?? "",
                         description: $0["description"] as? String ?? "")
                    }.filter { !$0.label.isEmpty },
                    multiSelect: q["multiSelect"] as? Bool ?? false)
            }.filter { !$0.question.isEmpty && !$0.options.isEmpty }
            return qs.isEmpty ? nil : .question(qs)
        case "plan":
            let text = c["plan"] as? String ?? ""
            return text.isEmpty ? nil : .plan(text)
        default:      return nil
        }
    }

    /// Text of the rule "Always allow" would persist — shown in the menu item.
    /// Claude Code suggestions come as {type:"addRules", rules:[{toolName, ruleContent}]};
    /// render those as "Bash(git push:*)" instead of raw JSON.
    var ruleDescription: String? {
        guard let r = ruleSuggestion else { return nil }
        if let s = r["rule"] as? String { return s }
        if let rules = r["rules"] as? [[String: Any]] {
            let parts = rules.compactMap { rule -> String? in
                guard let content = rule["ruleContent"] as? String else { return nil }
                let tool = rule["toolName"] as? String ?? ""
                return tool.isEmpty ? content : "\(tool)(\(content))"
            }
            if !parts.isEmpty { return parts.joined(separator: ", ") }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: r) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// ruleDescription cut to menu-title length; the full text belongs in a tooltip.
    var ruleMenuTitle: String? {
        guard let d = ruleDescription else { return nil }
        return d.count > 48 ? String(d.prefix(47)) + "…" : d
    }
}

import Foundation

/// A session's conversation for the paired iPhone, read from the end of the transcript
/// the agent already writes: what was asked, what it said, which tools it reached for
/// and how its commands ended. Claude Code and Codex, by the readings `LiveFeed` and
/// `CodexFeed` have. Read-only; it leaves the Mac only over the paired, encrypted link,
/// and only while a phone has that conversation open (`PhoneTalkFollow`).
enum PhoneTalk {
    typealias Line = LinkTalk.Line
    /// One line of the file and where it starts: files only grow, so that is an id
    /// which stays when the reading window moves on.
    struct Row { var at: UInt64; var text: Substring }

    /// Of what was said, and of the work between it. The work is most of a file and least of
    /// what anybody reads, so it never pushes the words out.
    static let maxWords = 80, maxSteps = 160
    /// What commands gave back, all together. Past it only how they failed is kept.
    static let outputBudget = 24_000
    static let textLimit = 1_500
    /// What was said comes whole: an answer that stops in the middle of a sentence is none.
    /// Only a pasted file or log is longer than this.
    static let wordsLimit = 16_000
    static let outputLimit = 700
    /// All the text together: a talk crosses a relay each time it grows.
    static let budget = 96_000

    /// How much of each thing said is kept, and whether what looks like a secret in it is
    /// covered. As it is, for the conversation a phone follows.
    struct Cut { var words = wordsLimit; var covered = false }

    // MARK: - Text

    /// Readable and as written: escape codes, control and invisible characters gone,
    /// line breaks kept. A command's output keeps its end, words their beginning.
    static func text(_ raw: String, end: Bool = false, limit: Int = textLimit, covered: Bool = false) -> String {
        // Only what can be shown is cleaned; a result may be megabytes.
        let near = end ? String(raw.suffix(limit * 3)) : String(raw.prefix(limit * 3))
        var clean = LiveFeed.stripANSI(near).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
            .split(separator: "\n", omittingEmptySubsequences: false)
            // A progress bar redraws its line; only the last drawing counts.
            .map { PhoneSnapshot.plain($0.split(separator: "\r").last.map(String.init) ?? "") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // Before it is cut: half a secret looks like none.
        if covered { clean = SecretMask.mask(clean) }
        guard clean.count > limit || near.utf8.count < raw.utf8.count else { return clean }
        return end ? "…" + clean.suffix(limit - 1) : clean.prefix(limit - 1) + "…"
    }

    /// Verbs a person reads at a glance, whatever each agent calls the tool.
    static func verb(_ tool: String) -> String {
        switch tool {
        case "Read", "View": return "Read"
        case "Edit", "Write", "MultiEdit", "NotebookEdit": return "Edit"
        case "Bash", "Shell": return "Run"
        case "Grep", "Glob": return "Search"
        case "WebFetch", "WebSearch", "Web": return "Web"
        case "Agent", "Task", "Message": return "Delegate"
        default: return "Use"
        }
    }

    private static func tool(_ item: LiveFeed.Item?, id: String, ts: Double?, command: String? = nil, note: String? = nil, covered: Bool) -> Line? {
        guard case .tool(let name, let arg)? = item else { return nil }
        let v = verb(name)
        return Line(id: id, kind: .tool, text: text(command ?? (v == "Use" ? name : arg), limit: 300, covered: covered), verb: v, ts: ts, note: note.map { text($0, limit: 160, covered: covered) }.flatMap { $0.isEmpty ? nil : $0 })
    }

    // MARK: - Claude Code

    static func claude(_ rows: [Row], _ cut: Cut = Cut()) -> [Line] {
        var commands: Set<String> = []
        return claude(rows, cut, &commands)
    }

    /// As the person saw it: Claude Code marks what was pasted with a tag of its own.
    private static func typed(_ s: String) -> String {
        s.contains("pasted_content") ? s.replacingOccurrences(of: #"</?pasted_content[^>]{0,80}>\n?"#, with: "", options: .regularExpression) : s
    }

    /// What the person wrote while the agent was at work. Claude Code hands it over in the
    /// middle of the turn and keeps it as an attachment, not as a message. So are a phone's
    /// words, which come in through AgentBar's plugin in the person's name.
    private static func midTurn(_ row: Row, _ cut: Cut) -> [Line] {
        guard let o = object(row.text), o["isSidechain"] as? Bool != true, let a = o["attachment"] as? [String: Any],
              a["type"] as? String == "queued_command", a["commandMode"] as? String ?? "prompt" == "prompt" else { return [] }
        if let from = a["origin"] as? [String: Any], let kind = from["kind"] as? String {
            guard kind == "human" || (kind == "plugin" && from["asUser"] as? Bool == true) else { return [] }
        }
        let raw = words(a["prompt"])
        let t = typed(raw).hasPrefix("<") ? "" : text(typed(raw), limit: cut.words, covered: cut.covered)
        return t.isEmpty ? [] : [Line(id: "\(row.at).0", kind: .you, text: t, verb: Line.mid, ts: time(o))]
    }

    /// `commands`: the calls whose output is talk, kept by who reads on where the last reading ended.
    static func claude(_ rows: [Row], _ cut: Cut, _ commands: inout Set<String>) -> [Line] {
        var out: [Line] = []
        for row in rows {
            // By its first bytes: a picture may hang on the rest.
            if row.text.prefix(1_024).contains("\"queued_command\"") {
                out += midTurn(row, cut); continue
            }
            let isUser = row.text.contains("\"type\":\"user\"")
            guard isUser || row.text.contains("\"type\":\"assistant\""), !row.text.contains("\"isSidechain\":true"),
                  let o = object(row.text), let m = o["message"] as? [String: Any],
                  o["isMeta"] as? Bool != true, o["isCompactSummary"] as? Bool != true else { continue }
            let mine = o["type"] as? String == "user", ts = time(o)
            let blocks = m["content"] as? [[String: Any]] ?? (m["content"] as? String).map { [["type": "text", "text": $0]] } ?? []
            for (i, b) in blocks.enumerated() {
                let id = "\(row.at).\(i)"
                switch b["type"] as? String {
                case "text":
                    let raw = b["text"] as? String ?? ""
                    // What the harness puts in a person's mouth starts with a tag.
                    if mine, typed(raw).hasPrefix("<") { continue }
                    let t = text(mine ? typed(raw) : raw, limit: cut.words, covered: cut.covered)
                    if !t.isEmpty { out.append(Line(id: id, kind: mine ? .you : .said, text: t, ts: ts)) }
                case "tool_use":
                    let name = b["name"] as? String ?? "", input = b["input"] as? [String: Any] ?? [:]
                    var command: String?
                    if name == "Bash" {
                        command = LiveFeed.withoutCd(input["command"] as? String ?? "")
                        if let id = b["id"] as? String { commands.insert(id) }
                    }
                    if let l = tool(LiveFeed.tool(name, input), id: id, ts: ts, command: command, note: input["description"] as? String, covered: cut.covered) { out.append(l) }
                case "tool_result":
                    // A command's output, and any tool's failure. A file that was read is not talk.
                    let failed = b["is_error"] as? Bool == true
                    guard failed || commands.contains(b["tool_use_id"] as? String ?? "") else { continue }
                    let t = text(words(b["content"]), end: true, limit: outputLimit, covered: cut.covered)
                    if !t.isEmpty { out.append(Line(id: id, kind: failed ? .failed : .output, text: t, ts: ts)) }
                default: break
                }
            }
        }
        return out
    }

    // MARK: - Codex

    static func codex(_ rows: [Row], _ cut: Cut = Cut()) -> [Line] {
        var out: [Line] = []
        for row in rows {
            guard row.text.contains("\"type\":\"response_item\""), let o = object(row.text),
                  let p = o["payload"] as? [String: Any] else { continue }
            let ts = time(o)
            func add(_ i: Int, _ kind: Line.Kind, _ t: String) {
                if !t.isEmpty { out.append(Line(id: "\(row.at).\(i)", kind: kind, text: t, ts: ts)) }
            }
            func calls(_ items: [LiveFeed.Item]) {
                for (i, item) in items.enumerated() { if let l = tool(item, id: "\(row.at).\(i)", ts: ts, covered: cut.covered) { out.append(l) } }
            }
            let name = p["name"] as? String ?? ""
            switch p["type"] as? String {
            case "message":
                let role = p["role"] as? String
                guard role == "assistant" || role == "user" else { continue }
                for (i, b) in (p["content"] as? [[String: Any]] ?? []).enumerated() {
                    let raw = b["text"] as? String ?? ""
                    // The context Codex sends along as if the person had typed it.
                    if role == "user", raw.hasPrefix("<") || raw.hasPrefix("# AGENTS.md") { continue }
                    add(i, role == "user" ? .you : .said, text(raw, limit: cut.words, covered: cut.covered))
                }
            case "function_call":
                let args = (p["arguments"] as? String).flatMap { object(Substring($0)) } ?? [:]
                calls([CodexFeed.call(name, args)].compactMap { $0 })
            case "custom_tool_call":
                let input = p["input"] as? String ?? ""
                calls(name == "apply_patch" ? [CodexFeed.patch(input)] : name == "exec" ? CodexFeed.cell(input) : [])
            case "web_search_call":
                let a = p["action"] as? [String: Any] ?? [:]
                calls([.tool("Web", (a["query"] as? String) ?? (a["url"] as? String).flatMap { URL(string: $0)?.host } ?? "")])
            case "function_call_output", "custom_tool_call_output":
                let (t, failed) = codexOutput(words(p["output"]))
                add(0, failed ? .failed : .output, text(t, end: true, limit: outputLimit, covered: cut.covered))
            default: break
            }
        }
        return out
    }

    /// Without the header Codex puts over a command's output, and whether it failed.
    static func codexOutput(_ raw: String) -> (String, Bool) {
        let head = raw.prefix(400)
        let failed = head.range(of: #"(?m)^(Process exited with code|Exit code:) (?!0\b)-?\d+"#, options: .regularExpression) != nil
        guard let r = head.range(of: #"(?m)^(Exit code|Wall time|Script completed|Chunk ID)"#, options: .regularExpression),
              let body = raw.range(of: "Output:\n", range: r.lowerBound ..< raw.endIndex) else { return (raw, failed) }
        return (String(raw[body.upperBound...]), failed)
    }

    // MARK: - What is sent

    /// The last lines, few enough and short enough to send whole.
    static func tail(_ lines: [Line]) -> [Line] {
        var left = budget, outputs = outputBudget, said = maxWords, steps = maxSteps, out: [Line] = []
        for l in lines.reversed() {
            if l.kind == .output { outputs -= l.text.utf8.count; if outputs < 0 { continue } }
            left -= l.text.utf8.count
            if l.kind == .you || l.kind == .said { said -= 1 } else { steps -= 1 }
            if left < 0 || said < 0 || steps < 0, !out.isEmpty { break }
            out.append(l)
        }
        return out.reversed()
    }

    /// Where the row of a line starts in its file.
    static func place(_ l: Line) -> UInt64? { l.id.split(separator: ".").first.flatMap { UInt64($0) } }

    /// Whether a row can hold anything of a talk. Most of a file cannot, by size too: pictures,
    /// and what the harness keeps for itself.
    static func counts(_ d: Data) -> Bool {
        guard d.count <= OldTalkReader.longestLine else { return false }
        return d.withUnsafeBytes { raw in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            func has(_ s: StaticString, _ n: Int) -> Bool { memmem(p, n, s.utf8Start, s.utf8CodeUnitCount) != nil }
            return has("\"type\":\"user\"", raw.count) || has("\"type\":\"assistant\"", raw.count) || has("\"type\":\"response_item\"", raw.count)
                || has("\"queued_command\"", min(raw.count, 1_024))
        }
    }

    /// For an agent whose transcript AgentBar does not read: the little its hooks told.
    static func little(_ s: Session, why: String) -> LinkTalk {
        var t = LinkTalk(session: s.id, missing: why)
        func add(_ id: String, _ kind: Line.Kind, _ raw: String, verb: String = "") {
            let x = text(raw)
            if !x.isEmpty { t.lines.append(Line(id: id, kind: kind, text: x, verb: verb)) }
        }
        add("prompt", .you, s.prompt)
        for (i, a) in s.activity.enumerated() { add("step.\(i).\(a)", .tool, a) }
        add("recap", .said, s.recap)
        return t
    }

    // MARK: - Reading

    private static func object(_ s: Substring) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }
    private static func time(_ o: [String: Any]) -> Double? {
        (o["timestamp"] as? String).flatMap(WeightReader.parseISO)?.timeIntervalSince1970
    }
    /// A result is a string or a list of text blocks.
    private static func words(_ v: Any?) -> String {
        (v as? String) ?? (v as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    /// The file's last whole lines, each with where it starts.
    static func rows(_ url: URL, bytes: Int) -> [Row] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var at = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        let cut = at > 0
        try? h.seek(toOffset: at)
        guard let data = try? h.readToEnd() else { return [] }
        var out: [Row] = []
        for (i, part) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            // The first of a window that starts mid-line is half a line.
            if !part.isEmpty, !(cut && i == 0) { out.append(Row(at: at, text: Substring(String(decoding: part, as: UTF8.self)))) }
            at += UInt64(part.count) + 1
        }
        return out
    }
}

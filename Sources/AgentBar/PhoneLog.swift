import Foundation

/// What happened on this Mac, as sentences for the paired iPhone: decisions, rules,
/// stops, rewinds and alarms from the ledger, finished work from the history, and how
/// long the Mac was kept awake. Newest first, a page at a time. Pure but for `page()`.
enum PhoneLog {
    static let size = 60

    static func page(before: Double?) -> LinkLog {
        let rules = Dictionary(RulesStore.cached().rules.map { ($0.id, $0.note.isEmpty ? RulesView.readable($0.shape) : $0.note) },
                               uniquingKeysWith: { a, _ in a })
        return page(all(ledger: DecisionLedger.all(), history: HistoryStore.cached(), awake: AwakeLog.read(), rules: rules), before: before)
    }

    /// A page never ends inside a second: what shares its last moment comes with it, or
    /// `before` would step over it.
    static func page(_ all: [LinkEvent], before: Double?, size: Int = size) -> LinkLog {
        let rest = all.drop { e in before.map { e.ts >= $0 } ?? false }
        var some = Array(rest.prefix(size))
        if let last = some.last { some += rest.dropFirst(some.count).prefix { $0.ts == last.ts } }
        return LinkLog(before: before, events: some, more: some.count < rest.count ? some.last?.ts : nil)
    }

    static func all(ledger: [DecisionLedger.Record], history: [HistoryStore.Record], awake: [AwakeLog.Stretch],
                    rules: [String: String] = [:]) -> [LinkEvent] {
        var rows = ledger.compactMap { event($0, rules: rules) }
        rows += history.compactMap(finished)
        rows += awake.filter { $0.end.timeIntervalSince($0.start) >= 60 }.map { s in
            LinkEvent(id: "awake-" + s.id, ts: s.end.timeIntervalSince1970, kind: .awake, title: "Kept the Mac awake",
                      detail: ["agents": "While agents worked", "timed": "With a timer", "trigger": "By a trigger you set"][s.kind.rawValue] ?? "",
                      seconds: s.end.timeIntervalSince(s.start))
        }
        rows = rows.filter { $0.ts > 0 }.sorted { ($0.ts, $0.id) < ($1.ts, $1.id) }
        return grouped(rows).reversed()
    }

    // MARK: - One row

    static func event(_ r: DecisionLedger.Record, rules: [String: String]) -> LinkEvent? {
        guard r.event.isEmpty else { return fact(r) }
        // A watching rule did nothing, a deferral answered nothing, and what Claude Code
        // let through by itself is not news: only what it refused is.
        let isClaude = r.via == "claude"
        guard !isClaude || r.decision == "deny" else { return nil }
        let what = subject(r)
        let kind: LinkEvent.Kind, title: String
        switch r.decision {
        case "allow": (kind, title) = (.allowed, "Allowed \(what)")
        case "always": (kind, title) = (.allowed, "Always allow \(what)")
        case "deny": (kind, title) = (.denied, "\(isClaude ? "Claude Code refused" : "Denied") \(what)")
        case "answer":
            let q = clean(r.display).replacingOccurrences(of: "Question: ", with: "")
            (kind, title) = (.answered, q.isEmpty ? "Answered a question" : "Answered “\(q)”")
        default: return nil
        }
        return LinkEvent(id: id(r), ts: r.ts, kind: r.via == "rule" ? .rule : kind, title: title, detail: project(r.project, r.cwd),
                         agent: r.agent.isEmpty ? nil : r.agent, project: some(project(r.project, r.cwd)),
                         by: r.via == "rule" ? rules[r.rule].map(clean) ?? "A rule since removed" : who(r.via),
                         seconds: r.waited > 0 ? r.waited : nil)
    }

    private static func fact(_ r: DecisionLedger.Record) -> LinkEvent? {
        let d = (try? JSONSerialization.jsonObject(with: Data(r.detail.utf8))) as? [String: Any] ?? [:]
        func n(_ k: String) -> Int { (d[k] as? NSNumber)?.intValue ?? 0 }
        func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
        var kind = LinkEvent.Kind.alarm, title = "", seconds: Double?
        switch r.event {
        case "stop" where d["session"] != nil: (kind, title) = (.stopped, "Stopped one agent")
        case "stop":
            (kind, title) = (.stopped, PauseSwitch.tripped(r.via) ?? "Stopped every agent")
        case "resume":
            (kind, title) = (.resumed, "Resumed the agents")
            if n("pausedFor") > 0 { seconds = Double(n("pausedFor")) / 1000 }
        case "rewind": (kind, title) = (.rewound, "Rewound " + count(n("files"), "file"))
        case "trip": title = SessionDetail.tripSentence(d)
        case "tamper": title = r.display
        case "prompt":
            let text = clean(d["text"] as? String ?? "")
            (kind, title) = d["started"] == nil ? (.prompt, "Sent “\(text)”") : (.started, text.isEmpty ? "Started an agent" : "Started “\(text)”")
        case "control": (kind, title) = (.prompt, d["change"] as? String ?? "Changed an agent")
        case "fix": (kind, title) = (d["change"] as? String == "asked" ? .prompt : .rule, r.display)
        case "merge": (kind, title) = (.allowed, r.display)
        case "awake":
            let c = d["change"] as? String ?? ""
            (kind, title) = (.awake, c == "off" ? "Let the Mac sleep" : c.hasPrefix("on") ? "Asked the Mac to stay awake" : "Kept the Mac awake longer")
        case "memory": (kind, title) = (.memory, "Changed \(d["file"] as? String ?? "a memory")")
        default: return nil
        }
        let p = project(r.project, r.cwd)
        return LinkEvent(id: id(r), ts: r.ts, kind: kind, title: clean(title), detail: p, agent: some(d["agent"] as? String ?? r.agent),
                         project: some(p), by: who(r.via), seconds: seconds)
    }

    static func finished(_ r: HistoryStore.Record) -> LinkEvent? {
        // Ended by a watchdog: nobody knows that it finished.
        guard !r.decayed else { return nil }
        let task = clean(r.prompt.isEmpty ? r.label : r.prompt), failed = r.state == "error"
        let worked = r.spans.map { $0.reduce(0) { $0 + $1.end - $1.start } } ?? max(0, r.startedAt > 0 ? r.endedAt - r.startedAt : 0)
        let p = project(r.project, r.cwd)
        return LinkEvent(id: "end-\(r.agent)-\(r.sessionId)", ts: r.endedAt, kind: failed ? .failed : .finished,
                         title: task.isEmpty ? (failed ? "Ended with an error" : "Finished") : "\(failed ? "Failed" : "Finished") “\(task)”",
                         detail: p, agent: r.agent, project: some(p), seconds: worked > 0 ? worked : nil)
    }

    // MARK: - Words

    private static func subject(_ r: DecisionLedger.Record) -> String {
        let d = clean(r.display, 90)
        if d.hasPrefix("Bash: ") { return "`\(d.dropFirst(6))`" }
        for (tool, verb) in [("Edit: ", "an edit of "), ("MultiEdit: ", "an edit of "), ("Write: ", "writing "), ("Read: ", "reading ")] where d.hasPrefix(tool) {
            return verb + "`\(d.dropFirst(tool.count))`"
        }
        return d.isEmpty ? "a request" : d
    }

    /// One line, nothing invisible, nothing secret, cut to a title's length.
    static func clean(_ s: String) -> String { clean(s, 120) }
    static func clean(_ s: String, _ n: Int) -> String {
        PhoneSnapshot.cut(SecretMask.mask(PhoneSnapshot.plain(ApprovalRequest.oneLine(s))), n)
    }

    private static func who(_ via: String) -> String? {
        switch via {
        case "app", "phone": return via
        case "cli": return "terminal"
        default: return nil
        }
    }

    private static func project(_ name: String, _ cwd: String) -> String { clean(name.isEmpty ? (cwd as NSString).lastPathComponent : name, 60) }
    private static func some(_ s: String) -> String? { s.isEmpty ? nil : s }
    private static func id(_ r: DecisionLedger.Record) -> String {
        if !r.toolUseId.isEmpty { return r.toolUseId }
        return "row-" + LinkMemoryText.digest(of: Data("\(r.ts)|\(r.sessionId)|\(r.shape)|\(r.display)|\(r.decision)|\(r.rule)".utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Quick successions

    /// How close two of a kind have to be to read as one thing that happened.
    static let gap: TimeInterval = 90

    /// The same thing over and over becomes one line with a count, and a burst of yeses
    /// in one project becomes "Allowed 6 requests". Oldest first, in and out. A group is
    /// known by its first row, so it keeps its place while it grows.
    static func grouped(_ rows: [LinkEvent]) -> [LinkEvent] {
        var out: [LinkEvent] = [], i = 0
        while i < rows.count {
            var j = i + 1
            while j < rows.count, belongs(rows[j], after: rows[j - 1]) { j += 1 }
            let run = Array(rows[i..<j])
            if [.allowed, .denied, .rule].contains(run[0].kind), run.count >= 4, Set(run.map(\.title)).count > 1 {
                out.append(burst(run))
            } else {
                out += repeats(run)
            }
            i = j
        }
        return out
    }

    private static func belongs(_ b: LinkEvent, after a: LinkEvent) -> Bool {
        a.kind == b.kind && a.agent == b.agent && a.project == b.project && a.by == b.by && b.ts - a.ts <= gap
            && ![.finished, .failed, .prompt, .started].contains(a.kind)
            && (a.kind != .rule || a.title.hasPrefix("Denied") == b.title.hasPrefix("Denied"))
    }

    private static func repeats(_ run: [LinkEvent]) -> [LinkEvent] {
        var out: [LinkEvent] = [], n = 1
        for e in run {
            if var last = out.last, last.title == e.title || last.title == e.title + " \(n) times" {
                n += 1
                last.title = e.title + " \(n) times"
                last.ts = e.ts
                if let s = e.seconds { last.seconds = (last.seconds ?? 0) + s }
                out[out.count - 1] = last
            } else { n = 1; out.append(e) }
        }
        return out
    }

    private static func burst(_ run: [LinkEvent]) -> LinkEvent {
        var e = run[0]
        let verb = e.title.hasPrefix("Denied") ? "Denied" : e.title.hasPrefix("Claude Code refused") ? "Claude Code refused" : "Allowed"
        var names: [String] = []
        for r in run.reversed() {
            let name = r.title.range(of: "`").map { String(r.title[$0.lowerBound...]) } ?? r.title
            if !names.contains(name) { names.append(name) }
        }
        e.title = "\(verb) \(run.count) requests"
        let listed = names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " and \(names.count - 2) more" : "")
        e.detail = e.detail.isEmpty ? listed : "\(e.detail): \(listed)"
        e.ts = run[run.count - 1].ts
        let s = run.compactMap(\.seconds).reduce(0, +)
        e.seconds = s > 0 ? s : nil
        return e
    }
}

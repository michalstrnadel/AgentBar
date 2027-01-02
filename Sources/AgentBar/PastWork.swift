import Foundation

/// The days before AgentBar was counting, put together from what the agents kept themselves.
///
/// Claude Code deletes a transcript after a month, but its list of prompts
/// (`~/.claude*/history.jsonl`) stays, and so do Codex's and Gemini's. From those come the
/// prompts, the conversations and the projects of each day; the hours come only from the
/// transcripts that are still there, measured as `WorkSpans` measures them. Nothing is
/// estimated: a day whose transcripts are gone has its prompts and no hours.
///
/// It reads files that hold what was typed and keeps none of it: counts, seconds and project
/// names go into `days.jsonl`, marked `from: "logs"`, and the folders are only asked for
/// their commits. A day AgentBar counted itself is never changed.
enum PastWork {
    /// One conversation as the logs tell it.
    struct Talk: Equatable {
        var agent: String
        var cwd = ""
        var spans: [WorkSpans.Span] = []
        var prompts: [TimeInterval] = []
        var last: TimeInterval { max(spans.map(\.end).max() ?? 0, prompts.max() ?? 0) }
        var project: String { CostLedger.projectName(cwd) }

        mutating func join(_ b: Talk) {
            if cwd.isEmpty { cwd = b.cwd }
            spans = WorkSpans.joined(spans + b.spans)
            // The list of prompts and the transcript tell of the same ones.
            if b.prompts.count > prompts.count { prompts = b.prompts }
        }
    }

    struct Places {
        var claude: [URL], codex: URL, gemini: URL
        static func usual(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Places {
            .init(claude: WeightReader.claudeConfigDirs(home: home), codex: WeightReader.codexHome(), gemini: home.appendingPathComponent(".gemini"))
        }
    }

    /// Programs that ask an agent for its limits by starting it in a folder of their own.
    static func isProbe(_ cwd: String) -> Bool { cwd.hasSuffix("/ClaudeProbe") }

    // MARK: - Reading

    /// Every conversation found. `before`: transcripts changed later are left alone, since the
    /// days they are about have been counted; the lists of prompts are short and read whole.
    static func talks(_ p: Places, before: TimeInterval = .infinity) -> [String: Talk] {
        var out: [String: Talk] = [:]
        func add(_ id: String, _ t: Talk) {
            guard !isProbe(t.cwd), !t.spans.isEmpty || !t.prompts.isEmpty else { return }
            if out[id] == nil { out[id] = t } else { out[id]!.join(t) }
        }
        for (id, t) in lists(p) { add(id, t) }
        let seen = OldTalks.Places(claude: p.claude.map { $0.appendingPathComponent("projects").resolvingSymlinksInPath() }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
                                   codex: p.codex, history: { [] })
        for f in OldTalks.files(seen) where f.changed < before {
            autoreleasepool {
                if f.agent == "claude" {
                    let r = WorkSpans.claude(file: f.url)
                    add(f.session, Talk(agent: "claude", cwd: folder(f.url), spans: r.spans, prompts: r.prompts))
                } else { add(f.session, codex(f.url)) }
            }
        }
        for f in chats(p.gemini) where f.changed < before { autoreleasepool { if let (id, t) = gemini(f.url, cwd: f.cwd) { add(id, t) } } }
        return out
    }

    /// The prompts each agent lists in one file for all its conversations.
    private static func lists(_ p: Places) -> [String: Talk] {
        var out: [String: Talk] = [:], seen = Set<String>()
        func add(_ agent: String, _ id: String, _ t: TimeInterval, _ cwd: String) {
            guard t > 1_600_000_000, seen.insert("\(id) \(t)").inserted else { return }
            var x = out[id] ?? Talk(agent: agent)
            x.prompts.append(t)
            if x.cwd.isEmpty { x.cwd = cwd }
            out[id] = x
        }
        for dir in p.claude {
            each(dir.appendingPathComponent("history.jsonl")) { o in
                guard let ms = (o["timestamp"] as? NSNumber)?.doubleValue else { return }
                let cwd = o["project"] as? String ?? ""
                // Older lines name no conversation: then it is that folder's on that day.
                add("claude", o["sessionId"] as? String ?? "claude \(cwd) \(Int(ms / 86_400_000))", ms / 1000, cwd)
            }
        }
        each(p.codex.appendingPathComponent("history.jsonl")) { o in
            guard let t = (o["ts"] as? NSNumber)?.doubleValue, let id = o["session_id"] as? String else { return }
            add("codex", "codex-" + id, t, "")
        }
        for dir in geminiFolders(p.gemini) {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("logs.json")), let l = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { continue }
            let cwd = geminiProject(dir)
            for o in l where o["type"] as? String == "user" {
                guard let id = o["sessionId"] as? String, let t = (o["timestamp"] as? String).flatMap(WeightReader.parseISO) else { continue }
                add("gemini", "gemini-" + id, t.timeIntervalSince1970, cwd)
            }
        }
        return out
    }

    private static func each(_ f: URL, _ body: ([String: Any]) -> Void) {
        _ = CostLedger.lines(in: f, from: 0) { l in if let o = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any] { body(o) } }
    }

    /// Where a transcript's conversation was, from its first lines.
    private static func folder(_ f: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: f) else { return "" }
        defer { try? h.close() }
        return (try? h.read(upToCount: 1 << 18)).flatMap { CostLedger.field($0, #""cwd":""#) } ?? ""
    }

    /// Steps with their times made into stretches: one begins with what the person asked, and
    /// a silence longer than `WorkSpans.maxGap` ends it.
    struct Steps {
        private(set) var spans: [WorkSpans.Span] = [], prompts: [TimeInterval] = []
        private var open: WorkSpans.Span?
        mutating func ask(_ t: TimeInterval) { end(); prompts.append(t); open = .init(start: t, end: t) }
        mutating func step(_ t: TimeInterval) {
            guard var s = open else { return }
            if t - s.end > WorkSpans.maxGap { end(); s = .init(start: t, end: t) }
            s.end = max(s.end, t); open = s
        }
        mutating func end() { if let s = open, s.end > s.start { spans.append(s) }; open = nil }
    }

    static func codex(_ f: URL) -> Talk {
        var t = Talk(agent: "codex"), s = Steps()
        let asked = Data(#""type":"user_message""#.utf8), meta = Data(#""type":"session_meta""#.utf8)
        _ = CostLedger.lines(in: f, from: 0) { l in
            // The line's own time stands first in it.
            guard let at = CostLedger.field(Data(l.prefix(200)), #""timestamp":""#).flatMap(WeightReader.parseISO)?.timeIntervalSince1970 else { return }
            if l.range(of: meta) != nil, t.cwd.isEmpty { t.cwd = CostLedger.field(l, #""cwd":""#) ?? "" }
            if l.range(of: asked) != nil { s.ask(at) } else { s.step(at) }
        }
        s.end()
        t.spans = WorkSpans.joined(s.spans); t.prompts = s.prompts
        return t
    }

    // MARK: Gemini

    private static func geminiFolders(_ home: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: home.appendingPathComponent("tmp"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }
    private static func geminiProject(_ dir: URL) -> String {
        let root = (try? String(contentsOf: dir.appendingPathComponent(".project_root"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Older folders are named by a hash, which names no project.
        return root ?? (dir.lastPathComponent.count >= 64 ? "" : dir.lastPathComponent)
    }
    private static func chats(_ home: URL) -> [(url: URL, cwd: String, changed: TimeInterval)] {
        geminiFolders(home).flatMap { dir -> [(url: URL, cwd: String, changed: TimeInterval)] in
            let l = (try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("chats"), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            guard !l.isEmpty else { return [] }
            let cwd = geminiProject(dir)
            return l.filter { $0.pathExtension == "json" }.map { ($0, cwd, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0) }
        }
    }
    /// Its hours only: which of its messages a person typed is what `logs.json` says.
    static func gemini(_ f: URL, cwd: String) -> (String, Talk)? {
        guard let d = try? Data(contentsOf: f), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let id = o["sessionId"] as? String, let l = o["messages"] as? [[String: Any]] else { return nil }
        var s = Steps()
        for m in l {
            guard let at = (m["timestamp"] as? String).flatMap(WeightReader.parseISO)?.timeIntervalSince1970 else { continue }
            if m["type"] as? String == "user" { s.ask(at) } else { s.step(at) }
        }
        s.end()
        return ("gemini-" + id, Talk(agent: "gemini", cwd: cwd, spans: WorkSpans.joined(s.spans)))
    }

    // MARK: - Days

    /// The days the conversations were on, up to `end`. `skip`: days not wanted. Pure.
    static func days(_ talks: [String: Talk], skip: Set<String> = [], until end: TimeInterval, calendar: Calendar = .current) -> [DayLog.Day] {
        // By day once, and not every conversation for every day.
        var on: [String: [String]] = [:], starts: [String: TimeInterval] = [:]
        func note(_ t: TimeInterval, _ id: String) {
            guard t <= end else { return }
            let k = DayLog.key(t, calendar)
            guard !skip.contains(k) else { return }
            if starts[k] == nil { starts[k] = calendar.startOfDay(for: Date(timeIntervalSince1970: t)).timeIntervalSince1970 }
            if on[k]?.last != id { on[k, default: []].append(id) }
        }
        for (id, t) in talks.sorted(by: { $0.key < $1.key }) {
            t.prompts.forEach { note($0, id) }
            for s in t.spans {
                var day = s.start
                while day <= s.end {
                    note(day, id)
                    guard let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date(timeIntervalSince1970: day))) else { break }
                    day = next.timeIntervalSince1970
                }
            }
        }
        return on.map { k, ids in
            let start = starts[k]!, next = calendar.date(byAdding: .day, value: 1, to: Date(timeIntervalSince1970: start))?.timeIntervalSince1970 ?? start + 86_400
            let here = Set(ids), stop = min(next - 0.001, end)
            let timed = here.compactMap { id -> HistoryStore.Record? in
                guard let t = talks[id], !t.spans.isEmpty else { return nil }
                return HistoryStore.Record(agent: t.agent, sessionId: id, project: t.project, cwd: t.cwd, spans: t.spans, endedAt: t.last)
            }.sorted { ($0.endedAt, $0.sessionId) < ($1.endedAt, $1.sessionId) }
            var d = DayLog.compute(dayStart: start, dayEnd: stop, history: timed, ledger: [], calendar: calendar)
            d.fromLogs = true
            // Nobody was there to see when they were left to themselves.
            d.handsOff = 0; d.handsOffAt = 0; d.handsOffAway = 0; d.handsOffOf = 0
            d.sessions = 0
            for id in d.agents.keys { d.agents[id]!.sessions = 0 }
            for id in here {
                guard let t = talks[id] else { continue }
                d.prompts += t.prompts.count { $0 >= start && $0 <= stop }
                var a = d.agents[t.agent] ?? .init()
                // Once, on the day it was last heard from. What a script ran and nobody wrote
                // to was work, and no conversation.
                if !t.prompts.isEmpty, t.last >= start, t.last <= stop { d.sessions += 1; a.sessions += 1 }
                d.agents[t.agent] = a
                if !t.project.isEmpty { d.projects[t.project, default: 0] += 0 }
            }
            return d
        }.sorted { $0.day < $1.day }
    }

    // MARK: - Once in a while

    private struct Book: Codable { var v = 1; var at: Double; var folders: [String] }
    static var url: URL { AgentBarHome.url("past.json") }
    private static func book(_ url: URL) -> Book? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Book.self, from: $0) } }

    /// The folders of the conversations found, for their commits.
    static func folders(url: URL = url) -> [String] { book(url)?.folders ?? [] }

    /// Looks through the logs the first time, and after that once a week for days AgentBar was
    /// not running on. Blocking, for minutes where there is much: on a queue of low priority.
    /// True when it looked.
    @discardableResult
    static func bringIn(days file: URL = DayLog.fileURL, book at: URL = url, places: Places? = nil, now: TimeInterval = Date().timeIntervalSince1970,
                        calendar: Calendar = .current) -> Bool {
        // A second copy beside the installed one, and a test, know nothing of the person's agents.
        guard places != nil || !AgentBarHome.isSandbox else { return false }
        let old = book(at)
        if let old, old.v == Book(at: 0, folders: []).v, now - old.at < 7 * 86_400 { return false }
        let p = places ?? .usual()
        // The day that is still going on is AgentBar's own.
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
        let counted = DayLog.read(url: file).filter { !$0.fromLogs }
        // Transcripts from after it began to count tell nothing new.
        let found = talks(p, before: (counted.first?.start).map { $0 + 2 * 86_400 } ?? .infinity)
        DayLog.add(past: days(found, skip: Set(counted.map(\.day)), until: today - 0.001, calendar: calendar), url: file)
        let folders = Set((old?.folders ?? []) + found.values.map(\.cwd).filter { $0.hasPrefix("/") }).sorted()
        guard let d = try? JSONEncoder().encode(Book(at: now, folders: folders)) else { return true }
        try? d.write(to: at, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: at.path)
        return true
    }
}

private extension HistoryStore.Record {
    /// One known only from its log.
    init(agent: String, sessionId: String, project: String, cwd: String, spans: [WorkSpans.Span], endedAt: TimeInterval) {
        self.agent = agent; self.sessionId = sessionId; self.project = project; self.cwd = cwd
        label = ""; prompt = ""; model = ""; state = "done"; decayed = false
        startedAt = spans.first?.start ?? endedAt; self.endedAt = endedAt; self.spans = spans
    }
}

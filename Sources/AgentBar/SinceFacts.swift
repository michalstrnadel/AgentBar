import Foundation

/// The facts behind "since last time" (`LinkSince`): who was done, went wrong or waits is
/// `AwayReport`'s own count, so the phone and **While You Were Away…** say the same. What
/// each was about and how its tests ended is read from the end of its transcript, on this
/// Mac, when somebody asks.
enum SinceFacts {
    /// So many are described; the rest are counted.
    static let most = 40
    /// History is kept for a month.
    static let longest: TimeInterval = 30 * 86_400

    /// What the live rows and requests say, taken on the main queue.
    struct Now {
        var sessions: [Session] = []
        var requests: [ApprovalRequest] = []
        var pulls: [String: LinkPull] = [:]
    }

    /// Blocking. `read` finds one's transcript and what its end says.
    static func make(_ report: AwayReport, now: Now, oldTalks: Bool = false,
                     read: (AwayReport.Row, TimeInterval) -> TaskFacts = TaskFacts.read) -> LinkSince {
        var out = LinkSince(since: report.since, until: report.until)
        let live = Dictionary(now.sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (n, r) in report.rows.enumerated() {
            let s = live[r.sessionId], stuck = s?.stuck
            guard r.outcome != .working || stuck != nil else { continue }
            let facts = n < most ? read(r, report.since) : TaskFacts()
            var i = LinkSince.Item(id: r.sessionId, part: .done, task: facts.title ?? short(s?.prompt ?? r.subject.prompt), agent: r.agent,
                                   agentName: r.agentDisplayName, project: r.project.isEmpty ? (r.cwd as NSString).lastPathComponent : r.project, at: r.at)
            switch r.outcome {
            case .waiting:
                i.part = .waits
                i.fact = now.requests.first { $0.sessionId == r.sessionId }.map { PhoneSnapshot.ask($0, project: "").kind.wants() }
            case .failed: i.part = .wrong; i.fact = "stopped with an error"
            case .working: i.part = .wrong; i.fact = stuck.map { "goes in circles: \($0.text.prefix(1).lowercased() + $0.text.dropFirst())" }
            case .done, .ended:
                if let t = facts.tests, t.failed > 0 {
                    i.part = .wrong
                    i.fact = t.failed == t.ran ? "ended with \(t.ran == 1 ? "its test" : "all \(t.ran) tests") failing" : "ended with \(t.failed) of \(t.ran) tests failing"
                } else if let t = facts.tests { i.fact = t.ran == 1 ? "its test passed" : "all \(t.ran) tests passed" }
                else if let p = now.pulls[r.sessionId] { i.fact = "\(p.name) is \(p.failing ? "open and its checks fail" : p.state == "draft" ? "a draft" : p.state)" }
                else if let c = r.change { i.fact = "\(c.files) \(c.files == 1 ? "file" : "files") changed" }
            }
            i.files = r.change?.files
            if oldTalks { i.old = facts.old(r, i) }
            switch i.part {
            case .done: out.done += 1; out.files += r.change?.files ?? 0
            case .wrong: out.wrong += 1
            case .waits: out.waits += 1
            }
            if n < most { out.items.append(i) }
        }
        return out
    }

    /// A prompt as a name: its first line, or nothing where that says nothing.
    static func short(_ prompt: String) -> String {
        guard let line = prompt.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }),
              !line.hasPrefix("/"), !line.hasPrefix("<") else { return "" }
        return name(line)
    }

    /// Secrets covered, on one line, cut between words.
    static func name(_ raw: String, most n: Int = 48) -> String {
        var t = PhoneTalk.text(raw, limit: 300, covered: true).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: "")
        while let c = t.last, ".:,;".contains(c) { t.removeLast() }
        guard t.count > n else { return t }
        let cut = t.prefix(n - 1)
        let whole = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return (whole.count > n / 2 ? whole : cut) + "…"
    }
}

/// What the end of a transcript says about the work: its title and how the last test run went.
struct TaskFacts: Equatable {
    struct Tests: Equatable { var ran: Int; var failed: Int }
    /// Claude Code names its conversations itself.
    var title: String?
    var tests: Tests?
    var file: URL?

    static let tail = 1_048_576

    static func read(_ r: AwayReport.Row, since: TimeInterval) -> TaskFacts {
        let url: URL?
        switch r.agent {
        case "claude": url = WeightReader.transcript(sessionId: r.sessionId, cwd: r.cwd)
        case "codex": url = WeightReader.rollout(id: r.sessionId.hasPrefix("codex-") ? String(r.sessionId.dropFirst(6)) : r.sessionId)
        default: return TaskFacts()
        }
        guard let url, let h = try? FileHandle(forReadingFrom: url) else { return TaskFacts() }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > UInt64(tail) ? size - UInt64(tail) : 0)
        var f = of((try? h.read(upToCount: tail)) ?? Data(), codex: r.agent == "codex", since: since)
        f.file = url
        return f
    }

    /// Where to read it when it is no longer on the list.
    func old(_ r: AwayReport.Row, _ i: LinkSince.Item) -> LinkOldHit? {
        guard let file, !r.subject.isLive else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? UInt64 ?? 0
        return LinkOldHit(id: OldTalks.id(file.path), agent: r.agent, agentName: i.agentName, project: i.project, ts: r.at, line: i.task, mine: true, at: size)
    }

    /// Pure, over the lines of a transcript's end. Only runs after `since` count.
    static func of(_ data: Data, codex: Bool, since: TimeInterval) -> TaskFacts {
        var f = TaskFacts()
        let title = Data("\"ai-title\"".utf8), result = Data((codex ? "_call_output\"" : "\"tool_result\"").utf8), word = Data("test".utf8), word2 = Data("passed".utf8)
        for line in data.split(separator: UInt8(ascii: "\n")) {
            let isTitle = !codex && line.count < 4_000 && line.range(of: title) != nil
            guard isTitle || line.range(of: result) != nil && (line.range(of: word) != nil || line.range(of: word2) != nil),
                  line.count <= StuckTurn.longestLine, let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if isTitle, o["type"] as? String == "ai-title" {
                if let t = (o["aiTitle"] as? String).map({ SinceFacts.name($0) }), !t.isEmpty { f.title = t }
                continue
            }
            guard (o["timestamp"] as? String).flatMap(WeightReader.parseISO).map({ $0.timeIntervalSince1970 >= since }) ?? false else { continue }
            if let t = Tests.of(String(words(o).suffix(StuckTurn.resultChars))) { f.tests = t }
        }
        return f
    }

    private static func words(_ o: [String: Any]) -> String {
        func flat(_ c: Any?) -> String { c as? String ?? (c as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n") }
        if let p = o["payload"] as? [String: Any] { return flat(p["output"]) }
        let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        return blocks.filter { $0["type"] as? String == "tool_result" }.map { flat($0["content"]) }.joined(separator: "\n")
    }
}

extension TaskFacts.Tests {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: .anchorsMatchLines) }
    private static let xctest = rx(#"Executed (\d+) tests?, with (?:\d+ tests? skipped and )?(\d+) failures?"#)
    private static let swift = rx(#"Test run with (\d+) tests? (?:in \d+ suites? )?(passed|failed) after"#)
    private static let jest = rx(#"^\s*Tests:?\s+(?=[^\n]*\d+ (?:passed|failed))[^\n]*$"#)
    private static let pytest = rx(#"^=+ (?=[^\n]*\d+ (?:passed|failed))[^\n]* in [\d.:]+ ?s[^\n]*=+$"#)
    private static let cargo = rx(#"^test result: (?:ok|FAILED)\. (\d+) passed; (\d+) failed"#)
    private static let nodePass = rx(#"^(?:#|ℹ) pass (\d+)$"#), nodeFail = rx(#"^(?:#|ℹ) fail (\d+)$"#)
    private static let passed = rx(#"(\d+) passed"#), failed = rx(#"(\d+) failed"#)

    /// What a runner's own summary says. Nil where there is none, or it ran nothing: a run
    /// that says nothing about itself is not guessed at.
    static func of(_ raw: String) -> Self? {
        guard raw.contains("passed") || raw.contains("failed") || raw.contains("Executed") || raw.contains("pass ") else { return nil }
        let text = LiveFeed.stripANSI(raw), ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        func hits(_ r: NSRegularExpression) -> [NSTextCheckingResult] { r.matches(in: text, range: all) }
        func n(_ m: NSTextCheckingResult, _ i: Int) -> Int { Int(ns.substring(with: m.range(at: i))) ?? 0 }
        func first(_ r: NSRegularExpression, _ s: String) -> Int { r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)).map { Int((s as NSString).substring(with: $0.range(at: 1))) ?? 0 } ?? 0 }
        var ran = 0, bad = 0
        // XCTest and Swift Testing report side by side; the last line of each is the whole.
        if let m = hits(xctest).last { ran += n(m, 1); bad += n(m, 2) }
        if let m = hits(swift).last {
            ran += n(m, 1)
            if ns.substring(with: m.range(at: 2)) == "failed" { bad += max(1, StuckTurn.failedTests(text).count) }
        }
        if ran == 0, let m = hits(jest).last ?? hits(pytest).last {
            let line = ns.substring(with: m.range); bad = first(failed, line); ran = bad + first(passed, line)
        }
        if ran == 0 { for m in hits(cargo) { ran += n(m, 1) + n(m, 2); bad += n(m, 2) } }
        if ran == 0, let m = hits(nodePass).last { bad = hits(nodeFail).last.map { n($0, 1) } ?? 0; ran = n(m, 1) + bad }
        return ran > 0 ? Self(ran: ran, failed: min(bad, ran)) : nil
    }
}

extension PhoneHub {
    /// Answers `wantSince`: what happened on this Mac since this phone last looked.
    static func since(_ from: Double, sessions: [Session], requests: [ApprovalRequest], done: @escaping (LinkSince) -> Void) {
        let t = Date().timeIntervalSince1970
        guard from.isFinite, from > 0, from < t else { done(LinkSince(since: t, until: t)); return }
        var now = SinceFacts.Now(sessions: sessions, requests: requests)
        for s in sessions { now.pulls[s.id] = PullRequests.shared.pull(for: s) }
        let live = sessions.map(AwayReport.Live.init), talks = PhoneFind.allowed()
        DispatchQueue.global(qos: .userInitiated).async {
            let report = AwayReport.make(since: max(from, t - SinceFacts.longest), until: t, history: HistoryStore.read(), live: live, ledger: [])
            let facts = SinceFacts.make(report, now: now, oldTalks: talks)
            DispatchQueue.main.async { done(facts) }
        }
    }
}

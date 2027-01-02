import Foundation
import Testing
@testable import AgentBar

/// What falls off a journal is moved, and only the person's own setting deletes anything.
@Suite struct ArchiveTests {
    private let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-archive-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private let now: TimeInterval = 1_798_880_000   // 2 January 2027
    private func session(_ id: String, _ age: Double) -> String { #"{"agent":"codex","sessionId":"\#(id)","state":"done","endedAt":\#(Int(now - age * 86_400))}"# }

    @Test func anOldSessionIsMovedAndStillFound() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.jsonl")
        try [session("old", 400), session("month", 31), session("new", 1)].joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        HistoryStore.prune(url: url, now: now)
        #expect(HistoryStore.read(url: url).map(\.sessionId) == ["new"])
        #expect(HistoryStore.everything(url: url).map(\.sessionId) == ["old", "month", "new"])
        #expect(Archive.files(of: url).map(\.lastPathComponent) == ["history-2025.jsonl", "history-2026.jsonl"])
        let mode = try FileManager.default.attributesOfItem(atPath: Archive.files(of: url)[0].path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // It went on: once, with the newer end.
        try (session("new", 1) + "\n" + session("old", 0.5) + "\n").write(to: url, atomically: true, encoding: .utf8)
        let all = HistoryStore.everything(url: url)
        #expect(all.count == 3 && all.first { $0.sessionId == "old" }?.endedAt == now - 43_200)
    }

    @Test func whatCannotBePutAwayStaysInTheJournal() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.jsonl")
        try (session("old", 40) + "\n").write(to: url, atomically: true, encoding: .utf8)
        // A file where the folder has to be.
        try Data().write(to: dir.appendingPathComponent("archive"))
        HistoryStore.prune(url: url, now: now)
        #expect(HistoryStore.read(url: url).map(\.sessionId) == ["old"])
    }

    @Test func decisionsKeepTheirLineAndTheirSeal() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("decisions.jsonl")
        func row(_ age: Double) -> DecisionLedger.Record { var r = DecisionLedger.Record(); r.ts = now - age * 86_400; r.agent = "claude"; r.tool = "Bash"; r.shape = "bash:ls"; r.decision = "allow"; r.via = "app"; return r }
        DecisionLedger.append([row(40), row(39), row(1)], to: url)
        let before = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        DecisionLedger.prune(url: url, now: now)
        #expect(DecisionLedger.read(url: url).count == 1 && DecisionLedger.everything(url: url).count == 3)
        let kept = Archive.lines(of: url).map { String(decoding: $0, as: UTF8.self) }
        #expect(kept.count == 2 && kept.allSatisfy(before.contains))
        Archive.forget(url)
        #expect(DecisionLedger.everything(url: url).count == 1)
    }

    /// A crash between the two writes moves a line again.
    @Test func movedTwiceIsOnce() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.jsonl"), l = [Archive.Line(ts: now - 9e6, bytes: Data(session("a", 104).utf8))]
        #expect(Archive.add(l, of: url, now: now) && Archive.add(l, of: url, now: now))
        #expect(Archive.lines(of: url).count == 1)
    }

    @Test func everythingStaysUntilThePersonSaysLess() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.jsonl"), days = dir.appendingPathComponent("days.jsonl")
        let lines = [800.0, 200, 40].map { Archive.Line(ts: now - $0 * 86_400, bytes: Data(session("s\(Int($0))", $0).utf8)) }
        #expect(Archive.add(lines, of: url, now: now))
        try "a day".write(to: days, atomically: true, encoding: .utf8)
        #expect(Keep.days(in: dir) == nil)
        Archive.trim(in: dir, now: now)
        #expect(Archive.lines(of: url).count == 3)
        Keep.set(365, in: dir); Archive.trim(in: dir, now: now)
        #expect(Archive.lines(of: url).count == 2 && Archive.files(of: url).count == 1)
        // What is too old is not written in the first place, and the journal may let it go.
        #expect(Archive.add([lines[0]], of: url, now: now) && Archive.lines(of: url).count == 2)
        // The journals have thirty days of their own.
        Keep.set(1, in: dir); #expect(Keep.days(in: dir) == 30)
        Keep.set(nil, in: dir); #expect(Keep.days(in: dir) == nil)
        #expect(try String(contentsOf: days, encoding: .utf8) == "a day")
    }

    @Test func oldLimitsAndStretchesAwakeAreMovedToo() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("awake.jsonl")
        func s(_ id: String, _ age: Double) -> String { #"{"id":"\#(id)","start":\#(now - age * 86_400 - 60),"end":\#(now - age * 86_400),"kind":"manual"}"# }
        let kind = AwakeLog.Stretch(jsonLine: s("x", 1)) != nil
        try (s("old", 50) + "\n" + s("new", 1) + "\n").write(to: url, atomically: true, encoding: .utf8)
        guard kind else { return }
        AwakeLog.prune(url: url, now: Date(timeIntervalSince1970: now))
        #expect(AwakeLog.read(url: url).map(\.id) == ["new"] && Archive.lines(of: url).count == 1)
    }
}

/// The days from before AgentBar, out of the agents' own logs.
@Suite struct PastWorkTests {
    private let home: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-past-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }()
    private func at(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0, year: Int = 2026) -> TimeInterval { calendar.date(from: DateComponents(year: year, month: m, day: d, hour: h, minute: min))!.timeIntervalSince1970 }
    private func iso(_ t: TimeInterval) -> String { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.string(from: Date(timeIntervalSince1970: t)) }
    private func put(_ path: String, _ lines: [String]) throws {
        let f = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: f, atomically: true, encoding: .utf8)
        // Left alone since, as an old log is.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: at(3, 6, 16))], ofItemAtPath: f.path)
    }
    private var places: PastWork.Places { .init(claude: [home.appendingPathComponent(".claude")], codex: home.appendingPathComponent(".codex"), gemini: home.appendingPathComponent(".gemini")) }

    private func fill() throws {
        func typed(_ t: TimeInterval, _ id: String, _ p: String) -> String { #"{"display":"secret words","timestamp":\#(Int(t * 1000)),"project":"\#(p)","sessionId":"\#(id)"}"# }
        try put(".claude/history.jsonl", [typed(at(3, 2, 9), "c1", "/Users/me/src/api"), typed(at(3, 2, 10), "c1", "/Users/me/src/api"), typed(at(3, 3, 8), "c1", "/Users/me/src/api"),
                                          typed(at(3, 2, 11), "p1", "/Users/me/Library/Application Support/CodexBar/ClaudeProbe"), "{torn"])
        try put(".claude/projects/-Users-me-src-web/c2.jsonl", [
            #"{"type":"user","cwd":"/Users/me/src/web","message":{"role":"user","content":"go"},"timestamp":"\#(iso(at(4, 1, 12)))"}"#,
            #"{"type":"assistant","message":{"content":[]},"timestamp":"\#(iso(at(4, 1, 12, 4)))"}"#])
        try put(".codex/sessions/2026/03/05/rollout-2026-03-05T10-00-00-00000000-0000-0000-0000-000000000001.jsonl", [
            #"{"timestamp":"\#(iso(at(3, 5, 10)))","type":"session_meta","payload":{"type":"session_meta","cwd":"/Users/me/src/api"}}"#,
            #"{"timestamp":"\#(iso(at(3, 5, 10, 1)))","type":"event_msg","payload":{"type":"user_message"}}"#,
            #"{"timestamp":"\#(iso(at(3, 5, 10, 3)))","type":"response_item","payload":{"type":"reasoning"}}"#,
            #"{"timestamp":"\#(iso(at(3, 5, 11)))","type":"response_item","payload":{"type":"message"}}"#])
        try put(".gemini/tmp/docs/logs.json", [#"[{"sessionId":"g1","messageId":0,"type":"user","message":"secret","timestamp":"\#(iso(at(3, 6, 9)))"}]"#])
        for (id, h) in [("g1", 9), ("run", 15)] {
            try put(".gemini/tmp/docs/chats/session-\(id).json", [#"{"sessionId":"\#(id)","messages":[{"type":"user","timestamp":"\#(iso(at(3, 6, h)))"},{"type":"gemini","timestamp":"\#(iso(at(3, 6, h, 2)))"}]}"#])
        }
    }

    @Test func theLogsSayWhatTheyKnowAndNoMore() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try fill()
        let days = PastWork.days(PastWork.talks(places), until: at(12, 31, 0), calendar: calendar), by = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        #expect(days.map(\.day) == ["2026-03-02", "2026-03-03", "2026-03-05", "2026-03-06", "2026-04-01"] && days.allSatisfy(\.fromLogs))
        // Prompts on their days, the conversation on its last; no hours, since nothing says them.
        let second = try #require(by["2026-03-02"]), third = try #require(by["2026-03-03"])
        #expect(second.prompts == 2 && second.sessions == 0 && second.agentSeconds == 0 && second.projects == ["api": 0] && !second.isEmpty)
        #expect(third.prompts == 1 && third.sessions == 1 && third.agents["claude"]?.sessions == 1)
        // The hour of silence is no work.
        #expect(by["2026-03-05"]?.agentSeconds == 120 && by["2026-03-05"]?.projects["api"] == 120 && by["2026-03-05"]?.agents["codex"]?.sessions == 1)
        // A run nobody wrote to is work and no conversation.
        #expect(by["2026-03-06"]?.agentSeconds == 240 && by["2026-03-06"]?.sessions == 1 && by["2026-03-06"]?.prompts == 1)
        #expect(by["2026-04-01"]?.agentSeconds == 240 && by["2026-04-01"]?.projects["web"] == 240)
        // None of what was typed, and no path, is written down.
        for d in days { let l = String(decoding: try JSONSerialization.data(withJSONObject: d.json), as: UTF8.self); #expect(!l.contains("secret") && !l.contains("Users")); #expect(DayLog.Day(jsonLine: l) == d) }
    }

    @Test func aDayAgentBarCountedIsNeverTouched() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try fill()
        let file = home.appendingPathComponent("days.jsonl"), book = home.appendingPathComponent("past.json")
        var own = DayLog.Day(day: "2026-03-05", start: at(3, 5, 0)); own.sessions = 1; own.agentSeconds = 60
        DayLog.write([own], url: file)
        #expect(PastWork.bringIn(days: file, book: book, places: places, now: at(1, 2, 12, year: 2027), calendar: calendar))
        let days = DayLog.read(url: file)
        #expect(days.count == 5 && days.first { $0.day == "2026-03-05" } == own)
        #expect(PastWork.folders(url: book).contains("/Users/me/src/api") && !PastWork.folders(url: book).contains { $0.contains("ClaudeProbe") })
        // Not again the same week; and later, with the transcripts gone, nothing is lost.
        #expect(!PastWork.bringIn(days: file, book: book, places: places, now: at(1, 3, 12, year: 2027), calendar: calendar))
        try FileManager.default.removeItem(at: home.appendingPathComponent(".gemini/tmp/docs/chats"))
        #expect(PastWork.bringIn(days: file, book: book, places: places, now: at(1, 20, 12, year: 2027), calendar: calendar))
        #expect(DayLog.read(url: file) == days)
    }

    @Test func aYearSaysFromWhenItsHoursAreWhole() {
        func day(_ m: Int, _ d: Int, logs: Bool) -> DayLog.Day { var x = DayLog.Day(day: DayLog.key(at(m, d, 0), calendar), start: at(m, d, 0)); x.sessions = 1; x.prompts = 3; x.agentSeconds = logs ? 0 : 600; x.fromLogs = logs; return x }
        let now = at(1, 2, 12, year: 2027)
        let w = Wrapped.make(days: [day(2, 1, logs: true), day(11, 4, logs: false)], span: .year(2026), now: now, calendar: calendar)
        #expect(w.partlyUntil == at(11, 4, 0) && w.activeDays == 2 && w.prompts == 6 && w.spanLine.contains("since") && !w.allFromLogs)
        #expect(PhoneSnapshot.year(w, calendar: calendar).partlyUntil == at(11, 4, 0))
        let old = Wrapped.make(days: [day(2, 1, logs: true)], span: .year(2026), now: now, calendar: calendar)
        #expect(old.allFromLogs && old.spanLine == "2026 · from old logs" && !old.persona.reason.contains("agent time"))
        #expect(Wrapped.make(days: [day(11, 4, logs: false)], span: .year(2026), now: now, calendar: calendar).partlyUntil == nil)
    }
}

@Suite struct NetLoadTests {
    @Test func onlyRealPortsCount() {
        #expect(["en0", "en12"].allSatisfy(NetLoad.counts) && !["en", "lo0", "utun3", "bridge0", "awdl0", "enx"].contains(where: NetLoad.counts))
    }
    @Test func thePaceIsTheDifference() {
        let p = NetLoad.pace(from: .init(down: 1_000, up: 50), to: .init(down: 11_000, up: 150), seconds: 5)
        #expect(p?.down == 2_000 && p?.up == 20)
        #expect(NetLoad.pace(from: .init(down: 9, up: 9), to: .init(down: 1, up: 9), seconds: 5) == nil)
        #expect(NetLoad.sums() != nil)
    }
}

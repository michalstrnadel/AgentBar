import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import AgentBar

/// AgentBar Wrapped and Agent Arena: the day lines a year is made of, the sums, the
/// honesty about how much of the year there is, the arena's threshold, the link,
/// and the files that leave the Mac.
@Suite struct WrappedTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Prague")!
        return c
    }

    private func at(_ h: Int, _ m: Int = 0, day: Int = 7, month: Int = 10) -> TimeInterval {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m))!
            .timeIntervalSince1970
    }

    private func record(_ agent: String, _ project: String, id: String = UUID().uuidString,
                        spans: [(TimeInterval, TimeInterval)], state: String = "done",
                        decayed: Bool = false, cost: Double? = nil) -> HistoryStore.Record {
        let list = spans.map { "[\(Int($0.0)),\(Int($0.1))]" }.joined(separator: ",")
        let from = spans.first?.0 ?? 0, to = spans.last?.1 ?? 0
        let line = #"{"agent":"\#(agent)","sessionId":"\#(id)","project":"\#(project)","cwd":"/secret/path/\#(project)","prompt":"do the secret thing","startedAt":\#(Int(from)),"endedAt":\#(Int(to)),"state":"\#(state)","decayed":\#(decayed),"spans":[\#(list)]}"#
        var r = HistoryStore.Record(jsonLine: line)!
        r.costUsd = cost
        return r
    }

    private func decision(_ ts: TimeInterval, waited: TimeInterval, session: String, decision: String = "allow",
                          via: String = "app") -> DecisionLedger.Record {
        var r = DecisionLedger.Record()
        r.ts = ts; r.waited = waited; r.via = via; r.decision = decision; r.sessionId = session
        r.shape = "bash:rm"; r.display = "Bash: rm -rf /secret"
        return r
    }

    private func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("wrapped-\(name)-\(UUID().uuidString)")
    }

    // MARK: - A day

    @Test func aDayAddsUpPerAgent() {
        let c = record("claude", "AgentBar", id: "c1",
                       spans: [(at(9), at(9, 10)), (at(9, 20), at(9, 22)), (at(10), at(10, 0) + 3)], cost: 2.5)
        let x = record("codex", "api", id: "x1", spans: [(at(14), at(15))], state: "error")
        let d = record("codex", "api", id: "x2", spans: [(at(16), at(16, 30))], state: "error", decayed: true)
        // A request asked at 9:22:30 — just after the second stretch — that waited 30 s.
        let ledger = [decision(at(9, 23), waited: 30, session: "c1"),
                      decision(at(11), waited: 4, session: "c1", decision: "deny"),
                      decision(at(12), waited: 0, session: "c1", via: "rule")]
        let day = DayLog.compute(dayStart: at(0), dayEnd: at(23, 59), history: [c, x, d], ledger: ledger,
                                 calendar: calendar)
        #expect(day.day == "2026-10-07")
        #expect(day.sessions == 3)
        let claude = day.agents["claude"]!
        // A 3-second stretch is a flicker, not a turn.
        #expect(claude.turns == [600, 120])
        #expect(claude.waitedTurns == 1)
        #expect(claude.cost == 2.5 && claude.costSessions == 1 && claude.costSeconds == 723)
        #expect(day.agents["codex"]!.errors == 1, "a decayed ending is not the agent's own error")
        #expect(day.agents["codex"]!.turns == [3_600, 1_800])
        #expect(day.answered == 2 && day.allowed == 1 && day.denied == 1 && day.byRules == 1)
        #expect(day.waits == [30, 4])
        #expect(day.projects == ["AgentBar": 723, "api": 5_400])
    }

    @Test func aDayLineCarriesNoWordsAndRoundTrips() throws {
        let c = record("claude", "AgentBar", id: "c1", spans: [(at(9), at(10))], cost: 1.25)
        let day = DayLog.compute(dayStart: at(0), dayEnd: at(23, 59), history: [c],
                                 ledger: [decision(at(9, 30), waited: 12, session: "c1")], calendar: calendar)
        let data = try JSONSerialization.data(withJSONObject: day.json, options: [.sortedKeys])
        let line = String(decoding: data, as: UTF8.self)
        for secret in ["secret", "/secret", "c1", "rm", "do the"] {
            #expect(!line.contains(secret), "\(secret) in \(line)")
        }
        #expect(DayLog.Day(jsonLine: line) == day)
        #expect(DayLog.Day(jsonLine: "{\"day\":\"x\"}") == nil)
    }

    // MARK: - The file

    @Test func onlyWholeDaysAreDueAndOldOnesStay() {
        let now = at(15, day: 31)
        // Thirty days back from 31 Oct 15:00 is 1 Oct 15:00: 1 Oct is only partly
        // covered, so the first due day is 2 Oct.
        let due = DayLog.due(existing: [], now: now, calendar: calendar)
        #expect(due.first == at(0, day: 2))
        #expect(due.last == at(0, day: 31))
        #expect(due.count == 30)
        // A day already written stays written, except yesterday and today.
        let have: Set<String> = ["2026-10-10", "2026-10-30", "2026-10-31"]
        let again = DayLog.due(existing: have, now: now, calendar: calendar).map { DayLog.key($0, calendar) }
        #expect(!again.contains("2026-10-10"))
        #expect(again.contains("2026-10-30") && again.contains("2026-10-31"))
    }

    @Test func refreshWritesBackfillsAndKeepsThePast() throws {
        let url = tempURL("days").appendingPathExtension("jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        // A day from long ago that the journals no longer hold.
        var old = DayLog.Day(day: "2026-03-03", start: at(0, day: 3, month: 3))
        old.sessions = 2
        old.agentSeconds = 7_200
        DayLog.write([old], url: url)

        let now = at(18, day: 31)
        let history = [record("claude", "AgentBar", spans: [(at(9, day: 20), at(11, day: 20))]),
                       record("gemini", "web", spans: [(at(9, day: 31), at(9, 30, day: 31))])]
        let days = DayLog.refresh(url: url, now: now, calendar: calendar, history: history, ledger: [],
                                  transcripts: { _ in nil })
        #expect(days.map(\.day) == ["2026-03-03", "2026-10-20", "2026-10-31"], "empty days are not written")
        #expect(DayLog.read(url: url) == days)
        // Nothing new: the file is read, and the same days come back.
        let again = DayLog.refresh(url: url, now: now, calendar: calendar, history: history, ledger: [],
                                   transcripts: { _ in nil })
        #expect(again == days)
    }

    @Test func workCountsOnTheDayItWasDone() {
        let long = record("claude", "AgentBar", id: "long",
                          spans: [(at(9, day: 5), at(11, day: 5)), (at(23, day: 5), at(1, day: 6)), (at(10, day: 7), at(11, day: 7))],
                          state: "error", cost: 9)
        let short = record("codex", "api", id: "short", spans: [(at(10, day: 6), at(10, 30, day: 6))])
        let now = at(20, day: 7)
        let read = WorkSpans.Read(spans: long.spans!, prompts: [at(9, day: 5), at(23, day: 5), at(10, day: 7)])
        let days = DayLog.days(from: at(0, day: 5), to: now, history: [long, short], ledger: [], work: ["long": read], calendar: calendar)
        #expect(days.map { Int($0.agentSeconds.rounded()) } == [10_800, 5_400, 3_600])
        #expect(days.map(\.sessions) == [0, 1, 1] && days.map(\.timed) == [0, 1, 1] && days.map(\.failed) == [0, 0, 1])
        #expect(days.map(\.prompts) == [2, 0, 1])
        #expect(days.allSatisfy { !$0.isEmpty }, "a day of work nobody finished is a day")
        #expect(days[0].agents["claude"]!.sessions == 0 && days[0].agents["claude"]!.turns == [7_200, 3_600])
        #expect(days.map { $0.agents["claude"]!.errors } == [0, 0, 1])
        #expect(days.map { $0.agents["claude"]!.costSessions } == [0, 0, 1])

        // The week and the year are made of the same hours.
        let week = DayWrap.make(.week, history: [long, short], ledger: [], work: ["long": read], now: now, calendar: calendar)
        let year = Wrapped.make(days: days, now: now, calendar: calendar)
        #expect(abs(week.agentSeconds - year.agentSeconds) < 1 && week.sessions == year.sessions && week.prompts == year.prompts)
        #expect(year.sessions == 2 && year.activeDays == 3 && year.failed == 1)
    }

    @Test func daysWrittenShortArePutRightOnce() throws {
        let url = tempURL("repair").appendingPathExtension("jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        func line(_ d: Int, _ month: Int, _ seconds: Double, _ v: Int) -> DayLog.Day {
            var x = DayLog.Day(day: String(format: "2026-%02d-%02d", month, d), start: at(0, day: d, month: month))
            x.version = v; x.agentSeconds = seconds; x.sessions = 1
            return x
        }
        // Before the journals; short; with more in it than can be read today; and right.
        DayLog.write([line(3, 3, 7_200, 1), line(20, 10, 60, 1), line(21, 10, 9_000, 1), line(22, 10, 60, 2)], url: url)
        let history = [record("claude", "a", id: "a", spans: [(at(9, day: 20), at(10, day: 20)), (at(9, day: 21), at(10, day: 21)),
                                                              (at(9, day: 22), at(10, day: 22)), (at(9, day: 25), at(10, day: 25))])]
        var looks = 0
        func refresh(_ h: [HistoryStore.Record]) -> [String: Int] {
            looks = 0
            let days = DayLog.refresh(url: url, now: at(18, day: 31), calendar: calendar, history: h, ledger: [],
                                      transcripts: { _ in looks += 1; return nil })
            return Dictionary(uniqueKeysWithValues: days.map { ($0.day, Int($0.agentSeconds.rounded())) })
        }
        let first = refresh(history)
        #expect(first == ["2026-03-03": 7_200, "2026-10-20": 3_600, "2026-10-21": 9_000, "2026-10-22": 60, "2026-10-25": 3_600])
        #expect(looks == 1, "four days, one transcript")
        #expect(DayLog.read(url: url).filter { $0.version == 1 }.map(\.day) == ["2026-03-03"])
        #expect(refresh(history) == first)

        // One that ends now and began on a day already written reaches back to it.
        let late = record("codex", "b", id: "b", spans: [(at(12, day: 22), at(13, day: 22)), (at(9, day: 31), at(10, day: 31))])
        let after = refresh(history + [late])
        #expect(after["2026-10-22"] == 7_200 && after["2026-10-31"] == 3_600 && after["2026-10-20"] == 3_600 && after["2026-10-21"] == 9_000)
    }

    // MARK: - The year

    private func day(_ d: Int, month: Int, agents: [String: (Int, TimeInterval)], answered: Int = 0,
                     denied: Int = 0, peak: Int = 1) -> DayLog.Day {
        var x = DayLog.Day(day: String(format: "2026-%02d-%02d", month, d), start: at(0, day: d, month: month))
        for (id, (n, secs)) in agents {
            var a = DayLog.AgentDay()
            a.sessions = 1
            a.seconds = secs
            a.turns = Array(repeating: Int(secs) / max(1, n), count: n)
            x.agents[id] = a
            x.sessions += 1
            x.timed += 1
            x.agentSeconds += secs
            x.projects["p", default: 0] += secs
        }
        x.answered = answered
        x.denied = denied
        x.allowed = answered - denied
        x.peak = peak
        x.peakAt = x.start + 14 * 3_600
        return x
    }

    @Test func aYearAddsUpAndSaysWhereItStarts() {
        let now = at(12, day: 2, month: 12)
        let days = [day(14, month: 10, agents: ["claude": (12, 3_600)], answered: 5, denied: 1),
                    day(15, month: 10, agents: ["claude": (4, 1_800), "codex": (6, 7_200)], answered: 3, peak: 2),
                    day(1, month: 11, agents: ["gemini": (2, 600)]),
                    // Last year's line is not this year's.
                    DayLog.Day(day: "2025-12-31", start: at(0, day: 31, month: 12) - 365 * 86_400)]
        let w = Wrapped.make(days: days, now: now, calendar: calendar)
        #expect(w.year == 2026)
        #expect(w.sessions == 4)
        #expect(w.agentSeconds == 3_600 + 1_800 + 7_200 + 600)
        #expect(w.answered == 8 && w.denied == 1 && w.allowed == 7)
        #expect(w.agents.map(\.id) == ["codex", "claude", "gemini"])
        #expect(w.agents.first?.seconds == 7_200)
        #expect(w.bestDaySeconds == 9_000 && w.bestDay == at(0, day: 15))
        #expect(w.peak == 2)
        #expect(w.activeDays == 3)
        // Honest about the span: the record starts on 14 October.
        #expect(w.partial)
        #expect(w.spanLine == "2026 · since 14 Oct")
        #expect(w.months[8] == nil, "September has no record, which is not the same as nothing")
        #expect(w.months[9] == TimeInterval(3_600 + 1_800 + 7_200))
        #expect(w.months[11] == 0)
    }

    @Test func aWholeYearSaysOnlyTheYear() {
        let now = at(12, day: 2, month: 12)
        let w = Wrapped.make(days: [day(1, month: 1, agents: ["claude": (3, 600)])], now: now, calendar: calendar)
        #expect(!w.partial)
        #expect(w.spanLine == "2026")
        #expect(w.months.allSatisfy { $0 != nil })
    }

    @Test func sharingTakesTheProjectNamesOut() {
        var w = Wrapped.make(days: [day(3, month: 3, agents: ["claude": (3, 600)])], now: at(12, day: 2, month: 12),
                             calendar: calendar)
        w.projects = [.init(name: "secret-client", seconds: 600, sessions: 1)]
        #expect(w.shareSafe().projects.map(\.name) == ["Project A"])
    }

    @Test func slidesWithNothingBehindThemAreLeftOut() {
        let quiet = Wrapped.make(days: [day(3, month: 3, agents: ["claude": (3, 600)])], now: at(12, day: 2, month: 12),
                                 calendar: calendar)
        let slides = WrappedRenderer.slides(quiet)
        #expect(!slides.contains(.approvals))
        #expect(slides.first == .intro && slides.last == .summary)
        #expect(slides.contains(.arena) && slides.contains(.persona))
        #expect(WrappedRenderer.slides(Wrapped.make(days: [], now: at(12), calendar: calendar)) == [.empty])
        #expect(WrappedRenderer.slides(.placeholder()) == [.pending])
        let demo = WrapDemo.year(calendar: calendar)
        #expect(WrappedRenderer.slides(demo).count == 8)
    }

    @Test func theTimelineMovesOneSlideAtATime() {
        let n = 5
        #expect(WrappedRenderer.index(at: 0, count: n) == 0)
        #expect(WrappedRenderer.index(at: WrappedRenderer.slideSeconds - 0.01, count: n) == 0)
        #expect(WrappedRenderer.index(at: WrappedRenderer.slideSeconds, count: n) == 1)
        #expect(WrappedRenderer.index(at: 999, count: n) == n - 1)
        #expect(WrappedRenderer.enters(1) == WrappedRenderer.slideSeconds - WrappedRenderer.transition)
    }

    // MARK: - Agent Arena

    @Test func onlyAgentsWithEnoughTurnsAreRanked() {
        let days = [day(1, month: 10, agents: ["claude": (10, 6_000), "codex": (9, 900), "gemini": (40, 4_000)])]
        let a = AgentArena.make(days: days)
        #expect(a.ranked.map(\.id) == ["gemini", "claude"], "ordered by turns finished")
        #expect(a.unranked.map(\.id) == ["codex"])
        #expect(AgentArena.notEnough(a.unranked) == "Codex (9 turns)")
        // Gemini's requests never pass through AgentBar: nobody can know.
        #expect(a.ranked[0].waitedShare == nil)
        #expect(a.ranked[1].waitedShare == 0)
    }

    @Test func arenaNumbers() {
        var d = DayLog.Day(day: "2026-10-01", start: at(0, day: 1))
        var c = DayLog.AgentDay()
        c.sessions = 4
        c.errors = 1
        c.turns = [60, 120, 30, 600, 90, 45, 300, 240, 75, 100, 20, 500]
        c.waitedTurns = 3
        c.cost = 6
        c.costSessions = 2
        c.costSeconds = 2 * 3_600
        d.agents["claude"] = c
        var x = DayLog.AgentDay()
        x.sessions = 1
        x.turns = Array(repeating: 30, count: 11)
        x.cost = 1
        x.costSessions = 1
        x.costSeconds = 5 * 60   // too little to quote an hourly rate
        d.agents["copilot"] = x
        let a = AgentArena.make(days: [d])
        let claude = a.ranked.first { $0.id == "claude" }!
        #expect(claude.turns == 12)
        #expect(claude.medianTurn == 95)   // (90 + 100) / 2
        #expect(claude.waitedShare == 0.25)
        #expect(claude.errors == 1 && claude.sessions == 4)
        #expect(claude.costPerHour == 3)
        #expect(a.ranked.first { $0.id == "copilot" }?.costPerHour == nil)
        #expect(AgentArena.median([5]) == 5)
        #expect(AgentArena.median([]) == nil)
        #expect(AgentArena.turnLength(95) == "1m 35s")
        #expect(AgentArena.turnLength(42) == "42s")
        #expect(AgentArena.dollars(3) == "$3.00")
        #expect(AgentArena.make(days: []).isEmpty)
    }

    // MARK: - The link

    @Test func yearLinkOnlyOpensWrapped() {
        func parse(_ s: String) -> URLCommands.Command? {
            URLCommands.parse(URL(string: s)!, isDirectory: { _ in false })
        }
        #expect(parse("agentbar://year") == .wrapped)
        #expect(parse("agentbar://YEAR/") == .wrapped)
        #expect(parse("agentbar://year/share") == nil)
        #expect(parse("agentbar://year/export") == nil)
        #expect(parse("agentbar://wrapped") == nil)
        #expect(parse("agentbar://year#x") == nil)
    }

    // MARK: - Export

    @Test func theGIFIsNineBySixteen() throws {
        let url = tempURL("gif").appendingPathExtension("gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let quiet = Wrapped.make(days: [], now: at(12), calendar: calendar)
        try WrappedExport.writeGIF(quiet, to: url)
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(src) >= 1)
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 540)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 960)
    }

    @Test(.enabled(if: VideoEncoderProbe.works, "no H.264 encoder on this Mac"))
    func theVideoIsAnH264AtFullSize() throws {
        let url = tempURL("mp4").appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let quiet = Wrapped.make(days: [], now: at(12), calendar: calendar)
        try WrappedExport.writeMP4(quiet, to: url, fps: 4)
        let asset = AVURLAsset(url: url)
        let track = try #require(asset.tracks(withMediaType: .video).first)
        #expect(track.naturalSize == CGSize(width: 1080, height: 1920))
        #expect(abs(asset.duration.seconds - WrappedRenderer.duration(quiet)) < 0.6)
    }

    @Test func theCardsAreDrawn() throws {
        let demo = WrapDemo.year(calendar: calendar)
        let card = try #require(WrappedExport.summaryCard(demo))
        #expect(card.pixelsWide == 1080 && card.pixelsHigh == 1920)
        let arena = try #require(WrappedExport.arenaCard(demo.arena, title: "2026", span: "On this Mac."))
        #expect(arena.pixelsWide == 1080 && arena.pixelsHigh == 1920)
        #expect(!demo.arena.unranked.isEmpty && demo.arena.ranked.count >= 3)
    }
}

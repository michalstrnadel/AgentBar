import Foundation
import Testing
@testable import AgentBar

/// Every year stays there to look back on, and all of them together.
@Suite struct YearsTests {
    private let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }()
    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> TimeInterval { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!.timeIntervalSince1970 }
    private func line(_ y: Int, _ m: Int, _ d: Int, _ seconds: Double) -> DayLog.Day {
        var x = DayLog.Day(day: DayLog.key(at(y, m, d), calendar), start: at(y, m, d))
        x.sessions = 2; x.timed = 2; x.agentSeconds = seconds; x.projects = ["api": seconds]; x.agents = ["claude": .init(sessions: 2, seconds: seconds)]
        return x
    }
    private var days: [DayLog.Day] { [line(2026, 11, 4, 3_600), line(2026, 12, 31, 7_200), line(2027, 1, 1, 600)] }
    private var buckets: [CostLedger.Key: CostLedger.Bucket] {
        Dictionary(uniqueKeysWithValues: ["2026-09-22", "2026-12-31", "2027-01-01"].map { (.init(day: $0, provider: "Claude", model: "claude-opus-5-6", project: "api"), .init(input: 1_000_000, output: 10_000)) })
    }
    private var now: TimeInterval { at(2027, 1, 1, 22) }

    @Test func aYearThatIsOverIsStillThere() {
        #expect(Wrapped.years(days: days, buckets: buckets, now: now, calendar: calendar) == [2027, 2026])
        #expect(Wrapped.years(days: [], buckets: [:], now: now, calendar: calendar) == [2027])
        let this = Wrapped.add(nil, days: days, buckets: buckets, now: now, calendar: calendar), last = Wrapped.add(.year(2026), days: days, buckets: buckets, now: now, calendar: calendar)
        #expect(this.year == 2027 && this.agentSeconds == 600 && this.months[0] == 600)
        #expect(last.year == 2026 && last.agentSeconds == 10_800 && last.end == at(2027, 1, 1) - 1 && last.activeDays == 2)
        #expect(last.months[10] == 3_600 && last.months[11] == 7_200 && last.months[9] == nil && last.persona.reason.hasSuffix("in 2026."))
        #expect(this.spend?.activeDays == 1 && last.spend?.activeDays == 2)
        let d = PhoneSnapshot.year(last, range: "year-2026", calendar: calendar)
        #expect(d.range == "year-2026" && d.bins.count == 12 && d.spend?.bins.count == 12 && d.since == at(2026, 11, 4))
    }

    @Test func everythingIsTheYearsTogether() {
        let all = Wrapped.add(.all, days: days, buckets: buckets, now: now, calendar: calendar), d = PhoneSnapshot.year(all, range: "all", calendar: calendar)
        // September, when the spending begins, to January.
        #expect(d.bins == [0, 0, 3_600, 7_200, 600] && d.spend?.bins.count == 5 && d.sessions == 6 && d.since == at(2026, 11, 4))
        let one = Wrapped.add(.year(2026), days: days, buckets: buckets, now: now, calendar: calendar), two = Wrapped.add(nil, days: days, buckets: buckets, now: now, calendar: calendar)
        #expect(all.agentSeconds == one.agentSeconds + two.agentSeconds && all.spend?.tokens == (one.spend?.tokens ?? 0) + (two.spend?.tokens ?? 0))
        #expect(all.persona.reason.hasSuffix("so far."))
        #expect(Wrapped.add(.all, days: [], buckets: [:], now: now, calendar: calendar).months.count == 1)
    }

    @Test func aPastYearIsNamedOneWay() {
        #expect(PhoneSnapshot.pastYear("year-2026") == 2026)
        for s in ["year", "year-", "year-x", "year-12", "all", "week"] { #expect(PhoneSnapshot.pastYear(s) == nil, "\(s)") }
    }

    /// Hundreds of days used to fall off the end.
    @Test func noDayIsEverDropped() {
        let many = (0 ..< 4_000).map { i in var d = line(2026, 1, 1, 60); d.day = String(format: "%04d-%02d-%02d", 2020 + i / 360, i / 30 % 12 + 1, i % 30 + 1); return d }
        #expect(DayLog.merged(many, []).count == 4_000 && CostLedger.keepDays >= 36_500)
    }

    // MARK: - The calendar

    @Test func aDayHasWhatHappenedOnIt() throws {
        let d = PhoneSnapshot.year(Wrapped.add(.year(2026), days: days, buckets: buckets, now: now, calendar: calendar), range: "year-2026", calendar: calendar)
        let c = PhoneSnapshot.cells(of: d, days: days, buckets: buckets, commits: ["2026-03-02": 4, "2026-12-31": 9, "2027-01-01": 1], calendar: calendar)
        #expect(c.map(\.day) == ["2026-03-02", "2026-09-22", "2026-11-04", "2026-12-31"])
        #expect(c[0] == LinkCell(day: "2026-03-02", commits: 4) && c[1].seconds == nil && c[1].tokens == 1_010_000)
        let last = try #require(c.last)
        #expect(last.seconds == 7_200 && last.sessions == 2 && last.commits == 9 && last.project == "api" && (last.cost ?? 0) > 0)
        #expect(Int((c.reduce(0) { $0 + ($1.cost ?? 0) } * 100).rounded()) == Int(((d.cost ?? 0) * 100).rounded()))
    }

    @Test func commitsCountOnceAndStay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), repo = dir.appendingPathComponent("a"), file = dir.appendingPathComponent("commits.json")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func git(_ a: String...) { WorkDiff.git(["-c", "commit.gpgsign=false"] + a, in: repo.path) }
        git("init"); git("config", "user.email", "me@example.com"); git("config", "user.name", "Me")
        let noon = Int(at(2026, 12, 30, 12))
        git("commit", "--allow-empty", "-m", "one", "--date=\(noon) +0000")
        git("commit", "--allow-empty", "-m", "two", "--date=\(noon + 60) +0000")
        git("commit", "--allow-empty", "-m", "somebody else's", "--author=You <you@example.com>", "--date=\(noon + 90) +0000")
        git("commit", "--allow-empty", "-m", "before", "--date=\(Int(at(2025, 5, 1))) +0000")
        let since = Int(at(2026, 1, 1))
        // Asked from a folder inside it, and twice.
        for _ in 0 ..< 2 { CommitLog.refresh(url: file, since: since, cwds: [repo.appendingPathComponent("src").path, "/"]) }
        let book = CommitLog.read(url: file)
        #expect(book.at == [noon, noon + 60] && book.repos.count == 1 && CommitLog.perDay(book, calendar: calendar) == ["2026-12-30": 2])
        // The repository goes; its days do not.
        try FileManager.default.removeItem(at: repo)
        CommitLog.refresh(url: file, since: since, cwds: [])
        #expect(CommitLog.read(url: file) == book)
    }
}

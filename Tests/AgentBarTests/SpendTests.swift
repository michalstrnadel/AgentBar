import AppKit
import Foundation
import Testing
@testable import AgentBar

/// Money and time in Your Day and on the iPhone: the same figure for the same days wherever
/// it stands, and every whole the sum of the parts shown under it.
@Suite struct SpendTests {
    private let calendar = Calendar.current
    /// 26 December 2026, 18:00 local.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 18))! }

    /// Sums that never come out in whole cents, over 100 days, nine projects and two agents;
    /// Codex with a model that has a price and one that has none.
    private var buckets: [CostLedger.Key: CostLedger.Bucket] {
        var out: [CostLedger.Key: CostLedger.Bucket] = [:]
        for d in 0..<100 where d % 6 != 4 {
            let day = CostLedger.dayString(calendar.date(byAdding: .day, value: -d, to: now)!)
            for (i, model) in ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-4-5", "claude-haiku-4-5-20251001"].enumerated() {
                out[.init(day: day, provider: "Claude", model: model, project: i == 3 ? "" : "p\((d + i) % 9)")] =
                    .init(input: 1_237 * (d + 3), output: 7_919 * (i + 1), cacheWrite: 10_007, cacheRead: 104_729 * (d % 5 + 1))
            }
            if d % 2 == 0 { out[.init(day: day, provider: "Codex", model: "gpt-unlisted", project: "p1")] = .init(input: 50_021, output: 3_001) }
            out[.init(day: day, provider: "Codex", model: "gpt-6.2-sol", project: "p2")] = .init(input: 40_009, output: 6_007, cacheRead: 90_001)
        }
        return out
    }

    static func day() -> LinkDay {
        var w = DayWrap(range: .today, start: 0, end: 1)
        w.sessions = 9; w.agentSeconds = 11_520
        var d = PhoneSnapshot.day(w)
        d.spend = .init(all: .init(name: "", tokens: 5_000_000, cost: 14.2, unpriced: 70_000), activeDays: 1)
        return d
    }

    private func adds(_ parts: [LinkSpend.Part], to all: LinkSpend.Part) -> Bool {
        Int((parts.reduce(0) { $0 + ($1.cost ?? 0) } * 100).rounded()) == Int(((all.cost ?? 0) * 100).rounded())
            && parts.reduce(0) { $0 + $1.tokens } == all.tokens && parts.reduce(0) { $0 + ($1.unpriced ?? 0) } == all.unpriced ?? 0
            && parts.allSatisfy { abs(($0.cost ?? 0) * 100 - (($0.cost ?? 0) * 100).rounded()) < 1e-6 }
    }

    @Test func everyWholeIsTheSumOfItsParts() {
        for days in [1, 7, 30] {
            let s = PhoneSnapshot.spend(.make(buckets, days: days, now: now))
            #expect(adds(s.models, to: s.all) && adds(s.projects, to: s.all) && adds(s.agents, to: s.all))
            #expect(days == 1 ? s.bins.isEmpty : s.bins.count == days && adds(s.bins, to: s.all))
            #expect(s.projects.count <= 9 && s.since == nil && s.all.unpriced != nil)
            #expect(s.agents.map(\.name).sorted() == ["Claude", "Codex"] && s.agents.allSatisfy { ($0.cost ?? 0) > 0 })
        }
        let y = PhoneSnapshot.spend(.year(buckets, now: now), year: Wrapped.yearStart(now.timeIntervalSince1970).start)
        #expect(y.bins.count == 12 && adds(y.bins, to: y.all) && adds(y.models, to: y.all) && adds(y.projects, to: y.all))
        #expect(y.bins[0].tokens == 0 && y.bins[0].cost == nil && y.since != nil)
        // One model to a person, whatever its id was dated with.
        #expect(y.models.filter { $0.name == "Haiku 4.5" }.count == 1)
    }

    @Test func aDayHasOneFigureInEverySpan() {
        let one = CostSummary.make(buckets, days: 1, now: now), week = CostSummary.make(buckets, days: 7, now: now)
        let month = CostSummary.make(buckets, days: 30, now: now), year = CostSummary.year(buckets, now: now)
        #expect(week.days.last?.cost == one.cost && Array(month.days.suffix(7)) == week.days && Array(year.days.suffix(30)) == month.days)
        #expect(year.days.count == 360)
    }

    /// The Usage page, the menu, Your Day, the phone's day and the phone's usage page, from the same logs.
    @Test func theMacAndThePhoneSayTheSame() {
        var w = DayWrap(range: .week, start: 0, end: 1)
        w.sessions = 1; w.spend = .make(buckets, days: 7, now: now)
        let d = PhoneSnapshot.day(w), usage = UsageDetailMaker(readings: [], samples: [], slices: [], slicesSince: 0, buckets: buckets, stretches: [], now: now).make()
        #expect(d.spend?.all.cost == w.spend?.cost && d.cost == w.spend?.cost && d.costSessions == nil)
        #expect(d.spend?.bins.map(\.cost) == usage.days.map(\.cost) && d.spend?.bins.map(\.tokens) == usage.days.map(\.tokens))
        #expect(WrapRenderer.tileFacts(w).first { $0.caption == "Estimated spend" }?.value == w.spend?.spent)
        // The page's rows by agent are made one by one.
        let per = ["Claude", "Codex"].map { CostSummary.make(buckets, provider: $0, days: 7, now: now) }
        #expect(abs(per.reduce(0) { $0 + $1.cost } - (w.spend?.cost ?? 0)) < 0.005 * 7 && per.reduce(0) { $0 + $1.tokens } == w.spend?.tokens)
    }

    @Test func tokensWithoutAPriceGetNone() {
        let unlisted = buckets.filter { $0.key.model == "gpt-unlisted" }
        let s = PhoneSnapshot.spend(.make(unlisted, days: 7, now: now))
        #expect(s.all.cost == nil && s.all.unpriced == s.all.tokens && s.all.tokens > 0)
        #expect((s.models + s.projects + s.agents + s.bins).allSatisfy { $0.cost == nil })
        var w = DayWrap(range: .week, start: 0, end: 1); w.sessions = 1
        w.spend = .make(unlisted, days: 7, now: now)
        #expect(PhoneSnapshot.day(w).cost == nil)
        #expect(WrapRenderer.tileFacts(w).first { $0.caption == "Estimated spend" }?.value.hasSuffix("tokens") == true)
        w.spend = .make([:], days: 7, now: now)
        #expect(!WrapRenderer.tileFacts(w).contains { $0.caption == "Estimated spend" })
    }

    @Test func roundingGoesToTheRowsItTookMostFrom() {
        #expect(CostSummary.settled([1.0 / 3, 1.0 / 3, 1.0 / 3], to: 1) == [0.34, 0.33, 0.33])
        #expect(CostSummary.settled([0.004, 0.004], to: 0.01) == [0.01, 0] && CostSummary.settled([0, 0], to: 0) == [0, 0])
    }

    // MARK: - What leaves the Mac

    @Test func moneyLeavesOnlyWithAYes() {
        var w = WrapDemo.wrap(.week)
        w.spend = WrapDemo.spend(days: 7, now: Date(timeIntervalSince1970: w.end))
        let has = { (w: DayWrap) in WrapRenderer.tileFacts(w).contains { $0.caption == "Estimated spend" } }
        #expect(has(w) && WrapCardView.spoken(w).contains("Estimated spend"))
        #expect(!has(w.shareSafe()) && !has(w.leaving(names: true, spend: false)) && !has(w.leaving(names: false, spend: false)))
        #expect(has(w.leaving(names: false, spend: true)) && w.leaving(names: false, spend: true).projects.first?.name == "Project A")
        var y = WrapDemo.year(); y.spend = w.spend
        #expect(y.shareSafe().spend == nil && y.leaving(names: true, spend: false).spend == nil && y.leaving(names: false, spend: true).spend != nil)
    }

    // MARK: - A year

    @Test func theYearOnThePhoneIsWrapped() {
        var w = WrapDemo.year()
        w.spend = .year(buckets, now: now)
        let d = PhoneSnapshot.year(w)
        #expect(d.range == "year" && d.bins.count == 12 && abs(d.bins.reduce(0, +) - d.agentSeconds) < 1)
        #expect(d.sessions == w.sessions && d.activeDays == w.activeDays && d.approvals + d.denials == d.answered)
        #expect(d.agents.reduce(0) { $0 + $1.seconds } <= d.agentSeconds + 1 && d.spend?.bins.count == 12)
        #expect(d.files == 0 && d.spend?.all.cost == w.spend?.cost)
    }

    /// 1.78.1 on either side: neither says nor misses the new fields.
    @Test func anOlderAppOnEitherSideStillReads() throws {
        let new = try #require(JSONSerialization.jsonObject(with: LinkProtocol.encode(Self.day())) as? [String: Any])
        let old = new.filter { !["spend", "since", "activeDays"].contains($0.key) }
        let d = try #require(LinkProtocol.decode(LinkDay.self, JSONSerialization.data(withJSONObject: old)))
        #expect(d.spend == nil && d.sessions == 9)
        #expect(LinkSnapshot().givesYear == nil)
    }
}

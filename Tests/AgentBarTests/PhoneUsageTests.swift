import Foundation
import Testing
@testable import AgentBar

/// What the Mac answers the phone's usage page, from made-up history.
@Suite struct PhoneUsageTests {
    /// On a quarter hour, so slices begin where the numbers say.
    private let t = 1_800_000_000.0
    private var now: Date { Date(timeIntervalSince1970: t) }
    private let hour = 3600.0

    private func claude(_ used: Double, resetsIn: Double = 2 * 3600, name: String = "5h", asOf: Double? = nil) -> UsageCenter.Reading {
        .init(provider: "Claude", text: "", windows: [UsageWindow(name: name, usedPercent: used, resetsAt: Date(timeIntervalSince1970: t + resetsIn))],
              asOf: Date(timeIntervalSince1970: asOf ?? t))
    }
    private func sample(_ ago: Double, _ used: Double, resetsIn: Double = 2 * 3600, w: String = "5h") -> UsageHistory.Sample {
        .init(t: t - ago, p: "Claude", w: w, u: used, r: t + resetsIn)
    }
    private func slice(_ ago: Double, _ project: String, _ output: Int, session: String = "s", model: String = "claude-opus-5-5") -> CostLedger.Slice {
        .init(start: t - ago, provider: "Claude", model: model, project: project, session: session, bucket: .init(output: output))
    }
    private func maker(_ r: [UsageCenter.Reading], _ s: [UsageHistory.Sample] = [], _ slices: [CostLedger.Slice] = [], since: Double = 0,
                       buckets: [CostLedger.Key: CostLedger.Bucket] = [:], stretches: [UsageDetailMaker.Stretch] = []) -> UsageDetailMaker {
        UsageDetailMaker(readings: r, samples: s, slices: slices, slicesSince: since, buckets: buckets, stretches: stretches, now: now)
    }

    // MARK: - Whose it was

    @Test func aRiseGoesToWhoeverSpentTheTokensThen() throws {
        let d = maker([claude(60)], [sample(2 * hour, 20), sample(hour, 40)], [
            slice(2.75 * hour, "parser", 1_000_000), slice(1.5 * hour, "parser", 300_000, session: "a"), slice(1.5 * hour, "api", 100_000, session: "b"),
            slice(0.5 * hour, "api", 500_000, session: "b"),
        ]).make()
        let s = try #require(d.providers.first?.spans.first)
        #expect(s.start == t - 3 * hour && s.end == t + 2 * hour && s.used == 60 && s.byTime == nil)
        #expect(s.course.map(\.used) == [0, 20, 40, 60])
        // 20, then three parts of four of the next 20, then nothing.
        #expect(s.takers.map(\.name) == ["parser", "api"])
        #expect(s.takers[0].used == 35 && s.takers[0].course == [0, 20, 35, 35])
        #expect(s.takers[1].used == 25 && s.takers[1].course == [0, 0, 5, 25])
        #expect(s.takers[1].sittings.map(\.id) == ["b"] && s.takers[1].tokens == 600_000 && s.takers[1].cost == 12)
        #expect(s.models == [.init(name: "Opus 5.5", tokens: 1_900_000, cost: 38)] && s.cost == 38)
    }

    @Test func withoutLogsItIsSharedByWhoWasWorkingAndSaysSo() throws {
        let d = maker([claude(40)], [sample(2 * hour, 10), sample(hour, 10)], stretches: [
            .init(provider: "Claude", project: "web", session: "x", agent: "claude", start: t - hour / 2, end: t)]).make()
        let s = try #require(d.providers.first?.spans.first)
        #expect(s.byTime == true && s.tokens == nil && s.models.isEmpty)
        #expect(s.takers.map(\.name) == ["web", "Not seen on this Mac"])
        #expect(s.takers.map(\.used) == [30, 10] && s.takers[1].unseen == true && s.takers[1].tokens == nil)
        #expect(s.takers[0].sittings.first?.agent == "claude")
    }

    /// The slices go back eight days; a month's limit is counted from whole days.
    @Test func aLimitLongerThanTheSlicesIsNotCountedFromThem() throws {
        let day = 86_400.0, r = UsageCenter.Reading(provider: "Codex", text: "", windows: [
            UsageWindow(name: "720h", usedPercent: 50, resetsAt: Date(timeIntervalSince1970: t + 10 * day))], asOf: now)
        let key = CostLedger.Key(day: CostLedger.dayString(Date(timeIntervalSince1970: t - 15 * day)), provider: "Codex", model: "gpt-5.5", project: "web")
        let recent = CostLedger.Slice(start: t - day, provider: "Codex", model: "gpt-5.5", project: "web", session: "s", bucket: .init(output: 10))
        let d = maker([r], [], [recent], since: 0, buckets: [key: .init(output: 700)]).make()
        #expect(try #require(d.providers.first { $0.name == "Codex" }?.spans.first).tokens == 700)
    }

    @Test func whatAProviderGivesBackLeavesThePartsAddingUp() throws {
        let d = maker([claude(30)], [sample(2 * hour, 60), sample(hour, 30)], [slice(2.5 * hour, "parser", 100), slice(2.5 * hour, "api", 100)]).make()
        let s = try #require(d.providers.first?.spans.first)
        #expect(s.takers.compactMap(\.used).reduce(0, +) == 30)
    }

    @Test func theWindowBeforeIsNotThisOnes() throws {
        let d = maker([claude(5)], [sample(4 * hour, 95, resetsIn: -3 * hour), sample(2.9 * hour, 96, resetsIn: -3 * hour), sample(hour, 5)]).make()
        #expect(d.providers.first?.spans.first?.course.map(\.used) == [0, 5, 5])
    }

    @Test func aLimitOfOneModelCountsThatModel() throws {
        let d = maker([claude(50, resetsIn: 86_400, name: "Opus")], [sample(2 * hour, 0, resetsIn: 86_400, w: "Opus")],
                      [slice(hour, "parser", 100, model: "claude-haiku-5-5"), slice(hour, "api", 100)]).make()
        let s = try #require(d.providers.first?.spans.first)
        #expect(s.takers.map(\.name) == ["api"] && s.models.map(\.name) == ["Opus 5.5"])
    }

    /// Quarter hours are kept from the update on; until they cover a limit no token count of
    /// it is claimed. Days are whole much longer.
    @Test func tokensAreNotClaimedForATimeNotCounted() throws {
        let day = CostLedger.dayString(now)
        let b = [CostLedger.Key(day: day, provider: "Claude", model: "claude-opus-5-5", project: "parser"): CostLedger.Bucket(output: 1_000_000)]
        let r = UsageCenter.Reading(provider: "Claude", text: "", windows: claude(50).windows + claude(20, resetsIn: 3 * 86_400, name: "weekly").windows, asOf: now)
        let s = maker([r], [sample(hour, 30)], [slice(0.5 * hour, "parser", 500)], since: t - hour, buckets: b).make().providers[0].spans
        #expect(s[0].tokens == nil && s[0].takers.first?.tokens == nil && s[0].takers.first?.used == 20)
        #expect(s[1].tokens == 1_000_000 && s[1].models.first?.cost == 20)
    }

    // MARK: - No limit, stale, nothing

    @Test func withoutALimitTheLogsSpeak() throws {
        let day = CostLedger.dayString(now)
        let b = [CostLedger.Key(day: day, provider: "Codex", model: "gpt-unlisted", project: "api"): CostLedger.Bucket(output: 700)]
        let d = maker([], buckets: b).make()
        #expect(d.providers.map(\.name) == ["Codex"] && d.providers[0].spans.map(\.name) == ["today", "week"])
        let s = d.providers[0].spans[0]
        #expect(!s.isLimit && s.outlook == nil && s.takers.first?.tokens == 700 && s.takers.first?.cost == nil && s.takers.first?.used == nil)
        #expect(d.days.count == 7 && d.days.last?.tokens == 700 && d.days.last?.cost == nil)
        let none = maker([]).make()
        #expect(none.providers.isEmpty && none.days.isEmpty)
    }

    @Test func whatHasNoPriceIsSaidBesideTheDollars() throws {
        func key(_ model: String, _ project: String, _ ago: Double = 0) -> CostLedger.Key {
            .init(day: CostLedger.dayString(Date(timeIntervalSince1970: t - ago * 86_400)), provider: "Codex", model: model, project: project)
        }
        let d = maker([], buckets: [key("claude-opus-5-6", "shop"): .init(output: 1_000_000), key("claude-opus-9", "shop"): .init(output: 300),
                                    key("claude-opus-9", "api"): .init(output: 2_000_000), key("claude-opus-9", "api", 1): .init(output: 50),
                                    key("claude-opus-5-6", "api", 2): .init(output: 1_000_000)]).make()
        let s = d.providers[0].spans[0]
        #expect(s.cost == 20 && s.unpriced == 2_000_300 && s.tokens == 3_000_300)
        // The most first, though it has no price.
        #expect(s.takers.map(\.name) == ["api", "shop"] && s.takers.map(\.cost) == [nil, 20] && s.takers.map(\.unpriced) == [2_000_000, 300])
        #expect(s.models.map(\.unpriced) == [2_000_300, nil])
        let last = d.days.suffix(3)
        #expect(last.map(\.cost) == [20, nil, 20] && last.map(\.unpriced) == [nil, 50, 2_000_300] && d.days[0].unpriced == nil)
    }

    @Test func anOldReadingEndsItsCourseThereAndForetellsNothing() throws {
        let d = maker([claude(60, asOf: t - hour)], [sample(2 * hour, 40)]).make()
        let p = try #require(d.providers.first), s = p.spans[0]
        #expect(p.asOf == t - hour && s.outlook == nil && s.course.last == .init(t: t - hour, used: 60))
    }

    // MARK: - Size

    /// Weeks of samples, hundreds of projects: still a small message.
    @Test func itStaysSmall() throws {
        let six: Double = 6 * 86_400
        var week: [UsageHistory.Sample] = [], many: [CostLedger.Slice] = []
        for i in 0 ..< 1_000 { week.append(sample(six - Double(i) * 500, Double(i) * 0.08, resetsIn: 86_400, w: "weekly")) }
        for i in 0 ..< 2_000 {
            let project: String = i % 3 == 0 ? "project-number-\(i % 200)" : "big-\(i % 7)"
            many.append(slice(six - Double(i / 4) * 900, project, 1_000, session: UUID().uuidString))
        }
        let r = UsageCenter.Reading(provider: "Claude", text: "", windows: claude(80, resetsIn: 86_400, name: "weekly").windows, asOf: now)
        let d = maker([r], week, many).make(), s = d.providers[0].spans[0]
        #expect(s.course.count <= UsageDetailMaker.points && s.course.first?.used == 0 && s.course.last?.used == 80)
        let seen = s.takers.filter { $0.unseen != true }
        #expect(seen.count == UsageDetailMaker.takers + 1 && seen.last?.name == "201 others")
        let total: Double = s.takers.compactMap(\.used).reduce(0, +)
        #expect(abs(total - 80) < 1)
        #expect(s.takers.allSatisfy { $0.course.count == s.course.count && $0.sittings.count <= UsageDetailMaker.sittings })
        #expect(LinkProtocol.encode(MacMessage.usage(d)).count < 16_000)
    }

    // MARK: - The logs, by the quarter hour

    @Test func aLogIsCutIntoQuarterHoursOfItsSession() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)/s-1/subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter(), base = (Date().timeIntervalSince1970 / 900).rounded(.down) * 900 - 1800
        func line(_ id: String, _ at: Double) -> String {
            #"{"type":"assistant","timestamp":"\#(iso.string(from: Date(timeIntervalSince1970: at)))","cwd":"/Users/x/parser","requestId":"r","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":2}}}"#
        }
        let f = dir.appendingPathComponent("agent-9.jsonl")
        try [line("a", base + 5), line("b", base + 800), line("c", base + 905), line("d", base - 20 * 86_400)].joined(separator: "\n").appending("\n").write(to: f, atomically: true, encoding: .utf8)
        let s = CostLedger.slicesForTest(claude: [f]).sorted { $0.start < $1.start }
        #expect(s.map(\.start) == [base, base + 900] && s.map(\.bucket.output) == [4, 2])
        #expect(s.allSatisfy { $0.session == "s-1" && $0.project == "parser" })
        #expect(CostLedger.sessionID(URL(fileURLWithPath: "/x/rollout-2026-12-24T10-00-00-0194f2aa-1111-7222-8333-444455556666.jsonl")) == "0194f2aa-1111-7222-8333-444455556666")
    }

    // MARK: - Over the link

    @Test func theMessagesReadWhatAnOlderMacSends() throws {
        #expect(LinkProtocol.decode(PhoneMessage.self, LinkProtocol.encode(PhoneMessage.wantUsage)) == .wantUsage)
        let old = Data(#"{"provider":"Claude","windows":[{"name":"5h","used":38,"resetsAt":1}],"stale":true}"#.utf8)
        let u = try #require(LinkProtocol.decode(LinkUsage.self, old))
        #expect(u.asOf == nil && u.stale && u.note == nil)
        // Nor does what an older one leaves out.
        let days = Data(#"{"ts":1,"providers":[{"name":"X","spans":[{"name":"today","start":1,"course":[],"takers":[{"id":"a","name":"a","course":[],"sittings":[]}],"models":[{"name":"m","tokens":4}]}]}],"days":[{"start":1,"tokens":9}]}"#.utf8)
        let before = try #require(LinkProtocol.decode(LinkUsageDetail.self, days))
        #expect(before.days[0].unpriced == nil && before.providers[0].spans[0].unpriced == nil && before.providers[0].spans[0].takers[0].unpriced == nil)
        // What a later Mac adds does not stop this one.
        let more = Data(#"{"ts":1,"providers":[{"name":"X","spans":[],"new":3}],"days":[],"extra":{}}"#.utf8)
        #expect(LinkProtocol.decode(LinkUsageDetail.self, more)?.providers.first?.name == "X")
    }

    @Test @MainActor func aPhoneThatAsksIsAnswered() async throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("phones-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let phone = PhoneOnAPipe(), pairings = PhonePairings(file: file)
        pairings.add(phone.pairing)
        let hub = PhoneHub(pairings: pairings, port: 0)
        // As from a relay: a stranger at the door has only six seconds.
        hub.adopt(phone.mac, fromRelay: phone.pairing.id)
        phone.connect()
        _ = try await phone.until { if case .pong = $0 { true } else { nil } }
        phone.say(.wantUsage); phone.say(.wantUsage)
        let d = try #require(try await phone.until { if case .usage(let d) = $0 { d } else { nil } })
        #expect(abs(d.ts - Date().timeIntervalSince1970) < 60)
        phone.mac.close()
    }
}

/// Will it last: the same sum on the Mac and on a phone with an older one.
@Suite struct LinkOutlookTests {
    private let now = 1_000_000.0, five = 5 * 3600.0
    private func five(_ used: Double, left: Double, out: Double? = nil, rise: Double? = nil) -> LinkOutlook? {
        .make(used: used, resetsAt: now + left, length: five, recentOut: out, recentRise: rise, now: now)
    }
    @Test func justResetSaysNothing() {
        #expect(five(0, left: five - 60) == nil && five(3, left: five - 500) == nil)
        #expect(five(3, left: five - 1800) != nil)
    }
    @Test func nearlyOutAndOut() {
        #expect(five(99, left: 7200)?.runsOutAt.map { $0 > now && $0 < now + 120 } == true)
        #expect(five(100, left: 7200) == LinkOutlook(runsOutAt: now, atReset: 100, recent: false))
        // A pace that already led past the end is now, not a time gone by.
        #expect(five(99, left: 7200, out: now - 50)?.runsOutAt == now)
    }
    @Test func theAverageLeadsSomewhere() {
        // 3 of 5 hours gone.
        #expect(five(30, left: 7200) == LinkOutlook(runsOutAt: nil, atReset: 50, recent: false))
        #expect(five(90, left: 7200)?.runsOutAt == now + 1200)
        #expect(five(0, left: 7200) == LinkOutlook(runsOutAt: nil, atReset: 0, recent: false))
    }
    @Test func theLastHourGoesFirstInAShortLimitOnly() {
        #expect(five(30, left: 7200, out: now + 3600)?.runsOutAt == now + 3600)
        #expect(five(30, left: 7200, out: now + 9000)?.runsOutAt == nil)
        // Nobody works any more: it stays where it is.
        #expect(five(90, left: 7200, rise: 0.2) == LinkOutlook(runsOutAt: nil, atReset: 90, recent: true))
        let week = LinkOutlook.make(used: 30, resetsAt: now + 3 * 86_400, length: 7 * 86_400, recentOut: now + 3600, recentRise: 0, now: now)
        #expect(week?.runsOutAt == nil && week?.recent == false)
    }
    @Test func nothingToGoByIsNothingToSay() {
        #expect(LinkOutlook.make(used: 50, resetsAt: nil, length: five, now: now) == nil)
        #expect(LinkOutlook.make(used: 50, resetsAt: now - 5, length: five, now: now) == nil)
        #expect(LinkOutlook.make(used: 50, resetsAt: now + 9, length: nil, now: now) == nil)
        #expect(LinkOutlook.make(used: .nan, resetsAt: now + 9, length: five, now: now) == nil)
        #expect(LinkOutlook.make(used: 50, resetsAt: now + 9 * 3600, length: five, now: now) == nil)
    }
}

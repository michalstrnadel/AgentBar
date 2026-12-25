import Foundation
import Testing
@testable import AgentBar

@Suite struct UsagePaceEvenTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    private func fiveHour(used: Double, resetsIn: TimeInterval) -> UsageWindow {
        UsageWindow(name: "5h", usedPercent: used, resetsAt: now.addingTimeInterval(resetsIn))
    }

    @Test func knownNamesHaveLengths() {
        #expect(UsageWindow(name: "5h", usedPercent: 1, resetsAt: nil).duration == 18_000)
        #expect(UsageWindow(name: "weekly", usedPercent: 1, resetsAt: nil).duration == 604_800)
        #expect(UsageWindow(name: "Opus", usedPercent: 1, resetsAt: nil).duration == 604_800)
        #expect(UsageWindow(name: "90m", usedPercent: 1, resetsAt: nil).duration == 5_400)
        #expect(UsageWindow(name: "mystery", usedPercent: 1, resetsAt: nil).duration == nil)
    }

    @Test func expectedIsTheShareOfTheWindowGone() {
        // 2 of 5 hours left: 60 % of the window has passed.
        #expect(UsagePace.expected(fiveHour(used: 10, resetsIn: 7_200), now: now) == 60)
    }

    @Test func aFreshWindowHasNoPaceYet() {
        #expect(UsagePace.expected(fiveHour(used: 1, resetsIn: 18_000 - 60), now: now) == nil)
    }

    @Test func aheadRunsOutBeforeTheReset() {
        let e = UsagePace.even(fiveHour(used: 84, resetsIn: 7_200), now: now)!
        #expect(e.delta == 24)
        #expect(e.runsOutAt != nil && e.runsOutAt! < now.addingTimeInterval(7_200))
        #expect(UsagePace.sentence(e, now: now)?.hasPrefix("24% ahead of pace · runs out ~") == true)
    }

    @Test func inReserveSaysNothingAndLasts() {
        let e = UsagePace.even(fiveHour(used: 30, resetsIn: 7_200), now: now)!
        #expect(e.runsOutAt == nil)
        #expect(UsagePace.sentence(e, now: now) == nil)
        #expect(UsagePace.describe(e, now: now) == "30% in reserve; at this rate it lasts until it resets.")
    }

    @Test func aLittleAheadIsNotNews() {
        let e = UsagePace.even(fiveHour(used: 65, resetsIn: 7_200), now: now)!
        #expect(UsagePace.sentence(e, now: now) == nil)
    }
}

@Suite struct ClaudeQuotaModelWindowsTests {
    @Test func perModelWindowsAndExtraUsage() {
        let json = """
        {"five_hour":{"utilization":40,"resets_at":"2030-01-01T10:00:00Z"},
         "seven_day":{"utilization":20,"resets_at":"2030-01-05T10:00:00Z"},
         "seven_day_opus":{"utilization":62,"resets_at":"2030-01-05T10:00:00Z"},
         "seven_day_sonnet":null,
         "extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1240,"currency":"USD"}}
        """
        let s = ClaudeQuota.parse(Data(json.utf8))!
        #expect(s.windows.map(\.name) == ["5h", "weekly", "Opus"])
        #expect(s.extra?.sentence == "Extra usage $12.40 of $50 this month")
    }

    @Test func extraUsageSwitchedOffIsNoLine() {
        let json = #"{"five_hour":{"utilization":1},"extra_usage":{"is_enabled":false,"monthly_limit":5000,"used_credits":0}}"#
        #expect(ClaudeQuota.parse(Data(json.utf8))?.extra == nil)
    }
}

@Suite struct UsageAttributionTests {
    private let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("attr-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func session(_ id: String, project: String, working: Bool) -> Session {
        let url = dir.appendingPathComponent("\(id).json")
        let row: [String: Any] = ["agent": "claude", "state": working ? "tool" : "done", "project": project,
                                  "ts": Int(Date().timeIntervalSince1970), "started": true]
        try! JSONSerialization.data(withJSONObject: row).write(to: url)
        return Session(fileURL: url)!
    }

    private func reading(_ used: Double, resets: Date) -> UsageCenter.Reading {
        UsageCenter.Reading(provider: "Claude", text: "",
                            windows: [UsageWindow(name: "5h", usedPercent: used, resetsAt: resets)])
    }

    @Test func aRiseIsSplitAmongWhoWasWorking() {
        let a = UsageAttribution()
        let t0 = Date()
        let resets = t0.addingTimeInterval(10_000)
        a.record([reading(10, resets: resets)], now: t0)
        a.observe([session("1", project: "parser", working: true),
                   session("2", project: "api", working: true),
                   session("3", project: "idle", working: false)], now: t0)
        a.record([reading(16, resets: resets)], now: t0.addingTimeInterval(60))
        let shares = a.shares(provider: "Claude", window: reading(16, resets: resets).windows[0])
        #expect(Set(shares.map(\.label)) == ["parser", "api"])
        #expect(shares.allSatisfy { $0.percent == 3 })
    }

    @Test func aPointBackAndForthIsSpentOnce() {
        let a = UsageAttribution()
        let t0 = Date()
        let resets = t0.addingTimeInterval(10_000)
        for (i, used) in [10.0, 14, 13, 14, 12, 15].enumerated() {
            a.record([reading(used, resets: resets)], now: t0.addingTimeInterval(Double(i)))
        }
        #expect(a.shares(provider: "Claude", window: reading(15, resets: resets).windows[0])
                == [.init(label: UsageAttribution.elsewhere, percent: 5)])
    }

    @Test func nobodyWorkingIsElsewhere() {
        let a = UsageAttribution()
        let t0 = Date()
        let resets = t0.addingTimeInterval(10_000)
        a.record([reading(10, resets: resets)], now: t0)
        a.record([reading(12, resets: resets)], now: t0.addingTimeInterval(60))
        #expect(a.shares(provider: "Claude", window: reading(12, resets: resets).windows[0])
                == [.init(label: UsageAttribution.elsewhere, percent: 2)])
    }

    @Test func aResetStartsTheTallyOver() {
        let a = UsageAttribution()
        let t0 = Date()
        a.record([reading(10, resets: t0.addingTimeInterval(100))], now: t0)
        a.record([reading(14, resets: t0.addingTimeInterval(100))], now: t0.addingTimeInterval(30))
        let next = t0.addingTimeInterval(18_100)
        a.record([reading(1, resets: next)], now: t0.addingTimeInterval(200))
        #expect(a.shares(provider: "Claude", window: reading(1, resets: next).windows[0]).isEmpty)
    }

    @Test func theLineNamesThreeAndFoldsTheRest() {
        let line = UsageAttribution.line([.init(label: "a", percent: 9), .init(label: "b", percent: 4),
                                          .init(label: "c", percent: 2), .init(label: "d", percent: 1)])
        #expect(line == "a 9% · b 4% · c 2% · others 1%")
    }
}

@Suite struct UsageStaleTests {
    @Test func oldNumbersAreStale() {
        let now = Date()
        var r = UsageCenter.Reading(provider: "Codex", text: "")
        #expect(!r.isStale(now: now))
        r.asOf = now.addingTimeInterval(-30 * 60)
        #expect(r.isStale(now: now))
        r.asOf = now.addingTimeInterval(-60)
        #expect(!r.isStale(now: now))
    }
}

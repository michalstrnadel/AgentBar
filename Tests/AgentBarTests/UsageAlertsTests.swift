import Foundation
import Testing
@testable import AgentBar

@Suite struct UsageAlertsTests {
    private func reading(_ used: Double, resets: Date? = Date().addingTimeInterval(3600)) -> UsageCenter.Reading {
        UsageCenter.Reading(provider: "Claude", text: "",
                            windows: [UsageWindow(name: "5h", usedPercent: used, resetsAt: resets)],
                            asOf: Date())
    }

    @Test func limitReachedOnlyOnTheEdgeAndOnlyWhileAway() {
        let prev = ["Claude|5h": 97.0]
        let (away, _) = Notifier.limitEvents(previous: prev, readings: [reading(100)], away: true, enabled: true)
        #expect(away.count == 1)
        #expect(away.first?.title == "Claude session (5 h) limit reached")
        let (here, _) = Notifier.limitEvents(previous: prev, readings: [reading(100)], away: false, enabled: true)
        #expect(here.isEmpty)
        let (again, _) = Notifier.limitEvents(previous: ["Claude|5h": 100], readings: [reading(100)],
                                              away: true, enabled: true)
        #expect(again.isEmpty)
    }

    @Test func resetAfterANearlySpentWindow() {
        let (events, seen) = Notifier.limitEvents(previous: ["Claude|5h": 95], readings: [reading(2)],
                                                  away: true, enabled: true)
        #expect(events.first?.title == "Claude session (5 h) limit is back")
        #expect(seen["Claude|5h"] == 2)
    }

    @Test func offMeansNothingButStillTracks() {
        let (events, seen) = Notifier.limitEvents(previous: ["Claude|5h": 97], readings: [reading(100)],
                                                  away: true, enabled: false)
        #expect(events.isEmpty)
        #expect(seen["Claude|5h"] == 100)
    }

    @Test func firstSightingIsABaseline() {
        let (events, _) = Notifier.limitEvents(previous: [:], readings: [reading(100)], away: true, enabled: true)
        #expect(events.isEmpty)
    }

    @Test func statusPageParses() {
        let ok = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)
        let bad = Data(#"{"status":{"indicator":"major","description":"Partial System Outage"}}"#.utf8)
        #expect(ProviderStatus.parse(ok, provider: "Anthropic")?.isTrouble == false)
        let s = ProviderStatus.parse(bad, provider: "OpenAI")
        #expect(s?.isTrouble == true && s?.description == "Partial System Outage")
        #expect(ProviderStatus.parse(Data("nope".utf8), provider: "x") == nil)
    }

    @Test func historyKeepsOnlyMovesAndHeartbeats() {
        let a = UsageHistory.Sample(t: 0, p: "Claude", w: "5h", u: 10, r: 100)
        #expect(UsageHistory.worthKeeping(a, after: nil))
        #expect(!UsageHistory.worthKeeping(UsageHistory.Sample(t: 60, p: "Claude", w: "5h", u: 10, r: 100), after: a))
        #expect(UsageHistory.worthKeeping(UsageHistory.Sample(t: 60, p: "Claude", w: "5h", u: 11, r: 100), after: a))
        #expect(UsageHistory.worthKeeping(UsageHistory.Sample(t: 600, p: "Claude", w: "5h", u: 10, r: 100), after: a))
    }
}

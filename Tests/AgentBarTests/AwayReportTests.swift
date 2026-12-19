import Foundation
import Testing
@testable import AgentBar

/// The While You Were Away report: who finished, failed or waits, over a span,
/// from the history, the live rows and the ledger.
@Suite struct AwayReportTests {
    private func history(_ id: String, state: String, ended: TimeInterval, project: String = "p",
                         extra: String = "") -> HistoryStore.Record {
        HistoryStore.Record(jsonLine:
            #"{"agent":"claude","sessionId":"\#(id)","project":"\#(project)","cwd":"/\#(project)","startedAt":1,"endedAt":\#(Int(ended)),"state":"\#(state)"\#(extra)}"#)!
    }
    private func row(_ json: String) -> DecisionLedger.Record { DecisionLedger.Record(jsonLine: json)! }

    @Test func sessionsThatEndedInTheSpanAndLiveOnesThatWait() {
        let hist = [
            history("a", state: "done", ended: 1_500, extra: #","change":{"files":3,"added":20,"removed":5},"costUsd":0.5"#),
            history("b", state: "error", ended: 1_600),
            history("old", state: "done", ended: 500),
            history("c", state: "done", ended: 1_700),
        ]
        let live = [
            AwayReport.Live(id: "c", agent: "claude", project: "p", state: "question", ts: 1_800),
            AwayReport.Live(id: "d", agent: "codex", project: "q", state: "tool", ts: 1_900, costUsd: 1.25),
            AwayReport.Live(id: "idle", agent: "claude", state: "idle", ts: 1_900),
            AwayReport.Live(id: "before", agent: "claude", state: "permission", ts: 100),
        ]
        let r = AwayReport.make(since: 1_000, until: 2_000, history: hist, live: live, ledger: [])
        #expect(r.rows.map(\.sessionId) == ["c", "b", "d", "a"])
        #expect(r.rows.map(\.outcome) == [.waiting, .failed, .working, .done])
        #expect(r.done == 1 && r.failed == 1 && r.waiting == 1 && r.working == 1)
        #expect(r.filesChanged == 3)
        #expect(r.cost == 1.75)
        #expect(r.headline == "1 done · 1 failed · 1 waiting on you · 1 still working")
        #expect(r.rows[0].subject.isLive)
    }

    @Test func rulesYouAndTripsAreCountedPerSession() {
        let hist = [history("a", state: "done", ended: 1_500)]
        let ledger = [
            row(#"{"ts":1100,"sessionId":"a","shape":"bash:rm","decision":"deny","via":"rule","rule":"r"}"#),
            row(#"{"ts":1150,"sessionId":"a","shape":"bash:rm","decision":"watch","via":"rule","rule":"r"}"#),
            row(#"{"ts":1200,"sessionId":"a","shape":"bash:ls","decision":"allow","via":"phone"}"#),
            row(#"{"ts":1250,"sessionId":"gone","shape":"bash:ls","decision":"allow","via":"rule"}"#),
            row(#"{"ts":900,"sessionId":"a","shape":"bash:ls","decision":"allow","via":"rule"}"#),
            row(#"{"ts":1300,"shape":"trip","decision":"trip","event":"trip","detail":"{\"session\":\"a\",\"wire\":\"loop\",\"count\":8}"}"#),
            row(#"{"ts":1310,"shape":"trip","decision":"trip","event":"trip","detail":"{\"session\":\"zz\",\"wire\":\"canary\"}"}"#),
            row(#"{"ts":1320,"shape":"stop","decision":"stop","event":"stop"}"#),
            row(#"{"ts":1330,"shape":"rewind","decision":"rewind","event":"rewind"}"#),
        ]
        let r = AwayReport.make(since: 1_000, until: 2_000, history: hist, live: [], ledger: ledger)
        #expect(r.rows.first?.byRules == 1)
        #expect(r.rows.first?.byYou == 1)
        #expect(r.byRules == 2)
        #expect(r.byYou == 1)
        #expect(r.rows.first?.trips == ["Loop: the same command ran 8 times in a row"])
        #expect(r.otherTrips == ["Canary: a decoy secret showed up in a tool's output"])
        #expect(r.trips == 2)
        #expect(r.stops == 1 && r.rewinds == 1)
    }

    @Test func nothingInTheSpanIsEmpty() {
        let r = AwayReport.make(since: 1_000, until: 2_000, history: [history("a", state: "done", ended: 10)],
                                live: [], ledger: [])
        #expect(r.isEmpty)
        #expect(r.headline == "Nothing finished")
    }

    @Test func overnightIsEightPMToNineAMClippedToNow() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Prague")!
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> TimeInterval {
            cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))!.timeIntervalSince1970
        }
        // In the morning, after nine: the night just gone, whole.
        #expect(AwayReport.night(now: at(19, 10), calendar: cal) == (at(18, 20), at(19, 9)))
        // Before nine: the night so far.
        #expect(AwayReport.night(now: at(19, 7), calendar: cal) == (at(18, 20), at(19, 7)))
        // After eight in the evening: tonight so far.
        #expect(AwayReport.night(now: at(19, 22), calendar: cal) == (at(19, 20), at(19, 22)))
    }

    @Test func sinceYouLeftRunsToNow() {
        let span = AwayReport.Span.sinceAway(from: 100, to: 400)
        #expect(span.bounds(now: 900) == (100, 900))
        #expect(AwayReport.Span.day.bounds(now: 100_000) == (13_600, 100_000))
    }

    @Test func anAbsenceIsRememberedOnlyWhenItWasLongEnough() {
        let spans = AwaySpans()
        #expect(spans.step(idle: 300, now: 1_000) == nil)        // left at 700
        #expect(spans.step(idle: 2_000, now: 2_700) == nil)
        let back = spans.step(idle: 5, now: 3_000)
        #expect(back?.from == 700 && back?.to == 2_995)
        // A short break is not an absence.
        #expect(spans.step(idle: 200, now: 4_000) == nil)
        #expect(spans.step(idle: 1, now: 4_100) == nil)
    }

    @Test func anImageSaysWhatTrippedButNotWhatItQuoted() {
        #expect(AwayReport.shortTrip("Policy: a write to secrets/.env was refused") == "Policy tripwire went off")
        #expect(AwayReport.shortTrip("Tripped") == "Tripped")
    }
}

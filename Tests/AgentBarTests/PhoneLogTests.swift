import Foundation
import Testing
@testable import AgentBar

@Suite struct PhoneLogTests {
    private func row(_ ts: Double, _ decision: String, _ display: String, via: String = "app", rule: String = "") -> DecisionLedger.Record {
        var r = DecisionLedger.Record()
        (r.ts, r.decision, r.display, r.via, r.rule) = (ts, decision, display, via, rule)
        (r.agent, r.project, r.sessionId, r.shape) = ("claude", "shop", "s", "bash:x")
        return r
    }
    private func fact(_ ts: Double, _ f: [String: Any], via: String = "phone") throws -> DecisionLedger.Record {
        var f = f
        f["ts"] = ts * 1000; f["via"] = via
        return try #require(EventsIngest.row(f, id: "event:\(ts)"))
    }
    private func log(_ rows: [DecisionLedger.Record], rules: [String: String] = [:]) -> [LinkEvent] {
        PhoneLog.all(ledger: rows, history: [], awake: [], rules: rules)
    }

    @Test func sentences() throws {
        let e = log([row(1000, "allow", "Bash: npm test"), row(2000, "deny", "Edit: src/a.ts", via: "phone"),
                     row(3000, "answer", "Question: Which one?", via: "cli"), row(4000, "allow", "Bash: git status", via: "rule", rule: "r1"),
                     row(5000, "watch", "Bash: x", via: "rule"), row(6000, "defer", "Bash: x"),
                     row(7000, "allow", "Bash: ls", via: "claude"), row(8000, "deny", "Bash: curl x", via: "claude"),
                     try fact(9000, ["kind": "stop"]), try fact(9500, ["kind": "stop"], via: "tripwire:loop"),
                     try fact(10000, ["kind": "rewind", "files": 1, "to": "abc", "top": "/x/shop"]),
                     try fact(11000, ["kind": "prompt", "text": "fix it", "session": "s"]),
                     try fact(12000, ["kind": "trip", "wire": "loop", "count": 8, "action": "paused", "what": "npm test"])], rules: ["r1": "Reading is fine"])
        #expect(e.reversed().map(\.title) == ["Allowed `npm test`", "Denied an edit of `src/a.ts`", "Answered “Which one?”", "Allowed `git status`",
                                              "Claude Code refused `curl x`", "Stopped every agent", "A command repeated past your loop limit",
                                              "Rewound 1 file", "Sent “fix it”", "Loop: the same command ran 8 times in a row — npm test"])
        #expect(e.reversed().map(\.kind) == [.allowed, .denied, .answered, .rule, .denied, .stopped, .stopped, .rewound, .prompt, .alarm])
        #expect(e.reversed().prefix(4).map(\.by) == ["app", "phone", "terminal", "Reading is fine"])
        #expect(e.last?.detail == "shop")
        #expect(Set(e.map(\.id)).count == e.count)
    }

    @Test func finishedWorkSaysHowLong() throws {
        let line = { (s: String, state: String, decayed: Bool) in
            HistoryStore.Record(jsonLine: #"{"agent":"codex","sessionId":"\#(s)","project":"shop","cwd":"/x/shop","label":"","prompt":"Fix the login","model":"","startedAt":1000,"endedAt":1600,"state":"\#(state)","decayed":\#(decayed),"spans":[[1000,1100],[1200,1250]]}"#)
        }
        let h = [line("a", "done", false), line("b", "error", false), line("c", "done", true)].compactMap { $0 }
        try #require(h.count == 3)
        let e = PhoneLog.all(ledger: [], history: h, awake: [.init(id: "w", start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600), kind: .agents)])
        #expect(e.map(\.title) == ["Kept the Mac awake", "Failed “Fix the login”", "Finished “Fix the login”"])
        #expect(e.map(\.seconds) == [3600, 150, 150])
        #expect(e.map(\.kind) == [.awake, .failed, .finished])
    }

    @Test func noSecrets() {
        let e = log([row(1, "allow", "Bash: curl -H 'Authorization: Bearer abcdef0123456789' x")])
        #expect(e.first.map { !$0.title.contains("abcdef0123456789") } == true)
    }

    @Test func quickSuccessionsAreOneThing() {
        let same = log((0..<5).map { row(1000 + Double($0) * 10, "allow", "Bash: npm test") })
        #expect(same.map(\.title) == ["Allowed `npm test` 5 times"])
        #expect(same.first?.ts == 1040)
        let burst = log(["a", "b", "c", "a", "d"].enumerated().map { row(1000 + Double($0.offset) * 10, "allow", "Bash: \($0.element)") })
        #expect(burst.map(\.title) == ["Allowed 5 requests"])
        #expect(burst.first?.detail == "shop: `d`, `a` and 2 more")
        // Two different ones stay two, and a pause parts them.
        #expect(log([row(1, "allow", "Bash: a"), row(5, "allow", "Bash: b")]).count == 2)
        #expect(log([row(1, "allow", "Bash: a"), row(500, "allow", "Bash: a")]).count == 2)
        // One more row leaves the group known by the same id.
        let more = log((0..<6).map { row(1000 + Double($0) * 10, "allow", "Bash: npm test") })
        #expect(more.first?.id == same.first?.id)
    }

    @Test func pagesMeetWithoutAGap() {
        // Three share each second, sixty is not a multiple of what fits.
        let all = (0..<200).map { i in LinkEvent(id: "\(i)", ts: Double(1000 - i / 7), kind: .alarm, title: "", detail: "") }
        var got: [String] = [], before: Double?, pages = 0
        repeat {
            let p = PhoneLog.page(all, before: before)
            #expect(p.before == before)
            got += p.events.map(\.id); before = p.more; pages += 1
        } while before != nil && pages < 10
        #expect(got == all.map(\.id))
        #expect(pages == 4)
        #expect(PhoneLog.page([], before: nil) == LinkLog(before: nil, events: [], more: nil))
    }
}

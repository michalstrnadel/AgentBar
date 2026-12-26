import Foundation
import Testing
@testable import AgentBar

/// Since last time: the sentences, the facts under them, and that the Mac's page and the
/// phone count alike.
@Suite struct SinceFactsTests {
    private func item(_ id: String, _ p: LinkSince.Part, _ task: String, _ fact: String? = nil, project: String = "shop") -> LinkSince.Item {
        .init(id: id, part: p, task: task, agent: "claude", agentName: "Claude", project: project, at: 1, fact: fact)
    }
    private func since(_ items: [LinkSince.Item], files: Int = 0) -> LinkSince {
        var s = LinkSince(since: 0, until: 9, items: items)
        s.done = s.of(.done).count; s.wrong = s.of(.wrong).count; s.waits = s.of(.waits).count; s.files = files
        return s
    }
    private func live(_ id: String, _ state: String, stuck: LinkStuck? = nil) -> LinkSession {
        LinkSession(id: id, agent: "claude", agentName: "Claude", state: state, label: "", project: "shop", startedAt: 0, ts: 1, prompt: "", recap: "", activity: [],
                    subagents: 0, collision: false, cloud: false, stuck: stuck)
    }

    @Test func nothingHappened() { #expect(since([]).sentences().isEmpty && since([]).isEmpty) }

    @Test func oneOfEach() {
        let s = since([item("a", .done, "Login fix", "all 48 tests passed"), item("b", .wrong, "", "stopped with an error"), item("c", .waits, "Apple Pay", "wants to run a command")])
        #expect(s.sentences().map(\.text) == ["“Login fix” is done, all 48 tests passed.", "Claude in shop stopped with an error.", "“Apple Pay” wants to run a command."])
    }
    @Test func twoAreNamedAndManyAreCounted() {
        #expect(since([item("a", .done, "Login fix", "x"), item("b", .done, "Docs")]).sentences().map(\.text) == ["“Login fix” and “Docs” are done."])
        #expect(since((0 ..< 7).map { item("\($0)", .done, "T\($0)") }, files: 31).sentences().map(\.text) == ["7 tasks are done, 31 files changed."])
        #expect(since((0 ..< 3).map { item("\($0)", .waits, "T") }).sentences().map(\.text) == ["3 agents wait for you."])
        // Two long names are counted too.
        let long = "Move the payment method selector out of the…"
        #expect(since([item("a", .done, long), item("b", .done, long)], files: 1_318).sentences()[0].text == "2 tasks are done, 1,318 files changed.")
        // Two that ended alike say how.
        let two = since([item("a", .wrong, "A", "stopped with an error"), item("b", .wrong, "B", "stopped with an error")])
        #expect(two.sentences()[0].text == "“A” and “B” both stopped with an error.")
    }
    @Test func neverMoreThanThreeSentences() {
        #expect(since((0 ..< 30).map { item("\($0)", LinkSince.Part.allCases[$0 % 3], "T") }).sentences().count == 3)
    }
    @Test func namesStayAtHomeInAPicture() {
        #expect(since([item("a", .done, "Quiet plan", "x")]).sentences(names: false).map(\.text) == ["1 task is done."])
    }

    @Test func whatWasSettledMeanwhileIsNotSaid() {
        let s = since([item("a", .waits, "A"), item("b", .waits, "B"), item("c", .wrong, "C"), item("d", .wrong, "D"), item("e", .wrong, "E")])
        let now = s.now([live("a", "tool"), live("b", "permission"), live("c", "tool"), live("d", "tool", stuck: LinkStuck(id: "x", text: "y"))])
        #expect(now.of(.waits).map(\.id) == ["b"] && now.waits == 1)
        // Started again it is no trouble; still in its circle, or gone after it failed, it is.
        #expect(now.of(.wrong).map(\.id) == ["d", "e"] && now.wrong == 2)
        #expect(s.without([.waits]).waits == 0 && s.without([.waits]).wrong == 3)
    }

    private func history(_ id: String, _ state: String, _ ended: Int, _ extra: String = "") -> HistoryStore.Record {
        HistoryStore.Record(jsonLine: #"{"agent":"claude","sessionId":"\#(id)","project":"shop","cwd":"/shop","startedAt":1,"endedAt":\#(ended),"state":"\#(state)","prompt":"Task \#(id)"\#(extra)}"#)!
    }

    @Test func thePhoneCountsWhatTheMacCounts() {
        let all = [history("a", "done", 1_500, #","change":{"files":3,"added":20,"removed":5}"#), history("b", "error", 1_600),
                   history("c", "done", 1_700), history("old", "done", 500)]
        let r = AwayReport.make(since: 1_000, until: 2_000, history: all, live: [.init(id: "w", agent: "claude", project: "shop", state: "question", ts: 1_800)], ledger: [])
        let s = SinceFacts.make(r, now: .init()) { _, _ in TaskFacts() }
        #expect(s.done == r.done && s.wrong == r.failed && s.waits == r.waiting && s.files == r.filesChanged)
        #expect(s.of(.done).map(\.task).sorted() == ["Task a", "Task c"])
        // A last test run that was red is not "done": the one moves, the sum stays.
        let t = SinceFacts.make(r, now: .init()) { row, _ in TaskFacts(tests: row.sessionId == "c" ? .init(ran: 48, failed: 2) : nil) }
        #expect(t.done + t.wrong == r.done + r.failed && t.of(.wrong).contains { $0.fact == "ended with 2 of 48 tests failing" })
        #expect(t.sentences().first?.text == "“Task a” is done, 3 files changed.")
    }

    @Test func namesAreShortAndCovered() {
        #expect(SinceFacts.short("Fix the login.\nIt fails") == "Fix the login")
        #expect(SinceFacts.short("/compact") == "" && SinceFacts.short("<system>x") == "" && SinceFacts.short("  \n") == "")
        let long = SinceFacts.short("Move the payment method selector out of the legacy form and keep the events")
        #expect(long.count <= 48 && long.hasSuffix("…") && !long.hasSuffix(" …"))
        // Shaped like a token, and none.
        let shaped = "ghp_" + String(repeating: "a1", count: 18)
        #expect(!SinceFacts.name("use \(shaped) now", most: 100).contains(shaped))
    }

    @Test func aRunnersOwnSummary() {
        typealias T = TaskFacts.Tests
        #expect(T.of("Executed 0 tests, with 0 failures (0 unexpected)\n✔ Test run with 48 tests in 6 suites passed after 2.1 seconds.") == T(ran: 48, failed: 0))
        #expect(T.of("✘ Test \"a\" failed after 1 seconds with 1 issue.\n✘ Test run with 48 tests failed after 2 seconds with 3 issues.") == T(ran: 48, failed: 1))
        #expect(T.of("\t Executed 12 tests, with 2 failures (0 unexpected) in 1.2 seconds") == T(ran: 12, failed: 2))
        #expect(T.of("Tests:       2 failed, 46 passed, 48 total") == T(ran: 48, failed: 2))
        #expect(T.of("      Tests  46 passed (46)") == T(ran: 46, failed: 0))
        #expect(T.of("===== 2 failed, 5 passed in 1.23s =====") == T(ran: 7, failed: 2))
        #expect(T.of("test result: ok. 4 passed; 0 failed; 0 ignored\ntest result: FAILED. 3 passed; 1 failed; 0 ignored") == T(ran: 8, failed: 1))
        #expect(T.of("# tests 5\n# pass 4\n# fail 1") == T(ran: 5, failed: 1))
        #expect(T.of("all tests passed, trust me") == nil && T.of("Executed 0 tests, with 0 failures") == nil)
    }

    @Test func theEndOfATranscript() {
        func result(_ at: String, _ s: String) -> String {
            #"{"type":"user","timestamp":"\#(at)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"\#(s)"}]}}"#
        }
        let lines = [result("2026-12-20T09:00:00Z", "✔ Test run with 9 tests passed after 2 seconds."), #"{"type":"ai-title","aiTitle":"Fix login redirect."}"#]
        let since = ISO8601DateFormatter().date(from: "2026-12-20T10:00:00Z")!.timeIntervalSince1970
        let f = TaskFacts.of(Data(lines.joined(separator: "\n").utf8), codex: false, since: since)
        // The run was before; nobody is told of it as news.
        #expect(f.title == "Fix login redirect" && f.tests == nil)
        let more = lines + [result("2026-12-20T11:00:00Z", "✔ Test run with 48 tests passed after 2 seconds.")]
        #expect(TaskFacts.of(Data(more.joined(separator: "\n").utf8), codex: false, since: since).tests == .init(ran: 48, failed: 0))
    }

    // MARK: - Old and new

    @Test func anOlderPeerSkipsTheWords() throws {
        // What each side does with a word it does not know is what it does with this one.
        #expect(LinkProtocol.decode(PhoneMessage.self, Data(#"{"wantNobodyKnows":{"_0":1}}"#.utf8)) == nil)
        let ask = PhoneMessage.wantSince(12)
        #expect(LinkProtocol.decode(PhoneMessage.self, LinkProtocol.encode(ask)) == ask)
        // A session and a wish without the new fields.
        func without(_ d: Data, _ k: String) throws -> Data {
            var o = try #require(JSONSerialization.jsonObject(with: d) as? [String: Any])
            o[k] = nil
            return try JSONSerialization.data(withJSONObject: o)
        }
        let s = live("a", "tool", stuck: LinkStuck(id: "x", text: "y"))
        let bare = try #require(LinkProtocol.decode(LinkSession.self, try without(LinkProtocol.encode(s), "stuck")))
        #expect(bare.stuck == nil && bare.id == "a")
        var w = LinkPushWish(token: "ab"); w.stuck = true
        let old = try #require(LinkProtocol.decode(LinkPushWish.self, try without(LinkProtocol.encode(w), "stuck")))
        #expect(!old.wantsStuck(project: "", at: Date()) && w.wantsStuck(project: "", at: Date()))
        // The kinds an older Mac reads are the ones it knows.
        #expect(Set(LinkPushKind.allCases.map(\.rawValue)) == ["waits", "failed", "alarm", "quiet", "limit", "shown"])
    }
}

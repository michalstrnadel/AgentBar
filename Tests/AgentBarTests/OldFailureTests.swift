import Foundation
import Testing
@testable import AgentBar

/// A failed turn is news for a while, a used-up limit never was, and neither is forgotten.
@Suite struct OldFailureTests {
    private let now: TimeInterval = 1_800_000_000

    private func row(_ id: String, _ state: String = "error", age: TimeInterval = 5, _ more: [String: Any] = [:]) throws -> Session {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("old-failure-\(UUID().uuidString)/\(id).json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var o: [String: Any] = ["agent": "claude", "state": state, "label": "API error", "project": "p", "cwd": "/p",
                                "ts": now - age, "started_at": now - 9_000, "started": true]
        o.merge(more) { $1 }
        try JSONSerialization.data(withJSONObject: o).write(to: url)
        return try #require(Session(fileURL: url))
    }
    private var limit: [String: Any] { ["failure": "limit", "label": "Weekly limit, resets Jan 2 at 6am"] }

    @Test func aFreshFailureLeadsAndAnOldOneGoesQuiet() throws {
        let fresh = OldFailure.settle([try row("a", age: OldFailure.news - 1)], now: now)[0]
        #expect(fresh.state == .error && fresh.failure == nil && fresh.failed)
        let old = OldFailure.settle([try row("a", age: OldFailure.news)], now: now)[0]
        #expect(old.state == .idle && old.failed && old.priority == 0)
        #expect(old.label == "Failed earlier: API error" && old.failure == "API error")
        #expect(OldFailure.settle([try row("a", age: 999, ["label": ""])], now: now)[0].label == "Failed earlier")
    }

    @Test func aUsedUpLimitIsQuietAtOnce() throws {
        let s = OldFailure.settle([try row("a", "error", age: 5, limit)], now: now)[0]
        #expect(s.state == .idle && s.failed && s.label == "Weekly limit, resets Jan 2 at 6am")
        #expect(try row("a", "thinking", age: 5, limit).hitLimit == false, "a mark left on a working row says nothing")
    }

    @Test func aSessionOpenedAfterItInTheSameFolderQuietsIt() throws {
        let bad = try row("a", age: 60)
        func state(_ other: Session) -> Session.State { OldFailure.settle([bad, other], now: now)[0].state }
        #expect(state(try row("b", "thinking", age: 5, ["started_at": now - 30])) == .idle)
        #expect(state(try row("b", "thinking")) == .error, "it was at work before the failure")
        #expect(state(try row("b", "thinking", age: 5, ["started_at": now - 30, "cwd": "/q"])) == .error)
        #expect(state(try row("b", "thinking", age: 5, ["started_at": now - 30, "agent": "codex"])) == .error)
        #expect(state(try row("b", "error", age: 5, ["started_at": now - 30])) == .error, "that one failed too")
    }

    @Test func theHistoryStillCountsItOnce() throws {
        let working = try row("a", "tool"), quiet = OldFailure.settle([try row("a", "error", age: 5, limit)], now: now)[0]
        let out = HistoryStore.records(from: ["a": working], to: [quiet], now: now)
        #expect(out.count == 1 && out[0].state == "error" && !out[0].decayed && out[0].label == quiet.failure)
        #expect(HistoryStore.records(from: ["a": quiet], to: [quiet], now: now).isEmpty)
        let red = try row("a"), grown = OldFailure.settle([try row("a", age: 700)], now: now)[0]
        #expect(HistoryStore.records(from: ["a": red], to: [grown], now: now).isEmpty)
        #expect(HistoryStore.records(from: ["a": grown], to: [], now: now).first?.state == "error")
    }

    @Test func aLimitIsToldOnceAndAnAgedFailureNotAgain() throws {
        let quiet = OldFailure.settle([try row("a", "error", age: 5, limit)], now: now)[0], grown = OldFailure.settle([try row("a", age: 700)], now: now)[0]
        let told = Notifier.failureEvents(previous: ["a": .tool], sessions: [quiet], enabled: true)
        #expect(told.map(\.title) == ["p reached its limit"] && told.map(\.body) == ["Weekly limit, resets Jan 2 at 6am"])
        #expect(Notifier.failureEvents(previous: ["a": .idle], sessions: [quiet], enabled: true).isEmpty)
        #expect(Notifier.failureEvents(previous: [:], sessions: [quiet], enabled: true).isEmpty)
        #expect(Notifier.failureEvents(previous: ["a": .error], sessions: [grown], enabled: true).isEmpty)
        #expect(PhonePushWords.failed(quiet, discreet: false).note.body == "Weekly limit, resets Jan 2 at 6am")
    }
}

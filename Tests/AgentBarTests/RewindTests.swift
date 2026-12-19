import Foundation
import Testing
@testable import AgentBar

/// Rewind's app side: facts from `events.d` sealed into the ledger once each, kept
/// out of every count of decisions, and the engine's answers read as they are.
/// The engine itself is tested end to end by Scripts/test/rewind-test.sh.
@Suite struct RewindTests {
    private let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rewind-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("events.d"), withIntermediateDirectories: true)
    }

    private func dropFact(_ name: String, _ fact: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: fact)
        try data.write(to: dir.appendingPathComponent("events.d/\(name)"))
    }

    private let fact: [String: Any] = ["ts": 1_766_000_000_000, "kind": "rewind", "via": "cli", "repo": "0123456789abcdef",
                                       "top": "/Users/x/proj", "to": "3f2a1b9c00", "before": "aa", "files": 14,
                                       "sessions": ["s1"], "external": 1]

    @Test func aFactBecomesOneEventRowAndTheFileGoes() throws {
        try dropFact("1-1.json", fact)
        let ledger = dir.appendingPathComponent("decisions.jsonl")
        let ingest = EventsIngest(dir: dir.appendingPathComponent("events.d"), ledgerURL: ledger)
        #expect(ingest.ingestNow() == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("events.d/1-1.json").path))
        let events = DecisionLedger.events(url: ledger)
        #expect(events.count == 1)
        #expect(events[0].event == "rewind")
        #expect(events[0].via == "cli")
        #expect(events[0].project == "proj")
        #expect(events[0].display == "Rewound to 3f2a1b9c · 14 files · 1 not undone")
        #expect(events[0].detail.contains("\"files\":14"))
    }

    @Test func theSameFileIsNeverWrittenTwice() throws {
        let ledger = dir.appendingPathComponent("decisions.jsonl")
        let ingest = EventsIngest(dir: dir.appendingPathComponent("events.d"), ledgerURL: ledger)
        try dropFact("2-2.json", fact)
        ingest.ingestNow()
        // A delete that failed leaves the file; the next pass must not write it again.
        try dropFact("2-2.json", fact)
        #expect(ingest.ingestNow() == 0)
        #expect(DecisionLedger.events(url: ledger).count == 1)
    }

    @Test func noCounterOfDecisionsSeesAnEvent() throws {
        let ledger = dir.appendingPathComponent("decisions.jsonl")
        var decision = DecisionLedger.Record()
        decision.ts = 1_766_000_000; decision.shape = "bash:ls"; decision.decision = "allow"; decision.via = "app"
        DecisionLedger.append([decision], to: ledger)
        try dropFact("3-3.json", fact)
        EventsIngest(dir: dir.appendingPathComponent("events.d"), ledgerURL: ledger).ingestNow()
        #expect(DecisionLedger.read(url: ledger).map(\.decision) == ["allow"])
        #expect(DecisionLedger.all(url: ledger).count == 2)
    }

    @Test func anUnknownKindIsReadAndDropped() {
        #expect(EventsIngest.row(["kind": "teleport", "ts": 1], id: "event:x") == nil)
        #expect(EventsIngest.row(["kind": "rewind", "ts": 1], id: "event:y") != nil)
    }

    @Test func theEnginesAnswerIsReadAsItIs() {
        let o: [String: Any] = ["ok": true, "restored": ["a.txt"], "removed": ["b.txt", "c.txt"],
                                "sessions": [["id": "s1", "agent": "claude", "files": 2], ["id": "s2", "agent": "codex", "files": 1]],
                                "notUndone": [["cmd": "git push", "hint": "Pushed to a remote"]], "before": "abc"]
        let r = Rewind.outcome(o)
        #expect(r.ok)
        #expect(r.files == 3)
        #expect(r.sessions.count == 2)
        #expect(r.notUndone.first?.hint == "Pushed to a remote")
        #expect(r.before == "abc")
        let p = Rewind.point(["id": "3f2a1b9c1234", "ts": 1_766_000_000_000, "reason": "pre-shell", "files": 3])
        #expect(p?.short == "3f2a1b9c")
        #expect(p?.why == "Before a command")
    }

    @Test func words() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(Rewind.age(Date(timeIntervalSince1970: 9_990), now: now) == "just now")
        #expect(Rewind.ago(Date(timeIntervalSince1970: 9_990), now: now) == "just now")
        #expect(Rewind.ago(Date(timeIntervalSince1970: 9_880), now: now) == "2 min ago")
        #expect(Rewind.age(Date(timeIntervalSince1970: 9_880), now: now) == "2 min")
        #expect(Rewind.delta(Rewind.Status(isProtected: true)) == nil)
        #expect(Rewind.delta(Rewind.Status(isProtected: true, lastPoint: nil, files: 2, added: 320, removed: 80)) == "+320 −80")
    }
}

import Foundation
import Testing
@testable import AgentBar

/// A brake for exactly one session, offered only where its hook said that it works.
@Suite @MainActor struct StopOneTests {
    private let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("stop-one-\(UUID().uuidString)", isDirectory: true)
    private var folder: URL { root.appendingPathComponent("stops.d", isDirectory: true) }
    private let desks = Desks(folder: DeskFolder(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("no-desks-\(UUID().uuidString)")))
    private let now = Date().timeIntervalSince1970

    private func row(_ id: String, _ more: [String: Any] = [:]) throws -> Session {
        let dir = root.appendingPathComponent("state.d", isDirectory: true), url = dir.appendingPathComponent(id + ".json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var o: [String: Any] = ["agent": "claude", "state": "tool", "label": "Running command", "cwd": "/p", "ts": Int(now) - 5, "stops": true]
        o.merge(more) { $1 }
        try JSONSerialization.data(withJSONObject: o).write(to: url)
        return try #require(Session(fileURL: url))
    }
    private func stop(_ id: String, _ all: [Session], paused: Bool = false) async -> (ok: Bool, said: String, facts: [[String: Any]]) {
        var facts: [[String: Any]] = []
        let r: (Bool, String) = await withCheckedContinuation { c in
            StopOne.stop(id, among: all, via: "phone", desks: desks, folder: folder, paused: paused, record: { facts.append($0) }) { c.resume(returning: ($0, $1)) }
        }
        return (r.0, r.1, facts)
    }

    @Test func itStopsThatOneAndNoOther() async throws {
        let a = try row("a"), b = try row("b")
        let r = await stop("a", [a, b])
        #expect(r.ok && r.said == "Claude stops after the command it is on")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a.json"])
        #expect(StopOne.read("a", folder: folder)?.now == false && StopOne.read("b", folder: folder) == nil)
        // Never the one for all.
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("paused").path))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("a.json").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(r.facts.count == 1 && r.facts[0]["session"] as? String == "a")
        let line = try #require(EventsIngest.row(r.facts[0], id: "event:x"))
        #expect(line.display == "Stopped one session" && PhoneLog.event(line, rules: [:])?.title == "Stopped one agent")
    }

    @Test func itIsOfferedOnlyWhereItWorks() throws {
        func offer(_ more: [String: Any], paused: Bool = false) throws -> String? { StopOne.offer(try row("a", more), desks: desks, paused: paused) }
        #expect(try offer([:]) == "After the command it is on")
        #expect(try offer(["state": "thinking"]) != nil)
        for s in ["idle", "done", "error", "permission", "question"] { #expect(try offer(["state": s]) == nil) }
        // A hook from before, an agent whose hook cannot, work in the cloud, all stopped already.
        #expect(try offer(["stops": false]) == nil && offer(["entrypoint": "cloud"]) == nil && offer([:], paused: true) == nil)
        #expect(StopMenu.shared.item(for: try row("a"), desks: desks, paused: false)?.title == "Stop This Session")
        #expect(StopMenu.shared.item(for: try row("a", ["state": "done"]), desks: desks, paused: false) == nil)
    }

    @Test func whatCannotBeStoppedSaysSoAndNothingIsWritten() async throws {
        let done = try row("a", ["state": "done"]), old = try row("b", ["stops": false]), odd = try row("c")
        for (id, all, paused) in [("a", [done], false), ("b", [old], false), ("gone", [odd], false), ("../c", [odd], false), ("c", [odd], true)] {
            let r = await stop(id, all, paused: paused)
            #expect(!r.ok && !r.said.isEmpty && r.facts.isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func theRowSaysItIsStoppingAndThenStopped() throws {
        let s = try row("a"), at = now
        #expect(StopOne.settle(s, nil).label == "Running command")
        let going = StopOne.settle(s, .init(since: at), now: at + 60)
        #expect(going.stopping && going.state.isWorking && going.label == "Stopping…" && StopOne.offer(going, desks: desks, paused: false) == nil)
        // Interrupted at its desk: Claude Code says nothing after an Escape.
        #expect(StopOne.settle(s, .init(since: at, now: true), now: at + 1).stopping)
        let over = StopOne.settle(s, .init(since: at, now: true), now: at + 4)
        #expect(over.state == .idle && over.label == "Stopped" && over.decayed)
        // It has been heard from since, so it is not over.
        #expect(StopOne.settle(try row("a", ["ts": Int(at) + 2]), .init(since: at, now: true), now: at + 9).stopping)
        #expect(StopOne.settle(try row("a", ["state": "done"]), .init(since: at), now: at + 9).state == .done)
    }

    @Test func aStopGoesWithItsSessionAndABrokenOneStillStops() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("a.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("gone.json"))
        #expect(StopOne.marks(in: folder, rows: ["a", "b"]) == ["a": .init(since: 0)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a.json"])
    }

    @Test func itNeedsNoFaceAndOlderPeersGoOn() throws {
        #expect(!LinkAction.stop(session: "a").needsProof)
        // An older phone or Mac: a field it never sent, and a word it does not know.
        var l = PhoneSnapshot.session(try row("a"), promptBlock: nil)
        #expect(l.stop == nil && !String(decoding: LinkProtocol.encode(l), as: UTF8.self).contains("\"stop\""))
        l.stop = "Right away"
        #expect(LinkProtocol.decode(LinkSession.self, LinkProtocol.encode(l)) == l)
        #expect(LinkProtocol.decode(LinkAction.self, Data(#"{"somethingNewer":{"session":"a"}}"#.utf8)) == nil)
    }
}

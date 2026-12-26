import Foundation
import Testing
@testable import AgentBar

/// `LedgerVerify` reads back the v2 event rows — rewind, stop, resume, trip and
/// tamper — as rows of their own kind: counted, named in the summary, and a row that
/// does not say what it claims to is a gap, never a break. Temporary files and a
/// memory key only.
@Suite(.serialized) struct LedgerVerifyKindsTests {
    private static let now: TimeInterval = 1_789_646_400
    private static let key = Data((0..<32).map { UInt8($0) })

    private func file() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("agentbar-kinds-\(UUID().uuidString).jsonl")
    }

    private func sealer() -> LedgerSeal {
        let s = LedgerSeal(store: MemoryLedgerKeyStore(key: Self.key))
        s.warm()
        return s
    }

    private func decision() -> DecisionLedger.Record {
        var r = DecisionLedger.Record()
        r.ts = Self.now
        r.agent = "claude"
        r.shape = "bash:ls"
        r.decision = "allow"
        r.via = "app"
        return r
    }

    private func event(_ fact: [String: Any], _ name: String) throws -> DecisionLedger.Record {
        try #require(EventsIngest.row(fact, id: "event:\(name)"))
    }

    private static let facts: [[String: Any]] = [
        ["kind": "rewind", "ts": 1_789_646_400_000, "via": "cli", "repo": "r1", "top": "/p", "to": "abcdef123456", "files": 3],
        ["kind": "stop", "ts": 1_789_646_401_000, "via": "app", "soft": 2, "hard": 1, "unstoppable": 0],
        ["kind": "resume", "ts": 1_789_646_402_000, "via": "app", "thawed": 1, "pausedFor": 1000],
        ["kind": "trip", "ts": 1_789_646_403_000, "wire": "loop", "action": "paused", "session": "s1"],
        ["kind": "tamper", "ts": 1_789_646_404_000, "file": "~/.claude/settings.json", "agent": "claude", "change": "removed"],
        ["kind": "prompt", "ts": 1_789_646_405_000, "via": "phone", "session": "s1", "text": "go on"],
        ["kind": "awake", "ts": 1_789_646_406_000, "via": "phone", "change": "off"],
        ["kind": "memory", "ts": 1_789_646_407_000, "via": "phone", "file": "~/.claude/CLAUDE.md", "change": "edited"],
        ["kind": "share", "ts": 1_789_646_408_000, "via": "phone", "change": "started", "port": 3000, "minutes": 60],
        ["kind": "desk", "ts": 1_789_646_409_000, "via": "phone", "change": "ended", "desk": "abcd2345", "session": "s1"],
        ["kind": "computer", "ts": 1_789_646_410_000, "via": "phone", "change": "opened"],
        ["kind": "clean", "ts": 1_789_646_411_000, "via": "app", "projects": 2, "points": 9, "bytes": 1_500_000_000],
        ["kind": "control", "ts": 1_789_646_412_000, "via": "phone", "session": "s1", "agent": "Claude", "change": "Asked for high effort"],
        ["kind": "fix", "ts": 1_789_646_413_000, "via": "auto", "session": "s1", "agent": "Claude", "change": "asked", "pull": "https://github.com/me/shop/pull/7", "number": 7, "commit": "abc", "itself": true],
        ["kind": "merge", "ts": 1_789_646_414_000, "via": "phone", "pull": "https://github.com/me/shop/pull/7", "number": 7, "commit": "abc", "base": "main", "outcome": "merged"],
        ["kind": "line", "ts": 1_789_646_415_000, "via": "app", "change": "opened"],
    ]

    @Test func everyV2KindVerifiesAndIsCounted() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        var rows = [decision(), decision()]
        for (i, f) in Self.facts.enumerated() { rows.append(try event(f, "\(i).json")) }
        #expect(DecisionLedger.append(rows, to: url, seal: seal, now: Self.now))
        seal.flush()
        let r = seal.verify(url: url)
        #expect(r.status == .intact)
        #expect(r.rows == 18)
        #expect(r.kinds == ["decision": 2, "rewind": 1, "stop": 1, "resume": 1, "trip": 1, "tamper": 1, "prompt": 1, "awake": 1, "memory": 1, "share": 1, "desk": 1, "computer": 1, "clean": 1, "control": 1, "fix": 1, "merge": 1, "line": 1])
        #expect(r.events == 16)
        #expect(r.summary.hasPrefix("Intact: 18 rows (2 decisions, 1 rewind, 1 stop, 1 resume, 1 trip, 1 hook change, 1 prompt, 1 keep-awake change, 1 memory change, 1 page share, 1 background session, 1 one-use computer change, 1 backup cleaning, 1 agent change, 1 check-fixing event, 1 merge, 1 fast line change), 18 sealed"))
    }

    @Test func aLedgerOfDecisionsOnlySaysWhatItAlwaysSaid() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        #expect(DecisionLedger.append([decision()], to: url, seal: seal, now: Self.now))
        seal.flush()
        #expect(seal.verify(url: url).summary == "Intact: 1 row, 1 sealed.")
    }

    @Test func anEventThisVersionDoesNotKnowIsAGapNotABreak() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        var r = decision()
        r.event = "teleport"
        r.detail = #"{"kind":"teleport"}"#
        #expect(DecisionLedger.append([r], to: url, seal: seal, now: Self.now))
        seal.flush()
        let report = seal.verify(url: url)
        #expect(report.status == .partial)
        #expect(report.gaps.contains("line 1 records a `teleport` event this version does not know"))
    }

    @Test func anEventMissingWhatItIsAboutIsAGap() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        let tamper = try event(["kind": "tamper", "ts": 1_789_646_404_000, "agent": "claude"], "t.json")
        var lying = decision()
        lying.event = "stop"
        lying.detail = #"{"kind":"resume"}"#
        #expect(DecisionLedger.append([tamper, lying], to: url, seal: seal, now: Self.now))
        seal.flush()
        let report = seal.verify(url: url)
        #expect(report.status == .partial)
        #expect(report.firstBreak == nil)
        #expect(report.gaps.contains("line 1 records a tamper without its file or change"))
        #expect(report.gaps.contains("line 2 says it records a stop but its own fields do not"))
    }

    @Test func anEditedEventRowIsStillABreak() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let seal = sealer()
        let rows = try Self.facts.enumerated().map { try event($0.element, "\($0.offset).json") }
        #expect(DecisionLedger.append(rows, to: url, seal: seal, now: Self.now))
        seal.flush()
        var lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        lines[3] = lines[3].replacingOccurrences(of: "\\\"loop\\\"", with: "\\\"burn\\\"")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        let report = seal.verify(url: url)
        #expect(report.status == .broken)
        #expect(report.firstBreak?.line == 4)
    }

    @Test func tamperAndTripRowsReadAsSentences() {
        #expect(EventsIngest.summary("tamper", ["file": "~/.claude/settings.json", "change": "removed"])
                == "AgentBar's hooks removed from ~/.claude/settings.json")
        #expect(EventsIngest.summary("tamper", ["file": "~/.codex/config.toml", "change": "edited"])
                == "AgentBar's hooks changed in ~/.codex/config.toml")
        #expect(EventsIngest.summary("trip", ["wire": "canary", "action": "paused"]) == "Tripwire canary · paused")
    }
}

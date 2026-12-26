import Foundation
import Testing
@testable import AgentBar

/// What a busy Mac sends its phone, counted in messages and bytes, never in seconds:
/// a loaded machine is slow and still sends the same.
@Suite(.serialized) @MainActor struct PhoneSpeedTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString)")

    /// A session the size of a real one: a prompt, a recap of a few paragraphs, a doing.
    static func session(_ dir: URL, _ i: Int, label: String = "Editing Ledger.swift", ts: Int = 1_000) throws -> Session {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("s\(i).json"), now = Int(Date().timeIntervalSince1970)
        try JSONSerialization.data(withJSONObject: [
            "agent": ["claude", "codex", "gemini"][i % 3], "sessionId": "s\(i)", "state": ["tool", "thinking", "done"][i % 3], "started": true,
            "ts": ts + i, "started_at": now - 600 - 10 * i, "pid": 1, "project": "project-\(i)", "cwd": "/Users/x/project-\(i)", "label": label,
            "prompt": String(repeating: "Find out why the totals are off by a cent. ", count: 6),
            "recap": String(repeating: "The rounding happened twice, once per line and once on the sum. ", count: 12),
        ] as [String: Any]).write(to: url)
        return try #require(Session(fileURL: url))
    }
    private func pair(_ sessions: @escaping () -> [Session]) async throws -> (PhoneHub, PhoneOnAPipe) {
        let phone = PhoneOnAPipe(), pairings = PhonePairings(file: dir.appendingPathComponent("phones.json"))
        pairings.add(phone.pairing)
        let hub = PhoneHub(pairings: pairings, port: 0)
        hub.sessions = sessions
        // As from a relay: at the door a stranger has six seconds, and a loaded Mac takes longer.
        hub.adopt(phone.mac, fromRelay: phone.pairing.id)
        phone.connect()
        _ = try #require(try await phone.until { if case .snapshot(let s) = $0 { s } else { nil } })
        return (hub, phone)
    }
    private func fleet() throws -> [Session] { try (0 ..< 30).map { try Self.session(dir, $0) } }
    private func clean() { try? FileManager.default.removeItem(at: dir) }
    /// The pipe hands over on the main queue; until then nothing has arrived.
    private func settle(_ ok: () -> Bool) async throws { for _ in 0 ..< 400 where !ok() { try await Task.sleep(for: .milliseconds(25)) } }

    /// The Mac's sessions, as the hub finds them each time it looks.
    private final class Fleet { var all: [Session] = [] }

    /// 200 changes in 30 sessions, each sent by itself.
    private func burst(_ hub: PhoneHub, _ mac: Fleet) throws {
        for i in 0 ..< 200 {
            mac.all[i % 30] = try Self.session(dir, i % 30, label: "Editing file \(i)", ts: 2_000 + i)
            hub.push(force: false)
        }
    }

    @Test func aPhoneThatTakesChangesGetsOnlyThoseAndEndsWithTheSamePicture() async throws {
        let mac = Fleet(); mac.all = try fleet(); defer { clean() }
        let (hub, phone) = try await pair { mac.all }
        phone.say(.takesChanges); phone.say(.ping)
        try await settle { phone.got.filter { $0 == .pong }.count == 2 }
        let f = phone.mac.frames, b = phone.mac.bytes
        try burst(hub, mac)
        let bytes = phone.mac.bytes - b
        print("SPEED burst of 200, changes only: \(phone.mac.frames - f) frames, \(bytes) bytes")
        #expect(phone.mac.frames - f == 200)
        // The whole each time is eight megabytes.
        #expect(bytes < 600_000)
        try await settle { phone.picture?.sessions.contains { $0.label == "Editing file 199" } == true }
        #expect(phone.picture?.content == PhoneSnapshot.live(sessions: mac.all, requests: []).content)

        let quiet = phone.mac.bytes
        hub.push(force: false); #expect(phone.mac.bytes == quiet)
        hub.push(force: true)
        print("SPEED heartbeat, changes only: \(phone.mac.bytes - quiet) bytes")
        #expect(phone.mac.bytes - quiet < 200)

        // It lost its place: the whole again, and changes from there on.
        // Counted from here: on a loaded Mac heartbeats sent the whole before it said so first.
        let whole = { phone.got.filter { if case .snapshot = $0 { true } else { false } }.count }
        let before = whole()
        phone.say(.takesChanges)
        try await settle { whole() > before }
        #expect(whole() == before + 1)
    }

    /// By last write they would change places with every label.
    @Test func thoseThatWorkKeepTheirPlaces() throws {
        var all = try fleet(); defer { clean() }
        func order() -> [String] { PhoneSnapshot.live(sessions: all, requests: []).sessions.map(\.id) }
        let was = order()
        #expect(Array(was.prefix(2)) == ["s0", "s1"] && was.suffix(1) == ["s2"])
        for i in [1, 0, 19] { all[i] = try Self.session(dir, i, label: "Another file", ts: 9_000 + i); #expect(order() == was) }
        // One that ended is news, and comes first among those.
        all[2] = try Self.session(dir, 2, ts: 9_000)
        #expect(order()[20] == "s2")
    }

    /// One made before `takesChanges` never says it, and is still sent what it knows.
    @Test func anOlderPhoneKeepsGettingTheWhole() async throws {
        var all = try fleet(); defer { clean() }
        let (hub, phone) = try await pair { all }
        all[3] = try Self.session(dir, 3, label: "Other", ts: 5_000)
        hub.push(force: false); hub.push(force: true)
        try await settle { phone.got.filter { if case .snapshot = $0 { true } else { false } }.count == 3 }
        #expect(!phone.got.contains { if case .changes = $0 { true } else { false } })
        #expect(phone.picture?.sessions.first { $0.id == "s3" }?.label == "Other")
    }

    @Test func manyWordsAtOnceAreOneMessageAndNoPhoneIsNoWork() async throws {
        let all = try fleet(); defer { clean() }
        var asked = 0
        let (hub, phone) = try await pair { asked += 1; return all }
        // Whatever the connection itself still has on the way.
        try await Task.sleep(for: .milliseconds(400))
        let a = asked
        for _ in 0 ..< 200 { hub.changed() }
        try await settle { asked > a }
        try await Task.sleep(for: .milliseconds(400))
        #expect(asked == a + 1)

        phone.mac.close()
        let gone = asked, f = phone.mac.frames
        for _ in 0 ..< 200 { hub.changed(); hub.push(force: true) }
        try await Task.sleep(for: .milliseconds(400))
        #expect(asked == gone && phone.mac.frames == f)
    }

    /// What it costs. Printed and not judged.
    static var cpu: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPEED"] == "1")) func whatItCosts() async throws {
        var fleet = try fleet()
        defer { clean() }
        let (hub, phone) = try await pair { fleet }
        print("SPEED first: \(phone.mac.frames) frames, \(phone.mac.bytes) bytes")
        var f = phone.mac.frames, b = phone.mac.bytes, t = Self.cpu
        var spent = 0.0
        for i in 0 ..< 200 {
            fleet[i % 30] = try Self.session(dir, i % 30, label: "Editing file \(i)", ts: 2_000 + i)
            let c = Self.cpu
            hub.push(force: false)
            spent += Self.cpu - c
        }
        print("SPEED burst of 200: \(phone.mac.frames - f) frames, \(phone.mac.bytes - b) bytes, \(spent) ms CPU")
        f = phone.mac.frames; b = phone.mac.bytes; t = Self.cpu
        for _ in 0 ..< 200 { hub.push(force: false) }
        print("SPEED 200 looks with nothing new: \(phone.mac.frames - f) frames, \(Self.cpu - t) ms CPU")
        f = phone.mac.frames; b = phone.mac.bytes
        hub.push(force: true)
        print("SPEED heartbeat: \(phone.mac.frames - f) frames, \(phone.mac.bytes - b) bytes")
        let snap = PhoneSnapshot.live(sessions: fleet, requests: [])
        t = Self.cpu; for _ in 0 ..< 200 { _ = PhoneSnapshot.live(sessions: fleet, requests: []) }
        print("SPEED build \((Self.cpu - t) / 200) ms")
        t = Self.cpu; for _ in 0 ..< 200 { _ = LinkProtocol.encode(MacMessage.snapshot(snap)) }
        print("SPEED encode \((Self.cpu - t) / 200) ms")
        t = Self.cpu; for _ in 0 ..< 200 { _ = PhoneHub.reachableHosts() }
        print("SPEED hosts \((Self.cpu - t) / 200) ms")
        t = Self.cpu; for _ in 0 ..< 200 { _ = Host.current().localizedName }
        print("SPEED host name \((Self.cpu - t) / 200) ms")
        // A desk's screen: 100 by 40, with colours, and the most history it may carry.
        let term = TerminalEmulator(cols: 100, rows: 40)
        for i in 0 ..< 300 { term.feed(Data("\u{1b}[32m\(i)\u{1b}[0m let total = lines.reduce(0) { $0 + $1.cents } // \u{1b}[2mrounded once\u{1b}[0m\r\n".utf8)) }
        let screen = term.screen(desk: "d")
        print("SPEED screen \(screen.lines.count) lines, \(LinkProtocol.encode(MacMessage.screen(screen)).count) bytes")
    }
}

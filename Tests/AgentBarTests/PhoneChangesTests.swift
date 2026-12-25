import AppKit
import Testing
@testable import AgentBar

/// What leaves the Mac when a phone asks what an agent changed.
@Suite(.serialized) @MainActor struct PhoneChangesTests {
    private func file(_ path: String, _ status: String = "M", _ more: [String: Any] = [:]) -> [String: Any] {
        ["path": path, "status": status, "added": 1, "removed": 1, "binary": false].merging(more) { $1 }
    }
    private func one(_ f: [String: Any], _ lines: [String] = ["-a", "+b"], _ more: [String: Any] = [:]) -> [String: Any] {
        ["protected": true, "sinceTs": 1000, "file": f, "hunks": [["was": 4, "line": 6, "lines": lines]]].merging(more) { $1 }
    }
    private func lines(_ o: [String: Any]?, _ path: String = "a.swift") -> LinkChangedFile { PhoneChanges.file(o, session: "s", path: path, real: path) }

    @Test func theLinesComeAsTheyWereAndAsTheyAre() {
        let f = lines(one(file("a.swift"), [" x", "-old", "+new", "+", " \ty"]))
        #expect(f.note == nil && f.hunks == [.init(old: "x\nold\n\ty", new: "x\nnew\n\n\ty", was: 4, line: 6)])
    }

    @Test func secretsAreCovered() {
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let f = lines(one(file("a.swift"), [" let url = \"x\"", "-let t = \"\(token)\"", "+let password = \"hunter2hunter2\"", "+see \u{202E}this"]))
        #expect(!String(describing: f).contains(token) && !String(describing: f).contains("hunter2") && !String(describing: f).contains("\u{202E}"))
        #expect(f.hunks[0].old.contains(SecretMask.cover) && f.hunks[0].new.contains(SecretMask.cover))
        // Covered line by line: the count, and with it every number, stays.
        #expect(f.hunks[0].new.components(separatedBy: "\n").count == 3)
    }

    @Test(arguments: [".env", "web/.env.local", "certs/server.pem", "id_ed25519", "app/credentials.json", "x.p8"]) func aSecretFileIsNamedAndNotShown(_ path: String) {
        let f = lines(one(file(path), ["+plain words"]), path)
        #expect(f.hunks.isEmpty && f.note == PhoneChanges.secret)
    }
    @Test func aKeyInAnyFileKeepsAllOfIt() {
        #expect(lines(one(file("a.txt"), ["+x"], ["key": true]), "a.txt").note == PhoneChanges.secret)
        #expect(lines(one(file("notes.txt", "R", ["was": ".env"]), ["+x"]), "notes.txt").note == PhoneChanges.secret)
    }

    @Test func whatHasNoLinesSaysWhy() {
        #expect(lines(["protected": true, "file": file("a"), "long": true]).note == PhoneChanges.long)
        #expect(lines(["protected": true, "file": file("a", "M", ["binary": true])]).note == PhoneChanges.binary)
        #expect(lines(["protected": true, "file": file("a", "R", ["was": "b"]), "hunks": []]).note == PhoneChanges.moved)
        #expect(lines(["protected": true, "file": file("a", "A"), "hunks": []]).note == PhoneChanges.empty)
        #expect(lines(["protected": true, "gone": true]).note == PhoneChanges.gone)
        #expect(lines(["protected": true, "busy": true]).note == PhoneChanges.busy)
        #expect(lines(nil).note != nil)
    }

    @Test func theListCountsAllAndSaysItsNamesPlainly() {
        let (c, names) = PhoneChanges.list(["protected": true, "sinceTs": 9000, "files": [file("a\u{202E}b"), file("new", "R", ["was": "old"])],
                                            "total": ["files": 400, "added": 7, "removed": 8]], session: "s")
        #expect(c.total == 400 && c.added == 7 && c.removed == 8 && c.since == 9 && c.files.map(\.path) == ["ab", "new"] && c.files[1].was == "old")
        #expect(names["ab"] == "a\u{202E}b" && c.title == "Changed 400 files")
        // No project, no turn yet, or nothing done: nothing to say.
        for o: [String: Any] in [["protected": false], ["protected": true], ["protected": true, "files": [], "total": ["files": 0]]] {
            #expect(PhoneChanges.list(o, session: "s").0.total == 0)
        }
    }

    @Test func aPhoneAsksAndGetsOnlyWhatWasListed() async throws {
        let store = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("phones-\(UUID().uuidString).json")
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func row(_ id: String, _ more: [String: Any]) throws -> Session {
            let u = dir.appendingPathComponent(id + ".json")
            try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": "tool", "ts": Date().timeIntervalSince1970].merging(more) { $1 }).write(to: u)
            return try #require(Session(fileURL: u))
        }
        let s = try row("s1", ["cwd": "/p"]), cloud = try row("c1", ["cwd": "/p", "entrypoint": "cloud"])
        let real = PhoneChanges.engine
        defer { PhoneChanges.engine = real }
        nonisolated(unsafe) var asked: [String] = []
        let list: [String: Any] = ["protected": true, "sinceTs": 9000, "files": [file("a.swift")], "total": ["files": 1, "added": 1, "removed": 1]], lines = one(file("a.swift"))
        PhoneChanges.engine = { _, id, f in asked.append(id + "|" + (f ?? "")); return f == nil ? list : lines }

        let phone = PhoneOnAPipe(), pairings = PhonePairings(file: store), hub = PhoneHub(pairings: pairings, port: 0)
        pairings.add(phone.pairing)
        hub.sessions = { [s, cloud] }
        // As from a relay: a stranger at the door has only six seconds.
        hub.adopt(phone.mac, fromRelay: phone.pairing.id)
        phone.connect()
        #expect(try await phone.until { if case .pong = $0 { true } else { nil } } == true)
        func opened(_ id: String, _ path: String) async throws -> LinkChangedFile? {
            phone.say(.wantChangedFile(session: id, path: path))
            return try await phone.until { if case .changedFile(let f) = $0, f.session == id, f.path == path { f } else { nil } }
        }
        // Not on a list it was given, so not looked up.
        #expect(try await opened("s1", "a.swift")?.note == PhoneChanges.gone)
        #expect(asked.isEmpty)
        for id in ["c1", "nobody", "s1"] { phone.say(.wantChanged(session: id)) }
        func told(_ id: String) async throws -> LinkChanged? { try await phone.until { if case .changed(let c) = $0, c.session == id { c } else { nil } } }
        #expect(try await told("c1")?.total == 0)
        #expect(try await told("nobody")?.total == 0)
        #expect(try await told("s1")?.total == 1)
        phone.got = []
        #expect(try await opened("s1", "a.swift")?.hunks.count == 1)
        #expect(try await opened("s1", "../../etc/hosts")?.note == PhoneChanges.gone)
        #expect(try await opened("c1", "a.swift")?.note == PhoneChanges.gone)
        #expect(asked == ["s1|", "s1|a.swift"])

        // Stopping one goes the same road: no signature, and only for a session there is.
        try phone.act(.stop(session: "nobody"), id: "1", signed: false)
        #expect(try await phone.until { if case .result("1", false, let t) = $0 { t } else { nil } } == "That session has ended")
        phone.mac.close()
    }

    @Test func olderPeersSkipTheWords() {
        #expect(LinkProtocol.decode(PhoneMessage.self, LinkProtocol.encode(PhoneMessage.wantChangedFile(session: "a", path: "b"))) == .wantChangedFile(session: "a", path: "b"))
        #expect(LinkProtocol.decode(MacMessage.self, Data(#"{"somethingNewer":{}}"#.utf8)) == nil)
    }
}

/// A file on the Session page, unfolded by a click.
@Suite @MainActor struct SessionLinesTests {
    private func page(_ then: @escaping (String, Bool) -> ChangedLines) -> SessionPage {
        let p = SessionPage()
        var d = SessionDetail(subject: .init(id: "s", agent: "claude", project: "shop", cwd: "/p"))
        d.isProtected = true
        d.turn = .init(since: Date(), files: [.init(path: "src/a.swift", status: "M", added: 1, removed: 1), .init(path: "new.swift", status: "R", added: 0, removed: 0, was: "old.swift")], total: 2, added: 1, removed: 1)
        d.overall = d.turn
        p.model = d
        p.read = { _, _, whole, file, done in done(then(file, whole)) }
        return p
    }
    private func change(_ lines: [String]) -> ChangedLines {
        ChangedLines(["protected": true, "file": ["path": "src/a.swift", "status": "M", "added": 1, "removed": 1], "hunks": [["was": 9, "line": 12, "lines": lines]]])
    }

    @Test func aClickUnfoldsAndAnotherFolds() throws {
        var read: [String] = []
        let p = page { f, whole in read.append(f + (whole ? " whole" : "")); return self.change([" a", "-b", "+c"]) }
        let folded = p.fittingHeight(width: 720)
        _ = p.bitmap()
        #expect(read.isEmpty && p.hotspots.count == 2)
        p.hotspots[0].1()
        #expect(read == ["src/a.swift"] && p.fittingHeight(width: 720) == folded + 3 * SessionPage.lineHeight + 14)
        p.hotspots[0].1()
        #expect(p.fittingHeight(width: 720) == folded)
        // Kept while the page is open, and other lines for the whole session.
        p.hotspots[0].1(); p.wholeSession = true
        #expect(read.count == 1 && p.fittingHeight(width: 720) == folded)
        _ = p.bitmap(); p.hotspots[0].1()
        #expect(read == ["src/a.swift", "src/a.swift whole"])
        #expect((p.accessibilityChildren()?.first as? NSAccessibilityElement)?.accessibilityLabel() == "src/a.swift, 1 lines added, 1 removed")
    }

    @Test func numbersFollowBothSidesAndLongLinesGoOnBelow() {
        let r = SessionPage.rows(change([" a", "-b", "+c", "+" + String(repeating: "x", count: 25), " d"]), columns: 10)
        #expect(r.map { $0?.number } == ["12", "10", "13", "14", "", "", "15"])
        #expect(r.map { $0?.text.count } == [1, 1, 1, 10, 10, 5, 1])
    }

    @Test func aPictureOfIt() throws {
        guard let out = ProcessInfo.processInfo.environment["AGENTBAR_SHOTS"] else { return }
        let p = page { _, _ in self.change([" func total() -> Decimal {", "-    let sum = lines.map(\\.amount).reduce(0, +)", "-    return sum.rounded(2)", "+    // Rounded per line, the way it is shown, so that what a person adds up by hand is what they pay in the end, also with a discount.",
                                            "+    return lines.map { $0.amount.rounded(2) }.reduce(0, +)", " }"]) }
        _ = p.bitmap(); p.hotspots[0].1(); p.read = { _, _, _, _, done in done(ChangedLines(["protected": true, "file": ["path": "new.swift", "status": "R", "was": "old.swift"], "hunks": []])) }
        p.hotspots[1].1()
        try #require(p.bitmap()?.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out).appendingPathComponent("session-lines.png"))
    }
}

import Foundation
import Testing
@testable import AgentBar

extension NtfyGone {
    /// One that was never used, with settings and a token file of its own.
    static var none: NtfyGone {
        let name = "agentbar-ntfy-\(UUID().uuidString)"
        return NtfyGone(defaults: UserDefaults(suiteName: name)!,
                        token: SecretItem(service: "test", account: "ntfy", file: FileManager.default.temporaryDirectory.appendingPathComponent(name)))
    }
}

/// What is left of the answers through ntfy: nothing that sends, nothing on the disk, and
/// one line for whoever had them on.
@Suite(.serialized) struct NtfyGoneTests {
    private static let old: [String: Any] = ["phoneEnabled": true, "phoneServer": "https://example.com", "phoneWhen": "always", "phoneDetail": "full",
                                             "phoneTopic": "agentbar-abcdefghijklmnopqrstuvwxyz"]
    /// Every key of the iPhone app there is, and what must be left of it.
    private static let app: [String: Any] = [
        "phoneAppEnabled": true, "phoneAppPrompts": true, "phoneAppAnywhere": true, "phoneAppRelay": "https://r.example", "phoneAppPaired": true, "phoneAppMemory": true,
        "phoneAppPreview": true, "phoneAppSharing": true, "phoneAppMerges": true, "phoneMailOwed": ["a"], "phoneNotesOwed": ["b"], "phoneNotesTurn": 3,
    ]

    private func used(_ keys: [String: Any]) throws -> NtfyGone {
        let g = NtfyGone.none
        for (k, v) in Self.app { g.defaults.set(v, forKey: k) }
        for (k, v) in keys { g.defaults.set(v, forKey: k) }
        #expect(g.token.write(Data("tk_secret".utf8)))
        return g
    }

    private func theAppsOwnAreThere(_ g: NtfyGone) -> Bool {
        Self.app.allSatisfy { ($0.value as AnyObject).isEqual(g.defaults.object(forKey: $0.key)) }
    }

    @Test func itsSettingsAndTokenGoAndTheAppsOwnStay() throws {
        let g = try used(Self.old)
        g.clear()
        #expect(NtfyGone.keys.allSatisfy { g.defaults.object(forKey: $0) == nil })
        #expect(g.token.read() == nil && theAppsOwnAreThere(g) && g.isToSay)
        #expect(Set(Self.old.keys) == Set(NtfyGone.keys))
    }

    /// Said once: another start does not bring it back.
    @Test func itIsSaidUntilClosedAndNeverAgain() throws {
        let g = try used(Self.old)
        g.clear(); g.clear()
        #expect(g.isToSay)
        g.said(); g.clear()
        #expect(!g.isToSay)
    }

    /// Opening Settings made a topic for everybody; only who switched it on is told.
    @Test func whoNeverHadItOnIsNotTold() throws {
        for left in [["phoneTopic": "agentbar-abcdefghijklmnopqrstuvwxyz"], ["phoneEnabled": false, "phoneTopic": "x"], [:]] as [[String: Any]] {
            let g = try used(left)
            g.clear()
            #expect(!g.isToSay && theAppsOwnAreThere(g))
            // Nothing of it was there: the Keychain is not asked either.
            #expect((g.token.read() == nil) == !left.isEmpty)
        }
    }

    /// The Keychain may refuse at login. Off is off all the same, and the next start asks again.
    @Test func aTokenThatWouldNotGoIsTriedAgain() throws {
        let files = FileManager.default, dir = files.temporaryDirectory.appendingPathComponent("agentbar-locked-\(UUID().uuidString)")
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("ntfy-token")
        try Data("tk".utf8).write(to: file)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? files.removeItem(at: dir)
        }
        let g = NtfyGone(defaults: NtfyGone.none.defaults, token: SecretItem(service: "test", account: "ntfy", file: file))
        g.defaults.set(true, forKey: "phoneEnabled")
        g.clear()
        #expect(g.defaults.object(forKey: "phoneEnabled") == nil && g.isToSay && g.token.read() != nil)
        g.said()
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        g.clear()
        #expect(g.token.read() == nil && NtfyGone.keys.allSatisfy { g.defaults.object(forKey: $0) == nil } && !g.isToSay)
    }

    /// With everything the way an old release left it, and a request waiting, no word goes to
    /// the server that was set. A real one, on this machine, that counts who comes.
    @MainActor @Test func nothingIsSentWithTheOldSettings() async throws {
        let stub = try await LocalPage { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}" }
        let d = UserDefaults.standard, before = Self.old.keys.map { ($0, d.object(forKey: $0)) }
        defer { for (k, v) in before { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
        for (k, v) in Self.old { d.set(v, forKey: k) }
        d.set("http://127.0.0.1:\(stub.port)", forKey: "phoneServer")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-ntfy-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONSerialization.data(withJSONObject: ["sessionId": "a", "agent": "claude", "toolName": "Bash", "display": "Bash: ls", "toolInputPretty": "{}", "pid": 1, "hookPid": 2, "ts": 1_000,
                                                    "context": ["kind": "bash", "command": "ls"]] as [String: Any]).write(to: url)
        let request = try #require(ApprovalRequest(fileURL: url))
        // The seam a new request goes to a phone through, with the old settings still there.
        let hub = PhoneHub(pairings: PhonePairings(file: FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-none-\(UUID().uuidString)")))
        hub.requests = { [request] }
        hub.push.requests = { [request] }
        hub.push.isAway = { true }
        hub.changed()
        hub.push.changed()
        try await Task.sleep(for: .seconds(4))
        #expect(stub.asked.isEmpty)
        // The stub does count.
        _ = try? await URLSession.shared.data(from: try #require(URL(string: "http://127.0.0.1:\(stub.port)/x")))
        #expect(stub.asked.count == 1)
    }

    /// And no code is left that could: its settings are named only where they are cleared up.
    @Test func noSourceKnowsTheServerAnyMore() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100)
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            #expect(!text.contains("ntfy.sh") && !text.contains("PhoneRelay"), "\(f.lastPathComponent)")
            for k in NtfyGone.keys where f.lastPathComponent != "NtfyGone.swift" { #expect(!text.contains("\"\(k)\""), "\(k) in \(f.lastPathComponent)") }
        }
    }
}

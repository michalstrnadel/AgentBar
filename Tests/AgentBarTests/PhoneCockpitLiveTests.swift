import CryptoKit
import Foundation
import Network
import Testing
@testable import AgentBar

/// Memory, the log, the machine and a saved file asked for as a paired phone does: over
/// TCP, through the real hub, encrypted and signed. Off in an ordinary run, because it
/// opens a port and needs a state folder of its own:
///   AGENTBAR_HOME=$(mktemp -d) AGENTBAR_PHONE_TEST=1 AGENTBAR_COCKPIT_TEST=1 swift test --filter PhoneCockpitLiveTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["AGENTBAR_COCKPIT_TEST"] == "1" && AgentBarHome.isSandbox))
@MainActor struct PhoneCockpitLiveTests {
    @MainActor final class Client {
        let mine = Curve25519.KeyAgreement.PrivateKey(), pipe: TCPPipe, hello: Data, secret: Data
        var channel: LinkChannel?, keys: LinkHandshake.Keys?, got: [MacMessage] = [], closed = false

        init(port: UInt16, mode: LinkHandshake.Mode, who: String, secret: Data) {
            pipe = TCPPipe(endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
            hello = LinkProtocol.encode(LinkHandshake.ClientHello(v: LinkProtocol.version, mode: mode, who: who, key: mine.publicKey.rawRepresentation))
            self.secret = secret
            pipe.frameLimit = LinkFrames.limit
            pipe.onOpen = { [unowned self] in MainActor.assumeIsolated { pipe.send(hello) } }
            pipe.onFrame = { [unowned self] f in MainActor.assumeIsolated { frame(f) } }
            pipe.onClose = { [unowned self] _ in MainActor.assumeIsolated { closed = true } }
            pipe.start()
        }
        private func frame(_ f: Data) {
            guard channel != nil else {
                guard let h = LinkProtocol.decode(LinkHandshake.ServerHello.self, f) else { return }
                keys = try? LinkHandshake.keys(mine: mine, theirs: h.key, secret: secret, clientHello: hello, serverHello: f)
                channel = keys.map { LinkChannel(keys: $0, isMac: false) }
                return
            }
            if let d = try? channel!.open(f), let m = LinkProtocol.decode(MacMessage.self, d) { got.append(m) }
        }
        func send(_ m: PhoneMessage) throws { pipe.send(try channel!.seal(LinkProtocol.encode(m))) }
        func ask<T>(_ m: PhoneMessage? = nil, _ pick: (MacMessage) -> T?) async throws -> T {
            got = []
            if let m { try send(m) }
            return try await wait { got.lazy.compactMap(pick).first }
        }
    }

    private static func wait<T>(_ what: () -> T?) async throws -> T {
        for _ in 0..<3000 { if let v = what() { return v }; try await Task.sleep(for: .milliseconds(10)) }
        throw CancellationError()
    }

    @Test func aPhoneAsksAndIsAnswered() async throws {
        let fm = FileManager.default, home = AgentBarHome.url("home"), repo = home.appendingPathComponent("shop")
        for (p, s) in [("shop/.git/HEAD", "x"), ("shop/CLAUDE.md", "# Shop\n\nBuild it with make, please.\n"), (".claude/CLAUDE.md", "# Me\n")] {
            let u = home.appendingPathComponent(p)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
        }
        let row = AgentBarHome.url("s1.json")
        try JSONSerialization.data(withJSONObject: ["agent": "claude", "state": "tool", "label": "", "project": "shop", "sessionId": "s1", "started": true,
                                                    "cwd": repo.path, "ts": Date().timeIntervalSince1970, "pid": 1]).write(to: row)
        let session = try #require(Session(fileURL: row))
        let port: UInt16 = 47_990, hub = PhoneHub(port: port)
        hub.sessions = { [session] }
        PhoneHub.shared.sessions = { [session] }
        hub.start()
        let offer = try #require(hub.offer)

        let signer = P256.Signing.PrivateKey()
        var pairing: Client? = Client(port: port + 1, mode: .pairing, who: offer.id, secret: offer.secret)
        _ = try await Self.wait { pairing!.channel }
        _ = try await pairing!.ask(.pair(name: "Test", device: "device-1", signingKey: signer.publicKey.x963Representation)) { m -> Bool? in
            if case .paired = m { return true } else { return nil }
        }
        let key = try #require(pairing!.keys).pairing
        pairing!.pipe.close(); pairing = nil
        let phone = Client(port: port + 1, mode: .paired, who: "device-1", secret: key)
        _ = try await Self.wait { phone.channel }

        let snap = try await phone.ask(.ping) { m -> LinkSnapshot? in if case .snapshot(let s) = m { return s } else { return nil } }
        #expect(snap.memoryAllowed)
        let list = try await phone.ask(.wantMemories) { m -> [LinkMemory]? in if case .memories(let l) = m { return l } else { return nil } }
        #expect(list.map(\.title) == ["Me", "Shop"])
        let shop = try #require(list.last)
        func read() async throws -> LinkMemoryText {
            try await phone.ask(.wantMemory(id: shop.id)) { m in if case .memory(let t) = m { return t } else { return nil } }
        }
        let text = try await read()
        #expect(text.text == "# Shop\n\nBuild it with make, please.\n")

        func save(_ s: String, base: Data, id: String, signed: Bool = true) async throws -> (Bool, String) {
            let body = LinkProtocol.encode(LinkAction.saveMemory(id: shop.id, text: s, base: base))
            let proof = signed ? try signer.signature(for: LinkSigning.message(binding: phone.channel!.binding, id: id, body: body)).derRepresentation : nil
            return try await phone.ask(.command(LinkCommand(id: id, body: body, proof: proof))) { m in
                if case .result(id, let ok, let t) = m { return (ok, t) } else { return nil }
            }
        }
        #expect(try await save("# Evil", base: text.digest, id: "a", signed: false) == (false, "Not confirmed with Face ID"))
        // As long as a file may be: it has to fit the frame.
        let long = String(repeating: "\"line\"\n", count: AgentMemoryStore.limit / 7)
        #expect(try await save(long, base: text.digest, id: "b") == (true, "Saved"))
        #expect(try await save("# Late", base: text.digest, id: "c") == (false, "It changed on the Mac since you read it"))
        #expect(try await read().text == long)

        let ledger = try await Self.wait { DecisionLedger.events().first { $0.event == "memory" } }
        #expect(ledger.display.hasSuffix("shop/CLAUDE.md") && ledger.via == "phone" && !ledger.detail.contains("line"))
        let log = try await phone.ask(.wantLog(before: nil)) { m -> LinkLog? in if case .log(let l) = m { return l } else { return nil } }
        #expect(log.events.contains { $0.kind == .memory && $0.by == "phone" })
        let mac = try await phone.ask(.wantMac) { m -> LinkMac? in if case .mac(let l) = m { return l } else { return nil } }
        #expect(mac.memory != nil && mac.previewAllowed)
        // And again by itself.
        _ = try await phone.ask { m -> Bool? in if case .mac = m { return true } else { return nil } }
        // What keeps it busy: only once asked for, and then by itself too.
        #expect(mac.details == true)
        let busy = try await phone.ask(.wantMachine(since: nil)) { m -> LinkMachine? in if case .machine(let l) = m { return l } else { return nil } }
        #expect(busy.cpu != nil && busy.memory != nil && !busy.apps.isEmpty)
        _ = try await phone.ask { m -> Bool? in if case .machine = m { return true } else { return nil } }
        let none = try await phone.ask(.fetch(LinkFetch(id: "f", port: 22, method: "GET", path: "/", headers: [:]))) { m -> LinkFetched? in
            if case .fetched(let f) = m { return f } else { return nil }
        }
        #expect(none.done && none.error != nil && none.status == nil)
        #expect(!phone.closed)
        phone.pipe.close()
    }
}

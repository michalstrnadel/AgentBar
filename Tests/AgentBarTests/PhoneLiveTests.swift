import CryptoKit
import Foundation
import Network
import Testing
@testable import AgentBar

/// The fast line, with a `cloudflared` that is ten lines of shell. Nothing leaves this Mac.
@Suite(.serialized) @MainActor struct PhoneLiveTests {
    @MainActor private final class Bench {
        let live: PhoneLive, folder = temporaryFolder("live"), bin = temporaryFolder("bin")
        var time = 1_000.0, facts: [String] = [], there = false
        var came: [(SocketPipe, String)] = []

        init(says: String? = nil) throws {
            live = PhoneLive(folder: folder)
            let tool = bin.appendingPathComponent("cloudflared")
            try """
            #!/bin/sh
            echo "$@" > "\(bin.path)/args"; echo x >> "\(bin.path)/runs"
            \(says ?? """
            echo "INF |  https://quiet-lime-page.trycloudflare.com  |" >&2
            echo "INF Registered tunnel connection connIndex=0" >&2
            """)
            exec sleep 600
            """.write(to: tool, atomically: true, encoding: .utf8)
            chmod(tool.path, 0o700)
            live.tool.places = [tool.path]
            live.name.first = 0; live.name.again = 0.05; live.name.most = 0.4
            live.name.ask = { _ in .there }
            live.now = { [unowned self] in MainActor.assumeIsolated { time } }
            live.record = { [unowned self] w in MainActor.assumeIsolated { facts.append(w) } }
            live.isThere = { [unowned self] _ in MainActor.assumeIsolated { there } }
            live.adopt = { [unowned self] p, who in MainActor.assumeIsolated { came.append((p, who)) } }
        }
        var runs: Int { (try? String(contentsOf: bin.appendingPathComponent("runs"), encoding: .utf8))?.split(separator: "\n").count ?? 0 }
        var port: UInt16? {
            guard let a = try? String(contentsOf: bin.appendingPathComponent("args"), encoding: .utf8), let r = a.range(of: "127.0.0.1:") ?? a.range(of: "localhost:") else { return nil }
            return UInt16(a[r.upperBound...].prefix { $0.isNumber })
        }
        func ask(_ phone: String = "phone") async -> LinkLive {
            var said: LinkLive?
            live.want(phone) { said = $0 }
            _ = await until { said != nil }
            return said ?? LinkLive(problem: "nothing said")
        }
        func until(_ ok: () -> Bool) async -> Bool {
            for _ in 0 ..< 1_500 { if ok() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
            return false
        }
        func done() { live.stopAll(); for f in [folder, bin] { try? FileManager.default.removeItem(at: f) } }
    }

    @Test func itOpensWhenAskedAndClosesWhenNobodyIsThere() async throws {
        let b = try Bench()
        defer { b.done() }
        #expect(!b.live.isOpen && b.runs == 0)
        #expect(await b.ask() == LinkLive(address: "https://quiet-lime-page.trycloudflare.com"))
        // Asked again it is the same one.
        #expect(await b.ask().address != nil && b.runs == 1 && b.facts == ["opened"])
        b.there = true
        b.time += 3_600; b.live.check()
        #expect(b.live.isOpen)
        b.there = false
        b.time += PhoneLive.idle - 1; b.live.check()
        #expect(b.live.isOpen)
        b.time += 2; b.live.check()
        #expect(!b.live.isOpen && b.facts == ["opened", "closed"])
    }

    @Test func withoutTheToolItSaysWhatIsMissingAndInstallsNothing() async throws {
        let b = try Bench()
        defer { b.done() }
        b.live.tool.places = ["/nowhere/cloudflared"]
        #expect(await b.ask().problem?.contains("brew install cloudflared") == true)
        #expect(b.live.missing != nil && !b.live.isOpen)
    }

    @Test func aLineThatDoesNotComeUpIsGivenUp() async throws {
        let b = try Bench(says: "echo nothing >&2")
        defer { b.done() }
        b.live.patience = 0.5
        #expect(await b.ask().problem == "Cloudflare did not open the line in time")
        #expect(!b.live.isOpen)
    }

    /// Somebody has found the address: a few tries, then there is no line, and not at once a
    /// new one.
    @Test func whoKeepsGuessingClosesIt() async throws {
        let b = try Bench()
        defer { b.done() }
        #expect(await b.ask().address != nil)
        for _ in 0 ..< PhoneLive.tries - 1 { b.live.left("phone", proved: false) }
        #expect(b.live.isOpen)
        b.live.left("phone", proved: false)
        #expect(!b.live.isOpen)
        #expect(await b.ask().problem?.contains("too often") == true)
        // It is not the other phone's fault.
        #expect(await b.ask("other").address != nil)
        b.time += 601
        #expect(await b.ask().address != nil)
    }

    @Test func aPhoneGoneWrongDoesNotOpenThemAllDay() async throws {
        let b = try Bench()
        defer { b.done() }
        for _ in 0 ..< 8 { #expect(await b.ask().address != nil); b.live.stop("phone") }
        #expect(await b.ask().problem?.contains("too often") == true)
        b.time += 601
        #expect(await b.ask().address != nil)
    }

    /// The whole of it but Cloudflare: the port `cloudflared` is told of, a WebSocket, the
    /// real handshake, and the real hub behind it. A stranger gets no word out of it.
    @Test func thePhoneGetsThroughAndAStrangerDoesNot() async throws {
        let b = try Bench()
        defer { b.done() }
        let file = temporaryFolder("phones").appendingPathComponent("p.json"), pairings = PhonePairings(file: file)
        let hub = PhoneHub(pairings: pairings, port: 0)
        #expect(await b.ask().address != nil)
        let port = try #require(b.port), url = try #require(URL(string: "ws://127.0.0.1:\(port)/"))
        b.live.adopt = { p, who in MainActor.assumeIsolated { hub.adopt(p, for: who) } }
        let pipe = RelayPipe(live: url), phone = PhoneOnAPipe(pipe)
        pairings.add(phone.pairing)
        pipe.onOpen = { MainActor.assumeIsolated { phone.connect() } }
        pipe.start()
        #expect(await b.until { hub.connected == ["phone"] && phone.got.contains { if case .snapshot = $0 { true } else { false } } })
        // Right id, another key.
        let badPipe = RelayPipe(live: url), bad = PhoneOnAPipe(badPipe)
        var ended = false
        badPipe.onOpen = { MainActor.assumeIsolated { bad.connect() } }
        badPipe.onClose = { _ in ended = true }
        badPipe.start()
        #expect(await b.until { ended })
        #expect(bad.got.isEmpty && hub.connected == ["phone"])
        pipe.close()
        #expect(await b.until { hub.connected.isEmpty })
    }
}

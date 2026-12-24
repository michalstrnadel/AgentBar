import Foundation
import Network
@testable import AgentBar

/// A dev server for the tests: loopback only, a port in the range AgentBar takes for one,
/// one answer a connection, and a memory of what it was asked.
final class LocalPage {
    private(set) var port = 0
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "test.local-page"), lock = NSLock()
    private var heads: [String] = []
    private let answer: (String) -> String
    var asked: [String] { lock.lock(); defer { lock.unlock() }; return heads }

    /// `answer` gets the request's head and gives the whole response.
    init(_ answer: @escaping (String) -> String) async throws {
        self.answer = answer
        for _ in 0..<50 {
            let n = Int.random(in: 20_000..<49_000)
            let p = NWParameters.tcp
            p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: UInt16(n))!)
            guard let l = try? NWListener(using: p) else { continue }
            l.newConnectionHandler = { [weak self] c in self?.serve(c) }
            let up: Bool = await withCheckedContinuation { k in
                var told = false
                l.stateUpdateHandler = { s in
                    guard !told else { return }
                    switch s {
                    case .ready: told = true; k.resume(returning: true)
                    case .failed, .waiting: told = true; k.resume(returning: false)
                    default: break
                    }
                }
                l.start(queue: queue)
            }
            if up { listener = l; port = n; return }
            l.cancel()
        }
        throw CocoaError(.fileNoSuchFile)
    }

    func stop() { listener?.cancel(); listener = nil }
    deinit { listener?.cancel() }

    static func html(_ body: String, status: String = "200 OK", extra: String = "") -> String {
        "HTTP/1.1 \(status)\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\n\(extra)Connection: close\r\n\r\n\(body)"
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        var got = Data()
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, e in
                guard let self else { c.cancel(); return }
                if let d { got.append(d) }
                guard let n = PageShareHead.end(got) else { if done || e != nil { c.cancel() } else { read() }; return }
                let head = String(decoding: got.prefix(n), as: UTF8.self)
                self.lock.lock(); self.heads.append(head); self.lock.unlock()
                if head.lowercased().contains("upgrade: websocket") {
                    // An echo, after the handshake.
                    c.send(content: Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                    self.echo(c); return
                }
                c.send(content: Data(self.answer(head).utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            }
        }
        read()
    }

    private func echo(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] d, _, done, e in
            guard let d, !done, e == nil else { c.cancel(); return }
            c.send(content: d, completion: .contentProcessed { _ in self?.echo(c) })
        }
    }
}

/// Waits for something the main queue does.
@MainActor func eventually(_ seconds: Double = 10, _ what: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if what() { return true }; try? await Task.sleep(nanoseconds: 30_000_000) }
    return what()
}

func temporaryFolder(_ name: String) -> URL {
    let u = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("agentbar-\(name)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return u
}

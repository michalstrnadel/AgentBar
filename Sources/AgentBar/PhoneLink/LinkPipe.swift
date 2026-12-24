import CryptoKit
import Foundation
import Network

/// Something that carries whole frames: a TCP connection on the local network or a
/// tailnet, or a WebSocket through the relay. Neither is trusted with anything.
/// Callbacks come on the main queue.
protocol LinkPipe: AnyObject {
    var onOpen: (() -> Void)? { get set }
    var onFrame: ((Data) -> Void)? { get set }
    var onClose: ((String) -> Void)? { get set }
    /// Bytes handed over that have not left yet, and a word each time some have.
    var backlog: Int { get }
    var onDrain: (() -> Void)? { get set }
    func start()
    func send(_ frame: Data)
    func close()
}

final class TCPPipe: LinkPipe {
    var onOpen: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClose: ((String) -> Void)?
    var onDrain: (() -> Void)?
    /// Not through yet, and why. It goes on trying by itself.
    var onWait: ((NWError) -> Void)?
    /// iOS keeps this app off the local network (the person said no, or has not said yes).
    var localNetworkDenied: Bool { connection.currentPath?.unsatisfiedReason == .localNetworkDenied }

    private let connection: NWConnection
    private var frames = LinkFrames()
    private var closed = false
    /// Small until the other end has proved itself, so a stranger cannot make this
    /// Mac hold megabytes.
    var frameLimit = 4_096
    private(set) var backlog = 0

    init(_ connection: NWConnection) { self.connection = connection }

    convenience init(endpoint: NWEndpoint) {
        self.init(NWConnection(to: endpoint, using: Self.parameters()))
    }

    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.connectionTimeout = 6
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.onOpen?(); self?.receive()
            case .waiting(let e): self?.onWait?(e)
            case .failed(let e): self?.finish(e.localizedDescription)
            case .cancelled: self?.finish("closed")
            default: break
            }
        }
        connection.start(queue: .main)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, !self.closed else { return }
            if let data { self.frames.append(data) }
            do {
                while !self.closed, let f = try self.frames.next(limit: self.frameLimit) { self.onFrame?(f) }
            } catch { self.close(); return }
            if done || error != nil { self.close() } else { self.receive() }
        }
    }

    func send(_ frame: Data) {
        guard !closed else { return }
        backlog += frame.count
        connection.send(content: LinkFrames.frame(frame), completion: .contentProcessed { [weak self] e in
            guard let self else { return }
            self.backlog -= frame.count
            if e != nil { self.close() } else { self.onDrain?() }
        })
    }

    func close() { connection.cancel(); finish("closed") }

    private func finish(_ why: String) {
        guard !closed else { return }
        closed = true
        onClose?(why)
    }
}

/// Through the relay: both ends open the same room and it passes frames
/// across. Reached only when the person set a relay up.
final class RelayPipe: NSObject, LinkPipe, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClose: ((String) -> Void)?
    var onDrain: (() -> Void)?

    /// The relay let this end into the room, whether or not the other end is there.
    private(set) var reached = false
    /// The relay's own answer when it did not.
    private(set) var refusal: Int?

    private let url: URL
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var closed = false
    private(set) var backlog = 0

    /// `https://relay.example` + room + which end. Plain http only to this machine, for
    /// running the relay locally.
    init?(server: String, room: String, role: String) {
        guard var c = URLComponents(string: server.trimmingCharacters(in: .whitespaces)), let host = c.host else { return nil }
        switch c.scheme?.lowercased() {
        case "https", "wss": c.scheme = "wss"
        case "http", "ws": guard host == "localhost" || host == "127.0.0.1" else { return nil }; c.scheme = "ws"
        default: return nil
        }
        c.path = "/v1/room/\(room)"
        c.queryItems = [URLQueryItem(name: "role", value: role)]
        guard let u = c.url else { return nil }
        url = u
    }

    func start() {
        let s = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
        session = s
        let t = s.webSocketTask(with: url)
        t.maximumMessageSize = LinkFrames.limit
        task = t
        t.resume()
        receive()
        ping()
    }

    func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol p: String?) { reached = true }

    /// A line that died without a word (sleep, a change of Wi-Fi) is only noticed by
    /// asking: every 25 seconds, and no answer in ten closes it.
    private func ping() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, !self.closed else { return }
            var answered = false
            self.task?.sendPing { e in DispatchQueue.main.async { answered = e == nil } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, !self.closed else { return }
                if answered { self.ping() } else { self.close() }
            }
        }
    }

    private func receive() {
        task?.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, !self.closed else { return }
                switch result {
                case .success(.data(let d)): self.onFrame?(d); self.receive()
                // The relay's own word, never a peer's: the other end arrived or left.
                case .success(.string("peer")): self.onOpen?(); self.receive()
                case .success(.string("gone")): self.close()
                case .success: self.receive()
                case .failure(let e):
                    if !self.reached { self.refusal = (self.task?.response as? HTTPURLResponse)?.statusCode }
                    self.finish(e.localizedDescription)
                }
            }
        }
    }

    func send(_ frame: Data) {
        guard !closed else { return }
        backlog += frame.count
        task?.send(.data(frame)) { [weak self] e in
            DispatchQueue.main.async {
                guard let self else { return }
                self.backlog -= frame.count
                if e != nil { self.close() } else { self.onDrain?() }
            }
        }
    }

    func close() { task?.cancel(with: .goingAway, reason: nil); finish("closed") }

    private func finish(_ why: String) {
        guard !closed else { return }
        closed = true
        session?.invalidateAndCancel()
        onClose?(why)
    }
}

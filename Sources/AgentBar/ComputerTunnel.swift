import Foundation
import Network

/// `localhost:3000` inside a computer, answered by that page on this Mac. The network
/// between the two is closed; the connections come over the line and are made here, to
/// this Mac's own loopback, only for ports `allows` says yes to at that moment.
final class ComputerTunnel {
    static let window = 256 * 1024
    private static let most = 128

    private final class Stream {
        /// Nil while it is being asked whether the port is allowed. What the program
        /// inside sends in the meantime waits in `queued`: it does not wait for us.
        var connection: NWConnection?
        /// How much more it may send before the other side says it has room.
        var credit = ComputerTunnel.window
        var reading = false
        var ready = false
        var queued: [Data] = []
        /// Handed to the page and not taken yet. The program inside keeps to one window;
        /// what does not is no program of ours.
        var pending = 0
        /// The program inside has said all it will.
        var half = false
    }

    private weak var line: ComputerLine?
    private let allows: (Int, @escaping (Bool) -> Void) -> Void
    private let queue = DispatchQueue(label: "agentbar.computer.tunnel", qos: .userInitiated)
    private var streams: [UInt32: Stream] = [:]

    init(line: ComputerLine, allows: @escaping (Int, @escaping (Bool) -> Void) -> Void) {
        self.line = line
        self.allows = allows
    }

    /// True when the event was a connection's.
    func event(_ m: [String: Any]) -> Bool {
        guard let kind = m["event"] as? String, ["open", "half", "shut", "room"].contains(kind),
              let raw = m["stream"] as? Int, let id = UInt32(exactly: raw) else { return false }
        switch kind {
        case "open":
            let port = m["port"] as? Int ?? 0
            queue.async {
                guard self.streams[id] == nil, self.streams.count < Self.most else { self.refuse(id); return }
                self.streams[id] = Stream()
                self.allows(port) { [weak self] yes in self?.queue.async { yes ? self?.open(id, port) : self?.end(id) } }
            }
        case "half": queue.async { self.streams[id].map { $0.half = true; self.finish($0) } }
        case "shut": queue.async { self.streams.removeValue(forKey: id)?.connection?.cancel() }
        default:
            let n = max(0, m["bytes"] as? Int ?? 0)
            queue.async { self.streams[id].map { $0.credit = min(Self.window, $0.credit + n) }; self.read(id) }
        }
        return true
    }

    private func refuse(_ id: UInt32) { line?.tell("shut", ["stream": Int(id)]) }

    private func open(_ id: UInt32, _ port: Int) {
        guard let s = streams[id] else { return }
        guard AgentPorts.plausible.contains(port), let p = NWEndpoint.Port(rawValue: UInt16(port)) else { end(id); return }
        // By name, because some servers listen only at ::1 and some only at 127.0.0.1.
        let c = NWConnection(host: "localhost", port: p, using: .tcp)
        s.connection = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                s.ready = true
                s.queued.forEach { self.send($0, id, s) }
                s.queued = []
                self.finish(s)
                self.read(id)
            // Waiting is what a refused connection does; nothing will come of it here.
            case .waiting, .failed: self.end(id)
            default: break
            }
        }
        c.start(queue: queue)
    }

    func bytes(_ id: UInt32, _ d: Data) {
        queue.async {
            guard let s = self.streams[id] else { return }
            if s.ready { self.send(d, id, s) } else if s.queued.reduce(d.count, { $0 + $1.count }) <= Self.window { s.queued.append(d) } else { self.end(id) }
        }
    }

    private func finish(_ s: Stream) {
        guard s.half, s.ready else { return }
        s.connection?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
    }

    private func send(_ d: Data, _ id: UInt32, _ s: Stream) {
        guard s.pending + d.count <= 2 * Self.window else { end(id); return }
        s.pending += d.count
        s.connection?.send(content: d, completion: .contentProcessed { [weak self] e in
            s.pending -= d.count
            if e != nil { self?.end(id) } else { self?.line?.tell("room", ["stream": Int(id), "bytes": d.count]) }
        })
    }

    private func read(_ id: UInt32) {
        guard let s = streams[id], s.ready, !s.reading, s.credit > 0 else { return }
        s.reading = true
        s.connection?.receive(minimumIncompleteLength: 1, maximumLength: min(32 * 1024, s.credit)) { [weak self] d, _, done, e in
            guard let self, self.streams[id] === s else { return }
            s.reading = false
            if let d, !d.isEmpty { s.credit -= d.count; self.line?.pass(id, d) }
            // All of it was passed; the other side closes once it has written it out.
            if done || e != nil { self.refuse(id) } else { self.read(id) }
        }
    }

    private func end(_ id: UInt32) {
        guard let s = streams.removeValue(forKey: id) else { return }
        s.connection?.cancel()
        refuse(id)
    }

    func close() { queue.async { self.streams.values.forEach { $0.connection?.cancel() }; self.streams = [:] } }
}

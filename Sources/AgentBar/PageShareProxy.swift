import Foundation
import Network

/// A door of our own in front of a shared page: `cloudflared` is pointed here and never at
/// the dev server. Closing it ends the share at that moment, whatever `cloudflared` does,
/// and it gives the server the Host it expects (Vite and Next refuse any other).
///
/// Listens on loopback at a port the system picks. One request a connection, except a
/// WebSocket, which stays open both ways.
final class PageShareProxy {
    private let port: Int
    private let queue = DispatchQueue(label: "agentbar.page-share")
    private var listener: NWListener?
    private var flows: [ObjectIdentifier: Flow] = [:]
    private var closed = false
    static let most = 200
    /// Somebody opened a page and got it. On the main queue; who it was is not kept.
    var onOpened: (() -> Void)?

    init(port: Int) { self.port = port }

    /// `ready` on the main queue with the port to point at, or nil.
    func open(_ ready: @escaping (Int?) -> Void) {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        guard let l = try? NWListener(using: p) else { ready(nil); return }
        var told = false
        let tell: (Int?) -> Void = { n in
            guard !told else { return }
            told = true
            DispatchQueue.main.async { ready(n) }
        }
        l.stateUpdateHandler = { [weak l] s in
            switch s {
            case .ready: tell(l?.port.map { Int($0.rawValue) })
            case .failed, .cancelled: tell(nil)
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        queue.async { [self] in
            guard !closed else { tell(nil); return }
            listener = l
            l.start(queue: queue)
        }
    }

    /// Everything stops here: the door, and every connection through it.
    func close() {
        queue.sync {
            closed = true
            listener?.cancel(); listener = nil
            flows.values.forEach { $0.end() }
            flows = [:]
        }
    }

    private func accept(_ c: NWConnection) {
        guard !closed, flows.count < Self.most else { c.cancel(); return }
        let f = Flow(c, port: port, queue: queue)
        let id = ObjectIdentifier(f)
        f.onEnd = { [weak self] in self?.flows[id] = nil }
        f.onOpened = { [weak self] in DispatchQueue.main.async { self?.onOpened?() } }
        flows[id] = f
        f.start()
    }

    /// One visitor's connection and the one behind it.
    private final class Flow {
        private let near: NWConnection
        private var far: NWConnection?
        private let port: Int, queue: DispatchQueue
        private var buffer = Data()
        private var over = false
        private var page = false
        var onEnd: (() -> Void)?
        var onOpened: (() -> Void)?

        init(_ c: NWConnection, port: Int, queue: DispatchQueue) { near = c; self.port = port; self.queue = queue }

        func start() {
            near.stateUpdateHandler = { [weak self] s in
                switch s { case .failed, .cancelled: self?.end(); default: break }
            }
            near.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 15) { [weak self] in if let self, self.far == nil { self.end() } }
            readHead()
        }

        func end() {
            guard !over else { return }
            over = true
            near.cancel(); far?.cancel()
            onEnd?()
        }

        private func readHead() {
            near.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, e in
                guard let self, !self.over else { return }
                if let d { self.buffer.append(d) }
                if let n = PageShareHead.end(self.buffer) {
                    guard n <= PageShareHead.limit, let r = PageShareHead.request(self.buffer.prefix(n), port: self.port)
                    else { self.say(403, "Not here"); return }
                    let first = r.head + self.buffer.dropFirst(n)
                    self.buffer = Data()
                    self.page = r.page
                    self.reach("127.0.0.1", then: "::1", first)
                } else if done || e != nil { self.end() }
                else if self.buffer.count > PageShareHead.limit { self.say(431, "Too much") }
                else { self.readHead() }
            }
        }

        /// A dev server listens on one loopback or the other, seldom on both.
        private func reach(_ host: String, then next: String?, _ first: Data) {
            guard let p = NWEndpoint.Port(rawValue: UInt16(port)) else { end(); return }
            let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
            far = c
            var settled = false
            let missed = { [weak self, weak c] in
                guard let self, !self.over, !settled else { return }
                settled = true
                c?.stateUpdateHandler = nil
                c?.cancel()
                if let next { self.reach(next, then: nil, first) } else { self.say(502, "This page is not answering right now") }
            }
            c.stateUpdateHandler = { [weak self, weak c] s in
                guard let self, let c, !self.over else { return }
                switch s {
                case .ready:
                    settled = true
                    c.send(content: first, completion: .contentProcessed { _ in })
                    self.pump(self.near, c)
                    self.readAnswer(c)
                // Refused is reported as waiting for a better day.
                case .waiting, .failed: settled ? self.end() : missed()
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { missed() }
        }

        private func readAnswer(_ c: NWConnection) {
            if let n = PageShareHead.end(buffer) {
                guard n <= PageShareHead.limit, let r = PageShareHead.response(buffer.prefix(n), port: port)
                else { say(502, "This page is not answering right now"); return }
                buffer = Data(buffer.dropFirst(n))
                if page, 200..<300 ~= r.status || r.status == 304 { page = false; onOpened?() }
                // "Go on" and "early hints" come before the answer itself.
                if r.status < 200, r.status != 101 { near.send(content: r.head, completion: .contentProcessed { _ in }); readAnswer(c); return }
                near.send(content: r.head + buffer, completion: .contentProcessed { [weak self] e in
                    if e != nil { self?.end() } else if let self { self.pump(c, self.near, answer: true) }
                })
                buffer = Data()
                return
            }
            guard buffer.count <= PageShareHead.limit else { say(502, "This page is not answering right now"); return }
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, e in
                guard let self, !self.over else { return }
                if let d { self.buffer.append(d) }
                if (done || e != nil), PageShareHead.end(self.buffer) == nil { self.say(502, "This page is not answering right now"); return }
                self.readAnswer(c)
            }
        }

        /// Takes more only once the last piece is through, so a slow visitor fills nothing up.
        private func pump(_ from: NWConnection, _ to: NWConnection, answer: Bool = false) {
            from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, e in
                guard let self, !self.over else { return }
                if done || e != nil {
                    // The visitor has gone, or the answer is whole: what is left goes out first.
                    guard answer else { self.end(); return }
                    to.send(content: d, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in self?.end() })
                    return
                }
                to.send(content: d, completion: .contentProcessed { [weak self] e in
                    if e != nil { self?.end() } else { self?.pump(from, to, answer: answer) }
                })
            }
        }

        private func say(_ status: Int, _ text: String) {
            let body = text + "\n"
            let head = "HTTP/1.1 \(status) \(status == 502 ? "Bad Gateway" : "Refused")\r\nContent-Type: text/plain; charset=utf-8\r\n"
                + "Content-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            near.send(content: Data((head + body).utf8), contentContext: .finalMessage, isComplete: true,
                      completion: .contentProcessed { [weak self] _ in self?.end() })
        }
    }
}

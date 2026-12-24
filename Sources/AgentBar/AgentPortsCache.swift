import Foundation

/// The ports each session's dev servers listen on, kept fresh without a scan per
/// redraw: the socket table is read at most every ten seconds, off the main queue,
/// and only while there is a local session to match — no sessions, no scanning. A
/// change posts `didChange` so the surfaces redraw once.
final class AgentPortsCache {
    static let shared = AgentPortsCache()
    static let didChange = Notification.Name("AgentBarAgentPortsDidChange")
    static let every: TimeInterval = 10

    private var ports: [String: [Int]] = [:]
    private var started: Set<Int> = []
    private var scannedAt = Date.distantPast
    private var inFlight = false
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "agentbar.agent-ports", qos: .utility)

    /// The live session set, fed by the app delegate; read by the timer below.
    var sessions: () -> [Session] = { [] }
    private var timer: Timer?

    /// The store only reports when a row changes, and a dev server starting
    /// changes no row — so a timer keeps the scan going while sessions exist.
    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: Self.every, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.observe(self.sessions())
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The ports a session started, ascending; [] when none (or not yet known).
    func ports(for s: Session) -> [Int] {
        lock.lock(); defer { lock.unlock() }
        return ports[s.id] ?? []
    }

    /// Whether an agent's own process, or one under it, listens there: more than running
    /// in its project, which a server the person started does too.
    func startedByAgent(_ port: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return started.contains(port) }

    /// Called with every change of the session set and every tick of the timer.
    /// Starts a scan when one is due.
    func observe(_ sessions: [Session], now: Date = Date()) {
        let owners = sessions.compactMap(AgentPorts.Owner.init)
        lock.lock()
        if owners.isEmpty {
            // Nothing to match, so nothing to read; forget what ended.
            let had = !ports.isEmpty
            ports = [:]
            started = []
            lock.unlock()
            if had { Self.post() }
            return
        }
        let go = !inFlight && now.timeIntervalSince(scannedAt) >= Self.every - 1
        if go { inFlight = true; scannedAt = now }
        lock.unlock()
        guard go else { return }
        let me = getpid()
        queue.async { [weak self] in
            let parents = ListeningSockets.parentTable()
            let open = ListeningSockets.scan()
            let fresh = AgentPorts.match(listeners: open, owners: owners, parent: { parents[$0] }, exclude: [me])
            let own = AgentPorts.match(listeners: open, owners: owners, parent: { parents[$0] }, exclude: [me], byFolder: false)
            guard let self else { return }
            self.lock.lock()
            self.inFlight = false
            let changed = fresh != self.ports
            self.ports = fresh
            self.started = Set(own.values.joined())
            self.lock.unlock()
            if changed { Self.post() }
        }
    }

    /// A known answer without scanning: the render harness and tests.
    func prime(_ sessionID: String, _ list: [Int]) {
        lock.lock(); ports[sessionID] = list; lock.unlock()
    }

    private static func post() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
    }
}

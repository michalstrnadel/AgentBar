import Cocoa
import Network

/// The fast line for a phone that is away: a `cloudflared` quick tunnel to a door of our own,
/// opened when that phone asks for it through the mailbox and closed when it has gone.
///
/// Whoever finds the address meets the sealed handshake and nothing else: only the phone it
/// was opened for can say a first word, a few may try at once, and after some that could not
/// it is closed. Cloudflare carries bytes it cannot read. It is a bonus: without
/// `cloudflared`, which is never installed from here, everything small still goes by mail.
///
/// Main queue only.
final class PhoneLive {
    static let idle: TimeInterval = 120
    /// So many who could not prove themselves, and the address is given up.
    static let tries = 20
    private static let atOnce = 4, most = 2
    /// So many lines in ten minutes, so that a phone gone wrong does not open them all day.
    private static let often = 8

    var tool = PageShareTool()
    var name = PageShareName()
    var patience: TimeInterval = 75
    var adopt: (SocketPipe, String) -> Void = { _, _ in }
    /// That phone is on this line now.
    var isThere: (String) -> Bool = { _ in false }
    var record: (String) -> Void = { _ in }
    var now: () -> Double = MailPipe.clock
    private let folder: URL
    private var lines: [Line] = []
    private var opened: [Double] = []
    private var closedFor: [String: Double] = [:]
    private var timer: Timer?

    private final class Line {
        let phone: String, folder: URL
        var listener: NWListener?, tunnel: PageShareTunnel?
        var address: String?, settling = false
        var asks: [(LinkLive) -> Void] = []
        var inside = 0, wrong = 0
        var since: Double
        init(phone: String, folder: URL, since: Double) { self.phone = phone; self.folder = folder; self.since = since }
    }

    init(folder: URL = AgentBarHome.url("live", isDirectory: true)) { self.folder = folder }

    func start() {
        // What a crash left. A tunnel ends with AgentBar anyway (`PageShareTunnel`).
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            PageShareTunnel.cleanUp(f)
            try? FileManager.default.removeItem(at: f)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.stopAll() }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.stopAll() }
    }

    /// What Settings says about it, or nil when all is there.
    var missing: String? { tool.path == nil ? "brew install cloudflared" : nil }
    var isOpen: Bool { !lines.isEmpty }

    /// The answer comes once: an address that works, or why there is none.
    func want(_ phone: String, _ answer: @escaping (LinkLive) -> Void) {
        if let l = lines.first(where: { $0.phone == phone }) {
            if let a = l.address { answer(LinkLive(address: a)) } else { l.asks.append(answer) }
            return
        }
        guard let path = tool.path else { answer(LinkLive(problem: "Install cloudflared on the Mac: brew install cloudflared")); return }
        let t = now()
        opened.removeAll { t - $0 > 600 }
        guard lines.count < Self.most, opened.count < Self.often, closedFor[phone].map({ t - $0 > 600 }) ?? true else {
            answer(LinkLive(problem: "It was opened too often. Try again in ten minutes")); return
        }
        opened.append(t)
        let l = Line(phone: phone, folder: folder.appendingPathComponent(UUID().uuidString, isDirectory: true), since: t)
        l.asks = [answer]
        lines.append(l)
        guard let door = try? NWListener(using: SocketPipe.parameters()) else { end(l, "The Mac could not open a port for it"); return }
        l.listener = door
        door.newConnectionHandler = { [weak self, weak l] c in
            guard let self, let l, self.isOpen(l) else { c.cancel(); return }
            guard l.inside < Self.atOnce else { c.cancel(); self.wrong(l); return }
            l.inside += 1
            self.adopt(SocketPipe(c), l.phone)
        }
        var told = false
        door.stateUpdateHandler = { [weak self, weak l, weak door] s in
            guard let self, let l, self.isOpen(l) else { return }
            switch s {
            case .ready:
                guard !told, let port = door?.port else { return }
                told = true
                self.dig(l, path, Int(port.rawValue))
            case .failed: self.end(l, "The Mac could not open a port for it")
            default: break
            }
        }
        door.start(queue: .main)
        watch()
    }

    private func isOpen(_ l: Line) -> Bool { lines.contains { $0 === l } }

    private func dig(_ l: Line, _ path: String, _ port: Int) {
        let t = PageShareTunnel(folder: l.folder)
        l.tunnel = t
        t.onHeard = { [weak self, weak l] h in
            guard let self, let l, self.isOpen(l), l.address == nil, !l.settling else { return }
            if let p = h.problem { self.end(l, p); return }
            guard let a = h.url, h.connected else { return }
            l.settling = true
            self.record("opened")
            self.name.comes(a) { [weak self, weak l] there in
                guard let self, let l, self.isOpen(l) else { return }
                guard there else { self.end(l, "Cloudflare did not open the line in time"); return }
                l.address = a
                l.since = self.now()
                let asks = l.asks
                l.asks = []
                asks.forEach { $0(LinkLive(address: a)) }
            }
        }
        t.onEnd = { [weak self, weak l] in if let self, let l { self.end(l, "cloudflared ended") } }
        guard t.start(tool: path, port: port, mails: []) else { end(l, "cloudflared could not be started"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { [weak self, weak l] in
            if let self, let l, l.address == nil { self.end(l, "Cloudflare did not open the line in time") }
        }
    }

    /// One that came in has gone. `proved`: it was the phone.
    func left(_ phone: String, proved: Bool) {
        guard let l = lines.first(where: { $0.phone == phone }) else { return }
        l.inside = max(0, l.inside - 1)
        if proved { l.since = now() } else { wrong(l) }
    }

    private func wrong(_ l: Line) {
        l.wrong += 1
        guard l.wrong >= Self.tries else { return }
        closedFor[l.phone] = now()
        end(l, "Somebody else kept trying the line, so it was closed")
    }

    func stop(_ phone: String) { lines.filter { $0.phone == phone }.forEach { end($0, "Closed") } }
    func stopAll() { lines.forEach { end($0, "Closed") } }

    private func end(_ l: Line, _ why: String) {
        guard isOpen(l) else { return }
        lines.removeAll { $0 === l }
        l.listener?.cancel()
        l.tunnel?.stop()
        if l.settling { record("closed") }
        let f = l.folder
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { try? FileManager.default.removeItem(at: f) }
        if lines.isEmpty { timer?.invalidate(); timer = nil }
        let asks = l.asks
        l.asks = []
        asks.forEach { $0(LinkLive(problem: why)) }
    }

    private func watch() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.check() }
        timer?.tolerance = 3
    }
    /// Internal for the tests.
    func check() {
        for l in lines where l.address != nil {
            if isThere(l.phone) { l.since = now() } else if now() - l.since >= Self.idle { end(l, "Nobody used it") }
        }
    }
}

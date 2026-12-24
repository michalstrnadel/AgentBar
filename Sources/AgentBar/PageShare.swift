import AppKit

/// Lets somebody else open one local page for a while: a link through the installed
/// `cloudflared` to a door of our own (`PageShareProxy`) in front of the dev server.
///
/// - **Only the person opens one:** signed on the paired phone, or a click on a session's
///   row and a yes. No agent, CLI command, link or rule can, and it is off until the
///   switch in Settings ▸ Sharing & Computers.
/// - **Only a page a session serves right now,** for 5 to 240 minutes, three at most.
/// - **It ends** on time, on Stop, with its server or its session, on Stop All, when the
///   Mac sleeps, when the switch goes off and when AgentBar quits. The door closes first,
///   so the end does not wait for anybody. Nothing of it is taken up again later.
///
/// Main queue only.
final class PageShare {
    static let shared = PageShare()

    static var allowed: Bool {
        get { UserDefaults.standard.bool(forKey: "phoneAppSharing") }
        set {
            UserDefaults.standard.set(newValue, forKey: "phoneAppSharing")
            if !newValue { shared.endAll("the switch was turned off") }
            shared.onChange()
        }
    }

    struct Owner: Equatable { var session: String; var project: String; var cwd: String }

    private final class Live {
        let port: Int, owner: Owner, via: String, limited: Bool
        var until: Date
        let minutes: Int
        var url = ""
        /// The link is known and not yet to be found by others (`settle`).
        var settling = false
        /// In the decision record: it was reachable, shown or not.
        var told = false
        let people: Int
        var opened = 0, lastOpened: Double?
        /// Since when nobody serves it.
        var missing: Date?
        let proxy: PageShareProxy, folder: URL
        var tunnel: PageShareTunnel?
        var done: ((Bool, String) -> Void)?
        init(port: Int, owner: Owner, via: String, people: Int, minutes: Int, until: Date, folder: URL, done: @escaping (Bool, String) -> Void) {
            self.port = port; self.owner = owner; self.via = via; limited = people > 0; self.people = people
            self.minutes = minutes; self.until = until; self.folder = folder; self.done = done
            proxy = PageShareProxy(port: port)
        }
    }

    private var live: [Live] = []
    private var timer: Timer?
    private let folder: URL

    // What it asks the rest of the app; replaced in tests.
    var isAllowed: () -> Bool = { PageShare.allowed }
    var isPaused: () -> Bool = { PauseSwitch.shared.isPaused }
    var tool = PageShareTool()
    var owner: (Int) -> Owner? = { port in
        AgentActions.currentSessions().first { AgentPortsCache.shared.ports(for: $0).contains(port) }.map {
            Owner(session: $0.id, project: $0.project.isEmpty ? ($0.cwd as NSString).lastPathComponent : $0.project, cwd: $0.cwd)
        }
    }
    /// The second value: write it before returning, because AgentBar is quitting.
    var record: ([String: Any], Bool) -> Void = PageShare.ledger
    var onChange: () -> Void = { PhoneHub.shared.changed() }
    /// A dev server restarts itself on a changed config; this long it may be gone.
    var grace: TimeInterval = 20
    /// How long it may take until there is a link that works. The phone waits a minute.
    var patience: TimeInterval = 55
    var name = PageShareName()
    /// What the installed `cloudflared` calls itself, once looked at.
    private var known: (file: PageShareTool.File, version: [Int]?)?
    private static let tick: TimeInterval = 2

    init(folder: URL = AgentBarHome.url("shares", isDirectory: true)) { self.folder = folder }

    /// Clears up after a crash and listens for what ends a share.
    func start() {
        cleanUp()
        let c = NotificationCenter.default
        c.addObserver(forName: PauseSwitch.didChange, object: nil, queue: .main) { [weak self] _ in
            if let self, self.isPaused() { self.endAll("everything was stopped") }
        }
        c.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.endAll("AgentBar quit", quitting: true)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.endAll("the Mac went to sleep")
        }
    }

    func cleanUp() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            if PageShareTunnel.cleanUp(f), let port = Int(f.lastPathComponent) {
                record(["kind": "share", "change": "ended", "port": port, "why": "AgentBar had closed unexpectedly", "via": "app"], false)
            }
            try? fm.removeItem(at: f)
        }
    }

    // MARK: - What others see

    var shares: [LinkShare] {
        live.map { LinkShare(port: $0.port, url: $0.url, until: $0.until.timeIntervalSince1970, people: $0.limited ? $0.people : nil,
                              opened: $0.opened, lastOpened: $0.lastOpened) }
    }

    /// Why nothing can be shared from this Mac, or nil. For `LinkMac.shareBlock`.
    var shareBlock: String? {
        // What takes longest comes first: a switch alone would lead to a second no.
        if tool.path == nil { return "Install cloudflared on the Mac first: brew install cloudflared" }
        if !isAllowed() { return "Turn on Sharing local pages on the Mac: Settings ▸ Sharing & Computers" }
        return nil
    }

    /// Why a page cannot be limited to e-mail addresses, or nil: it can, or nobody knows
    /// yet. Said before the person has typed them and shown their face.
    var mailBlock: String? {
        guard let file = tool.file, let k = known, k.file == file, let v = k.version, !PageShareRules.limitsMails(v) else { return nil }
        return "To limit a page to people you name, update cloudflared on the Mac: brew upgrade cloudflared"
    }

    /// Asks the tool how old it is, once for each one installed.
    func lookAtTool(_ done: @escaping () -> Void = {}) {
        guard let file = tool.file, known?.file != file else { done(); return }
        let tool = tool
        DispatchQueue.global(qos: .utility).async {
            let v = tool.version()
            DispatchQueue.main.async { [weak self] in self?.known = (file, v); done() }
        }
    }

    // MARK: - Opening

    /// Opens it, or says why not. `done` is called once, when the link works or will not:
    /// the text is for the person. `via` is who asked: "phone" or "app".
    func share(port: Int, minutes: Int, mails raw: [String], via: String, done: @escaping (Bool, String) -> Void) {
        if let why = shareBlock { done(false, why); return }
        guard !isPaused() else { done(false, "Everything is stopped. Resume first"); return }
        guard PageShareRules.minutes.contains(minutes) else { done(false, "Pick 5 minutes to 4 hours"); return }
        guard let mails = PageShareRules.mails(raw) else { done(false, "One of the e-mail addresses is not right, or there are over \(PageShareRules.mostMails)"); return }
        // An empty field is a wish for no limit; a list that came to nothing is a mistake.
        guard raw.isEmpty || !mails.isEmpty else { done(false, "Give an e-mail address, or leave the list out"); return }
        guard !live.contains(where: { $0.port == port }) else { done(false, "It is shared already. Stop it first to change it"); return }
        guard live.count < PageShareRules.most else { done(false, "\(PageShareRules.most) pages are shared already. Stop one first"); return }
        guard AgentPorts.plausible.contains(port), let who = owner(port) else { done(false, "No agent serves localhost:\(port) any more"); return }
        let l = Live(port: port, owner: who, via: via, people: mails.count, minutes: minutes,
                     until: Date().addingTimeInterval(Double(minutes) * 60),
                     folder: folder.appendingPathComponent(String(port), isDirectory: true), done: done)
        l.proxy.onOpened = { [weak self, weak l] in
            guard let self, let l, self.isLive(l), !l.url.isEmpty else { return }
            l.opened += 1
            l.lastOpened = Date().timeIntervalSince1970
            self.onChange()
        }
        live.append(l)
        watch()
        onChange()
        guard !mails.isEmpty else { door(l, []); return }
        let tool = tool
        DispatchQueue.global(qos: .userInitiated).async {
            let v = tool.version()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isLive(l) else { return }
                guard let v, PageShareRules.limitsMails(v) else {
                    let has = v.map { "cloudflared " + $0.map(String.init).joined(separator: ".") } ?? "This cloudflared"
                    self.end(l, "it could not be limited", say: "\(has) cannot limit a page to e-mail addresses. Update cloudflared on the Mac to 2026.9.3 or later"); return
                }
                self.door(l, mails)
            }
        }
    }

    private func isLive(_ l: Live) -> Bool { live.contains { $0 === l } }

    private func door(_ l: Live, _ mails: [String]) {
        guard let path = tool.path else { end(l, "cloudflared is gone", say: "cloudflared is not installed on the Mac any more"); return }
        l.proxy.open { [weak self] port in
            guard let self, self.isLive(l) else { return }
            guard let port else { self.end(l, "no port could be opened", say: "The Mac could not open a port for it"); return }
            let t = PageShareTunnel(folder: l.folder)
            l.tunnel = t
            t.onHeard = { [weak self, weak l] h in if let self, let l { self.heard(h, l) } }
            t.onEnd = { [weak self, weak l] in
                if let self, let l { self.end(l, "cloudflared ended", say: "cloudflared ended before there was a link") }
            }
            guard t.start(tool: path, port: port, mails: mails) else { self.end(l, "cloudflared did not start", say: "cloudflared could not be started"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + self.patience) { [weak self, weak l] in
                guard let self, let l, l.url.isEmpty else { return }
                self.end(l, "there was no link in time", say: "Cloudflare did not open a link in time")
            }
        }
    }

    private func heard(_ h: PageShareRules.Heard, _ l: Live) {
        guard isLive(l), l.url.isEmpty, !l.settling else { return }
        if let p = h.problem { end(l, "there was no link", say: p); return }
        guard let url = h.url, h.connected else { return }
        // From here on it answers to whoever knows the address, so it is written down now.
        l.told = true
        record(["kind": "share", "change": "started", "port": l.port, "minutes": l.minutes, "limited": l.limited, "top": l.owner.cwd, "via": l.via], false)
        // Asked to be limited and not said to be: then it is open to anyone, and goes.
        guard !l.limited || h.limited else { end(l, "it was not limited", say: "cloudflared did not limit it to those addresses, so it was closed"); return }
        l.settling = true
        // Shown only once others can find it: a browser that asks sooner is told there is no
        // such name, and goes on believing that for a minute.
        name.comes(url) { [weak self, weak l] there in
            guard let self, let l, self.isLive(l) else { return }
            there ? self.opened(l, url) : self.end(l, "the link did not come up", say: "The link did not come up in time. Try again")
        }
    }

    private func opened(_ l: Live, _ url: String) {
        l.url = url
        l.until = Date().addingTimeInterval(Double(l.minutes) * 60)
        let done = l.done
        l.done = nil
        onChange()
        done?(true, "Shared for \(Self.span(l.minutes))")
    }

    static func span(_ m: Int) -> String {
        m % 60 == 0 ? (m == 60 ? "an hour" : "\(m / 60) hours") : "\(m) minutes"
    }

    // MARK: - Ending

    /// False when it was not shared.
    @discardableResult
    func unshare(port: Int, via: String = "app") -> Bool {
        guard let l = live.first(where: { $0.port == port }) else { return false }
        end(l, "you stopped it", via: via, say: "Stopped")
        return true
    }

    func endAll(_ why: String, quitting: Bool = false) { live.forEach { end($0, why, quitting: quitting, say: "Stopped: \(why)") } }

    private func end(_ l: Live, _ why: String, via: String? = nil, quitting: Bool = false, say: String) {
        guard isLive(l) else { return }
        live.removeAll { $0 === l }
        l.proxy.close()
        l.tunnel?.stop()
        // The note of what runs stays until the keeper had its time to end it; after a
        // quit the next start clears it.
        let f = l.folder
        if !quitting {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                if let self, !self.live.contains(where: { $0.folder == f }) { try? FileManager.default.removeItem(at: f) }
            }
        }
        if l.told {
            record(["kind": "share", "change": "ended", "port": l.port, "why": why, "top": l.owner.cwd, "via": via ?? "app"], quitting)
        }
        if live.isEmpty { timer?.invalidate(); timer = nil }
        let done = l.done
        l.done = nil
        onChange()
        done?(false, say)
    }

    private func watch() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { [weak self] _ in self?.check() }
    }

    /// Whether each still has its time, its server and its session.
    func check(now: Date = Date()) {
        for l in live {
            if now >= l.until { end(l, "its time was up", say: "Its time was up"); continue }
            let who = owner(l.port)
            if who?.session == l.owner.session { l.missing = nil; continue }
            // Somebody else's page at the same port was never agreed to.
            if who != nil { end(l, "another session took the port", say: "Another session took the port"); continue }
            let since = l.missing ?? now
            l.missing = since
            if now.timeIntervalSince(since) >= grace { end(l, "nothing serves it any more", say: "Nothing serves it any more") }
        }
    }

    // MARK: - The record

    /// Start and end, sealed like every act. Never the link or an address: whoever reads
    /// the record later has no need of either.
    private static func ledger(_ fact: [String: Any], now: Bool) {
        var fact = fact
        fact["ts"] = Date().timeIntervalSince1970 * 1000
        guard let row = EventsIngest.row(fact, id: "event:share-" + UUID().uuidString) else { return }
        if now { _ = DecisionLedger.append([row], to: DecisionLedger.fileURL); return }
        DispatchQueue.global(qos: .utility).async { _ = DecisionLedger.append([row], to: DecisionLedger.fileURL) }
    }
}

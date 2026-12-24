import Cocoa

/// One-use computers: a small Linux screen and browser that runs on this Mac for one
/// piece of work and is gone after it. This holds which are open and why each one ends:
/// closed, its session over, unused for twenty minutes, four hours old, everything
/// stopped, AgentBar quit. Whatever is left behind by a crash goes at the next start.
///
/// Opened by the person, or by an agent once the person switched that on; never by a
/// link or a rule. The engine, the copy, the fence and the hand are files of their own.
/// Main queue only; the slow work happens on `work` and `prepare`.
final class Computers {
    static let shared = Computers()

    static let most = 2
    static let idle: TimeInterval = 20 * 60
    static let warning: TimeInterval = 2 * 60
    static let longest: TimeInterval = 4 * 3600
    /// A session's row can be gone for a moment and come back.
    static let grace: TimeInterval = 30
    static let failedStays: TimeInterval = 3 * 60

    /// Who asked for one, and what it is to hold.
    struct Order {
        /// A folder in the project to copy, or nil for an empty one.
        var folder: String?
        var project: String?
        var agent: String?
        var session: String?
        /// "phone", "agent", for the ledger.
        var via: String
    }

    typealias Done<T> = (Result<T, ComputerTrouble>) -> Void

    final class One {
        var link: LinkComputer
        let order: Order
        let born: Date
        var used: Date
        var ports: Set<Int> = []
        var gone: Date?          // when its session was last missed
        var sawSession = false
        var failed: Date?
        var plan: ComputerCopy.Plan?
        var shots = 0
        /// How many things an agent has done with it (`using`).
        var hands = 0
        let trail: ComputerTrail
        /// The looks at the screen a step still waits for (`did`).
        var soon = false, late: DispatchWorkItem?
        /// Text on its way in, and a look whose picture was not used.
        var typing = 0, dropped = false
        // Whose turn it is (`ComputerTurn`), by the clock that runs since the Mac started.
        var touched: TimeInterval?, looked: TimeInterval?
        /// The phone's keyboard is up: since when, and when it last said so (`holds`).
        var holding: (since: TimeInterval, last: TimeInterval)?
        var touching = 0, letting = false, turns: [() -> Void] = []
        // Set on `prepare`, read elsewhere.
        private let lock = NSLock()
        private var _line: ComputerLine?, _engine: ComputerEngine?, _stop = false
        var tunnel: ComputerTunnel?
        private var nextTitle: String?
        /// Keeps the newest title; true when nobody is about to take it yet.
        func titled(_ t: String) -> Bool { lock.lock(); defer { nextTitle = t; lock.unlock() }; return nextTitle == nil }
        func newTitle() -> String { lock.lock(); defer { nextTitle = nil; lock.unlock() }; return nextTitle ?? link.title }
        var name: String { ComputerSpec.name(link.id) }

        init(_ link: LinkComputer, _ order: Order, _ now: Date) { self.link = link; self.order = order; born = now; used = now; trail = ComputerTrail(link.id) }
        var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stop }
        func stop() -> (ComputerLine?, ComputerEngine?) { lock.lock(); defer { lock.unlock() }; _stop = true; return (_line, _engine) }
        var engine: ComputerEngine? {
            get { lock.lock(); defer { lock.unlock() }; return _engine }
            set { lock.lock(); _engine = newValue; lock.unlock() }
        }
        var line: ComputerLine? {
            get { lock.lock(); defer { lock.unlock() }; return _line }
            set { lock.lock(); _line = newValue; lock.unlock() }
        }
    }

    // Seams for the tests.
    /// How long after its last act an agent still counts as using one.
    var afterglow: TimeInterval = 4
    /// So long after the person's last touch the screen is an agent's again.
    var quiet: TimeInterval = 5
    /// An agent's question waits no longer than its command does.
    var longestTurn: TimeInterval = 25
    /// And how long an open keyboard alone keeps an agent off (`holds`).
    var longestHold: TimeInterval = 90
    /// When the screen is looked at after a step.
    var settles: (soon: TimeInterval, late: TimeInterval) = (0.5, 2.5)
    var now: () -> Date = Date.init
    var engines: () -> [ComputerEngine] = { ComputerEngines.installed() }
    var recipe: () -> ComputerRecipe? = { .bundled }
    var allowed: () -> Bool = { ComputerPrefs.on }
    var chosen: () -> String? = { ComputerPrefs.engine }
    var paused: () -> Bool = { PauseSwitch.shared.isPaused }
    var sessions: () -> [Session] = { AgentActions.currentSessions() }
    /// Whether an agent's dev server listens there now.
    lazy var serves: (Int) -> Bool = { [unowned self] port in
        self.sessions().contains { AgentPortsCache.shared.ports(for: $0).contains(port) }
    }
    var record: ([String: Any]) -> Void = Computers.write
    var folder = AgentBarHome.url("computers", isDirectory: true)
    var owner = ComputerSpec.owner()
    /// Every surface that shows them redraws.
    var onChange: (() -> Void)?

    private(set) var all: [One] = []
    /// What came out of computers since AgentBar started, by the id the phone knows it by.
    var handed: [(id: String, file: URL)] = [], handedCount = 0
    static let needsEngine = "Install OrbStack on the Mac first, from orbstack.dev"
    private var standing: (engine: String?, names: [(id: String, name: String)], block: String?) = (nil, [], "Looking for OrbStack or Docker on the Mac")
    /// Only while one is open or may be opened: a Mac without them is not woken for them.
    private var timer: Timer?
    private var started = false
    private var looked = Date.distantPast
    private let prepare = DispatchQueue(label: "agentbar.computers.prepare", qos: .userInitiated)
    private let work = DispatchQueue(label: "agentbar.computers.work", qos: .userInitiated, attributes: .concurrent)

    // MARK: - What the surfaces see

    var links: [LinkComputer] { all.map(\.link) }
    var installed: [(id: String, name: String)] { standing.names }

    /// Whether one can be had now, and why not: `LinkMac.computers`.
    var offer: LinkComputers {
        LinkComputers(engine: standing.engine, allowed: allowed(), block: block)
    }

    var block: String? {
        // Before the switch, which cannot be turned on without one.
        if standing.names.isEmpty, let b = standing.block { return b }
        if !allowed() { return "Turn on One-use computers on the Mac: Settings ▸ Sharing & Computers" }
        if paused() { return "Everything is stopped. Resume first" }
        if let b = standing.block { return b }
        if all.filter({ $0.link.state != .failed }).count >= Self.most { return "Two are open already. Close one first" }
        return nil
    }

    func one(_ id: String) -> One? { all.first { $0.link.id == id } }

    func start() {
        started = true
        look()
        let c = NotificationCenter.default
        c.addObserver(forName: PauseSwitch.didChange, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.paused() { self.closeAll("everything was stopped") }
            self.changed()
        }
        c.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in self?.quit() }
        // Also with the switch off: what was open when it went off may still be there.
        if allowed() || FileManager.default.fileExists(atPath: folder.appendingPathComponent(".docker").path) { work.async { [weak self] in self?.sweep() } }
        guard allowed() else { return }
        clearOut()
    }

    /// What engine there is, asked away from the main queue and starting nothing.
    func look() {
        watchTheClock()
        looked = now()
        let find = engines, pick = chosen()
        work.async { [weak self] in
            let found = find()
            let e = ComputerEngines.pick(found, chosen: pick)
            var why: String?
            if let e { if case .blocked(let w) = e.standing { why = w } } else { why = Self.needsEngine }
            DispatchQueue.main.async {
                guard let self else { return }
                let before = self.offer
                self.standing = (e?.name, found.map { ($0.id, $0.name) }, why)
                if self.offer != before { self.changed() }
            }
        }
    }

    private func watchTheClock() {
        let wanted = started && (allowed() || !all.isEmpty)
        guard wanted != (timer != nil) else { return }
        timer?.invalidate(); timer = nil
        guard wanted else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.tick(); self?.watchTheClock() }
        timer?.tolerance = 1
    }

    func lookAgain() { watchTheClock(); if now().timeIntervalSince(looked) > 10 { look() } }

    private func changed() { watchTheClock(); onChange?() }

    // MARK: - Opening

    @discardableResult
    func open(_ order: Order, done: @escaping Done<String>) -> String? {
        if let b = block { done(.failure(ComputerTrouble(b))); return nil }
        let t = now(), id = ComputerRecipe.hex(LinkRandom.bytes(16), 8)
        all.removeAll { $0.link.state == .failed }
        let link = LinkComputer(id: id, state: .preparing, note: "Starting", agent: order.agent, session: order.session,
                                project: order.project, startedAt: t.timeIntervalSince1970,
                                endsAt: t.addingTimeInterval(Self.idle).timeIntervalSince1970, width: 1280, height: 800)
        let one = One(link, order, t)
        all.append(one)
        record(["kind": "computer", "change": "opened", "id": id, "via": order.via, "top": order.folder ?? "", "session": order.session ?? ""])
        changed()
        prepare.async { [self] in
            do {
                let note = try ready(one)
                DispatchQueue.main.async { [self] in
                    guard !one.stopped, one.link.state == .preparing else { done(.failure(ComputerTrouble("It was closed"))); return }
                    one.link.state = .ready
                    one.link.note = note
                    use(one)
                    did(one, .start, "Opened it", yours: order.via == "phone")
                    changed()
                    done(.success(id))
                }
            } catch {
                let why = (error as? ComputerTrouble)?.text ?? "It did not start"
                one.line?.close()
                _ = one.engine?.remove(one.name)
                DispatchQueue.main.async { [self] in
                    if !one.stopped { fail(one, why) }
                    done(.failure(ComputerTrouble(one.stopped ? "It was closed" : why)))
                }
            }
        }
        return id
    }

    /// Everything between a wish and a screen, in order. The network is fenced before
    /// the browser starts and before any of the project is inside. Returns what the
    /// person should know about it.
    private func ready(_ one: One) throws -> String {
        func say(_ s: String) {
            DispatchQueue.main.async { [self] in
                guard one.link.state == .preparing, one.link.note != s else { return }
                one.link.note = s
                changed()
            }
        }
        func go() throws { if one.stopped { throw ComputerTrouble("It was closed") } }

        guard let engine = ComputerEngines.pick(engines(), chosen: chosen()) else {
            throw ComputerTrouble(Self.needsEngine)
        }
        switch engine.standing {
        case .ready: break
        case .blocked(let why): throw ComputerTrouble(why)
        case .asleep:
            say("Starting \(engine.name)")
            guard engine.wake() else { throw ComputerTrouble("\(engine.name) did not start on the Mac") }
        }
        one.engine = engine
        sweep(engine)
        guard let recipe = recipe() else { throw ComputerTrouble("This AgentBar was built without the recipe for it") }
        if !engine.has(image: recipe.tag) {
            var p = ComputerProgress()
            let lock = NSLock()
            say(p.note)
            try engine.build(recipe, line: { l in
                lock.lock(); defer { lock.unlock() }
                if p.read(l) { say(p.note) }
            }, stop: { one.stopped })
            engine.drop(imagesBut: recipe.tag)
        }
        try go()
        say("Starting")
        let line = try engine.start(ComputerSpec(name: one.name, image: recipe.tag, owner: owner, nets: ComputerFence.nets()))
        one.line = line
        try go()
        let tunnel = ComputerTunnel(line: line) { [weak self, weak one] port, answer in
            DispatchQueue.main.async {
                guard let self, let one, one.ports.contains(port), self.serves(port) else { answer(false); return }
                answer(true)
            }
        }
        one.tunnel = tunnel
        line.onBytes = { [weak tunnel] in tunnel?.bytes($0, $1) }
        line.onEvent = { [weak self, weak one, weak tunnel] m in
            guard tunnel?.event(m) != true, m["event"] as? String == "title" else { return }
            let title = PhoneSnapshot.cut(PhoneSnapshot.plain(m["title"] as? String ?? ""), 120)
            // The last of many: a page may change its title as fast as it likes.
            guard let one, one.titled(title) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let title = one.newTitle()
                guard let self, one.link.title != title else { return }
                one.link.title = title
                self.changed()
            }
        }
        line.onEnd = { [weak self, weak one] in
            DispatchQueue.main.async { if let self, let one { self.ended(one) } }
        }
        _ = try line.askNow("begin", wait: 120)
        try go()
        guard let folder = one.order.folder else { return "" }
        say("Copying the project")
        let plan: ComputerCopy.Plan
        do {
            guard let p = try ComputerCopy.plan(folder) else { return "Nothing was copied: that folder is not a git project" }
            plan = p
        } catch let t as ComputerTrouble { return "Nothing was copied. " + t.text }
        guard !plan.files.isEmpty else { return "Nothing was copied: the project is empty" }
        let r = engine.exec(one.name, ComputerCopy.unpack(at: ComputerCopy.inside), feed: ComputerCopy.feed(plan.files, from: plan.top),
                            into: nil, limit: 4096, timeout: 300)
        DispatchQueue.main.async { one.plan = plan }
        guard r.ok else { throw ComputerTrouble("The project could not be copied: " + PhoneSnapshot.cut(r.complaint, 120)) }
        return ""
    }

    private func fail(_ one: One, _ why: String) {
        one.link.state = .failed
        one.link.note = why
        one.failed = now()
        changed()
    }

    /// Its line ended and nobody asked for that.
    private func ended(_ one: One) {
        guard one.link.state == .ready, let e = one.engine else { return }
        fail(one, "It stopped by itself")
        one.tunnel?.close()
        ComputerLooks.shared.over(one.link.id)
        let name = one.name
        work.async { _ = e.remove(name) }
    }

    // MARK: - Closing

    /// `why` finishes the sentence "Closed because …", for the ledger.
    func close(_ id: String, _ why: String, via: String = "app", done: ((Bool) -> Void)? = nil) {
        guard let one = one(id), one.link.state != .closing else { done?(false); return }
        if one.link.state == .failed { all.removeAll { $0 === one }; changed(); done?(true); return }
        one.link.state = .closing
        one.link.note = "Closing"
        one.late?.cancel()
        one.tunnel?.close()
        ComputerLooks.shared.over(id)
        record(["kind": "computer", "change": "closed", "id": id, "why": why, "via": via, "top": one.order.folder ?? "", "session": one.order.session ?? ""])
        changed()
        work.async { [self] in
            let (line, engine) = one.stop()
            line?.close()
            // Asked again when it hangs on: closed means gone, and is said once it is.
            var gone = engine == nil
            for _ in 0..<5 where !gone { gone = engine!.remove(one.name); if !gone { usleep(500_000) } }
            DispatchQueue.main.async { [self] in
                all.removeAll { $0 === one }
                changed()
                done?(gone)
            }
        }
    }

    func closeAll(_ why: String, via: String = "app") { all.map(\.link.id).forEach { close($0, why, via: via) } }

    /// AgentBar is leaving. The end of each line ends its computer; no waiting here.
    /// Something inside may keep its program from noticing, so each is also taken away by
    /// a process that outlives this one.
    private func quit() {
        for one in all {
            let (line, engine) = one.stop()
            engine?.letGo(one.name)
            line?.close()
        }
    }

    /// Containers of ours that no computer here belongs to: a crash's, or one that
    /// would not go. Never starts an engine to look: in one that sleeps, nothing runs.
    private func sweep(_ engine: ComputerEngine? = nil) {
        let list = engine.map { [$0] } ?? engines().filter { $0.standing == .ready }
        for e in list {
            let found = e.leftovers(owner: owner)
            guard !found.isEmpty else { continue }
            let mine = DispatchQueue.main.sync { Set(all.map(\.name)) }
            for n in found where !mine.contains(n) { _ = e.remove(n) }
        }
    }

    /// What came out of computers a week ago has been used or never will be.
    private func clearOut() {
        let dir = folder, old = now().addingTimeInterval(-7 * 86_400)
        work.async {
            for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where u.lastPathComponent.count == 8 && u.lastPathComponent.allSatisfy(\.isHexDigit) {
                if let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d < old {
                    try? FileManager.default.removeItem(at: u)
                }
            }
        }
    }

    // MARK: - Time

    func use(_ one: One) {
        one.used = now()
        let end = min(one.used.addingTimeInterval(Self.idle), one.born.addingTimeInterval(Self.longest)).timeIntervalSince1970
        // Every change goes to the phone, so not one for each key.
        guard end - one.link.endsAt > 30 || one.link.note.hasPrefix(Self.warningText) || one.link.endsAt > end else { return }
        one.link.endsAt = end
        if one.link.note.hasPrefix(Self.warningText) { one.link.note = "" }
        changed()
    }

    static let warningText = "Closes in "

    func tick() {
        let t = now()
        if allowed(), t.timeIntervalSince(looked) > 30 { look() }
        let live = Set(sessions().map(\.id))
        for one in all {
            switch one.link.state {
            case .failed: if let f = one.failed, t.timeIntervalSince(f) > Self.failedStays { all.removeAll { $0 === one }; changed() }
            case .closing: break
            case .preparing, .ready:
                if let s = one.order.session {
                    if live.contains(s) { one.sawSession = true; one.gone = nil } else if one.sawSession {
                        if one.gone == nil { one.gone = t }
                        if let g = one.gone, t.timeIntervalSince(g) >= Self.grace { close(one.link.id, "its session ended"); continue }
                    }
                }
                guard one.link.state == .ready else { continue }
                let left = one.link.endsAt - t.timeIntervalSince1970
                if t.timeIntervalSince(one.born) >= Self.longest { close(one.link.id, "it was four hours old"); continue }
                if t.timeIntervalSince(one.used) >= Self.idle { close(one.link.id, "nobody used it"); continue }
                if left <= Self.warning {
                    let old = one.born.addingTimeInterval(Self.longest).timeIntervalSince1970 <= one.link.endsAt + 1
                    let n = Self.warningText + (left > 60 ? "2 minutes" : "a minute") + (old ? "" : " unless it is used")
                    if one.link.note != n { one.link.note = n; changed() }
                }
            }
        }
    }

    /// In the ledger, like a stop or a rewind.
    static func write(_ what: [String: Any]) {
        var fact = what
        fact["ts"] = Date().timeIntervalSince1970 * 1000
        guard let row = EventsIngest.row(fact, id: "event:computer-" + UUID().uuidString) else { return }
        DispatchQueue.global(qos: .utility).async { _ = DecisionLedger.append([row], to: DecisionLedger.fileURL) }
    }
}

/// What the person switched on. All of it off until then.
enum ComputerPrefs {
    /// The one-use computers at all, which is also the yes to the download.
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "computersOn") }
        set { UserDefaults.standard.set(newValue, forKey: "computersOn") }
    }
    /// Agents may open and use them.
    static var agents: Bool {
        get { on && UserDefaults.standard.bool(forKey: "computersAgents") }
        set { UserDefaults.standard.set(newValue, forKey: "computersAgents") }
    }
    /// An engine's id, when there are more and the person picked.
    static var engine: String? {
        get { UserDefaults.standard.string(forKey: "computersEngine") }
        set { UserDefaults.standard.set(newValue, forKey: "computersEngine") }
    }
}

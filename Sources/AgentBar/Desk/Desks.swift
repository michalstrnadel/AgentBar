import Cocoa

/// The desks this Mac runs: sessions started in the background, each in a terminal held
/// by a process of its own (`DeskHost`). This is the app's side: it starts them, finds
/// them again after a relaunch, knows which session row each one is, and passes on what
/// a person types there.
///
/// It is the one place AgentBar types without a window in front, and it is why that is
/// safe to do: a desk is a terminal AgentBar opened itself, reached by its own socket, so
/// there is no tab to miss and no shell of the person's to land in.
///
/// Main queue only, but for `open`, which waits on a new process.
final class Desks {
    static let shared = Desks()

    struct Refusal: Error, Equatable { var why: String }

    /// A desk's place among the others, for as long as this app runs.
    final class Desk {
        fileprivate(set) var record: DeskRecord
        fileprivate(set) var status = DeskStatus()
        fileprivate(set) var session: String?
        /// Its last screen, kept once it has ended, in memory.
        fileprivate(set) var screen: LinkScreen?
        fileprivate var pipe: DeskPipe?
        fileprivate var typed: [Int: (Bool) -> Void] = [:]
        fileprivate init(_ r: DeskRecord) { record = r }
        var id: String { record.id }
        var isRunning: Bool { record.exited == nil }
    }

    /// Something a phone or a row shows about them changed.
    var onChange: (() -> Void)?
    let folder: DeskFolder
    /// The app's own binary. A test that lives in another program names it.
    var binary: String?
    private(set) var all: [Desk] = []
    private var followers: [ObjectIdentifier: Follower] = [:]
    private struct Follower { weak var who: AnyObject?; var desk: String; var send: (LinkScreen) -> Void }
    private var bySession: [String: String] = [:]
    /// Sessions waiting for a yes no phone may give, until they wait no more. Not a plan:
    /// that is approved in its own terminal, and the desk is it.
    private(set) var far: Set<String> = []
    private var opening = 0
    private var nextID = 1
    private var stops: NSObjectProtocol?

    /// Shows a desk in a terminal window. Replaced in tests: nothing may open there.
    var terminal: (_ argv: [String], _ sessions: [Session]) -> Result<String, Refusal> = Desks.inTerminal
    var sessions: () -> [Session] = { AgentActions.currentSessions() }

    /// Sixty columns is what a phone held upright shows at a readable size, and the least
    /// the agents lay themselves out for. Forty rows is a screenful and a half there:
    /// enough for a question with its options and what led to it.
    static let size = (cols: 60, rows: 40)
    static let limit = 8
    /// How long what was typed may wait its turn at a desk.
    static let patience: TimeInterval = 10
    /// How long an ended one stays to be looked at.
    static let keep: TimeInterval = 3_600

    init(folder: DeskFolder = .standard, binary: String? = Bundle.main.executablePath) { self.folder = folder; self.binary = binary }

    // MARK: - Finding them

    /// The ones that ran on while the app was gone, and the records of ones that did not.
    func start() {
        if stops == nil {
            stops = NotificationCenter.default.addObserver(forName: PauseSwitch.didChange, object: nil, queue: .main) { [weak self] _ in
                if let self, PauseSwitch.shared.isPaused { self.all.forEach(self.hush) }
            }
        }
        for r in folder.records().sorted(by: { $0.startedAt < $1.startedAt }) where !all.contains(where: { $0.id == r.id }) { find(r) }
    }

    private func find(_ r: DeskRecord) {
        var r = r
        if r.exited == nil, let fd = DeskSocket.connect(folder.socket(r.id)) {
            let d = Desk(r)
            all.append(d)
            join(d, fd)
            return
        }
        if r.exited == nil {
            Self.sweep(r)
            r.exited = 137
            r.endedAt = Date().timeIntervalSince1970
            folder.save(r)
        }
        guard Date().timeIntervalSince1970 - (r.endedAt ?? 0) < Self.keep else { folder.remove(r.id); return }
        unlink(folder.socket(r.id))
        all.append(Desk(r))
    }

    private func join(_ d: Desk, _ fd: Int32) {
        let pipe = DeskPipe(fd: fd, queue: .main)
        d.pipe = pipe
        pipe.onFrame = { [weak self, weak d] f in
            guard let self, let d, case .json(let raw) = f, let t = LinkProtocol.decode(DeskTell.self, raw) else { return }
            self.heard(t, from: d)
        }
        pipe.onClose = { [weak self, weak d] in
            guard let self, let d else { return }
            d.pipe = nil
            if d.isRunning { self.lost(d) }
        }
        pipe.start()
        pipe.send(DeskFrame.ask(.hello(cols: nil, rows: nil, terminal: nil)))
        if followers.values.contains(where: { $0.desk == d.id }) { pipe.send(DeskFrame.ask(.screens(true))) }
    }

    /// The line went quiet without a word that it ended. A desk that still runs is joined
    /// again; one whose process was killed is over, and so is what ran at it.
    private func lost(_ d: Desk) {
        guard d.isRunning, d.pipe == nil else { return }
        if let code = folder.load(d.id)?.exited { ended(d, code: code); return }
        if let host = DeskProcess.row(of: d.record.host), host.start <= d.record.pidStart {
            if let fd = DeskSocket.connect(folder.socket(d.id)) { join(d, fd); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak d] in d.map { self?.lost($0) } }
            return
        }
        Self.sweep(d.record)
        ended(d, code: 137)
    }

    /// A killed desk's terminal went with it. Whatever ignored that is nobody's now.
    private static func sweep(_ r: DeskRecord) {
        guard r.pid > 1, DeskProcess.isAlive(r.pid, start: r.pidStart) else { return }
        DeskProcess.signal(DeskProcess.family(of: r.pid, tty: nil, in: DeskProcess.table()), SIGKILL)
    }

    private func heard(_ t: DeskTell, from d: Desk) {
        switch t {
        case .status(let s): d.status = s; onChange?()
        case .screen(let s):
            d.screen = s
            show(s)
        case .typed(let id, let ok): d.typed.removeValue(forKey: id)?(ok)
        case .ended(let code): ended(d, code: code)
        }
    }

    private func ended(_ d: Desk, code: Int) {
        guard d.isRunning else { return }
        d.record.exited = code
        d.record.endedAt = Date().timeIntervalSince1970
        d.typed.values.forEach { $0(false) }
        d.typed = [:]
        if folder.load(d.id)?.exited == nil { folder.save(d.record) }
        onChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keep) { [weak self, id = d.id] in self?.forget(id) }
    }

    private func forget(_ id: String) {
        guard let d = find(id), !d.isRunning else { return }
        d.pipe?.close()
        folder.remove(id)
        all.removeAll { $0 === d }
        onChange?()
    }

    func find(_ id: String) -> Desk? { all.first { $0.id == id } }

    // MARK: - Which session is which

    /// A hook names the agent's process; the desk whose agent is that process, or stands
    /// above it, is where the session runs. Also remembers which sessions wait for
    /// something no phone may allow. Called on every poll.
    func observe(_ sessions: [Session], _ requests: [ApprovalRequest]) {
        guard !all.isEmpty else { bySession = [:]; far = []; return }
        let hosts = Dictionary(all.filter(\.isRunning).map { ($0.record.pid, $0) }, uniquingKeysWith: { a, _ in a })
        bySession = [:]
        for s in sessions.sorted(by: { $0.ts < $1.ts }) where s.entrypoint != "cloud" && s.pid > 0 {
            guard let d = ProcessAncestry.liveChain(from: s.pid).lazy.compactMap({ hosts[$0] }).first else { continue }
            bySession[s.id] = d.id
            d.session = s.id
        }
        for r in requests where bySession[r.sessionId] != nil && !r.isPlanRequest && !PhoneSnapshot.allowBlock(r).isEmpty {
            if far.insert(r.sessionId).inserted { desk(session: r.sessionId).map(hush) }
        }
        let waiting = Set(sessions.filter(\.state.waitsOnHuman).map(\.id)).union(requests.map(\.sessionId))
        far.formIntersection(waiting)
    }

    /// Any session there, not only the one heard from last: an agent may have started
    /// another at the same desk, and what is typed reaches whichever is asking.
    func isFar(_ d: Desk) -> Bool { far.contains { bySession[$0] == d.id } }

    /// One session at it, so a key there is felt by no other.
    func isAlone(_ d: Desk) -> Bool { bySession.values.filter { $0 == d.id }.count == 1 }

    func desk(of s: Session) -> Desk? { desk(session: s.id) }
    func desk(session: String) -> Desk? { bySession[session].flatMap(find).flatMap { $0.isRunning ? $0 : nil } }

    /// What the phone is shown of them, onto a snapshot.
    func annotate(_ s: inout LinkSnapshot) {
        s.desks = all.sorted { ($0.isRunning ? 1 : 0, $0.record.startedAt) > ($1.isRunning ? 1 : 0, $1.record.startedAt) }.map { d in
            let r = d.record
            return LinkDesk(id: r.id, agent: r.agent, agentName: r.agentName, project: r.project, lane: r.lane, startedAt: r.startedAt,
                            exited: r.exited, session: d.session, glimpse: PhoneSnapshot.plain(d.status.glimpse))
        }
        for i in s.sessions.indices { s.sessions[i].desk = desk(session: s.sessions[i].id)?.id }
    }

    // MARK: - Starting one

    struct Plan {
        var agent: Agent; var cwd: String; var project: String; var argv: [String]; var lane: Bool
        /// Which handing-over of a lined-up task this is (`TaskQueue`): in the desk's record it
        /// proves, also after a crash, that the task was started.
        var task: String? = nil
    }

    /// Off the main queue: a worktree may take a while, and a new process a moment.
    /// `done` on the main queue, with the desk once it is running.
    func open(_ plan: @escaping () -> Result<Plan, Refusal>, done: @escaping (Result<Desk, Refusal>) -> Void) {
        guard all.filter(\.isRunning).count + opening < Self.limit else {
            done(.failure(.init(why: "\(Self.limit) sessions already run in the background. End one first"))); return
        }
        opening += 1
        let folder = self.folder, binary = self.binary
        DispatchQueue.global(qos: .userInitiated).async {
            let made = plan().flatMap { Self.make($0, folder: folder, binary: binary) }
            DispatchQueue.main.async { [self] in
                opening -= 1
                done(made.flatMap { r in
                    guard let fd = DeskSocket.connect(folder.socket(r.id)) else { return .failure(.init(why: "It stopped right after it started")) }
                    let d = Desk(r)
                    all.append(d)
                    join(d, fd)
                    onChange?()
                    return .success(d)
                })
            }
        }
    }

    private static func make(_ p: Plan, folder: DeskFolder, binary: String?) -> Result<DeskRecord, Refusal> {
        guard let binary else { return .failure(.init(why: "AgentBar could not find itself")) }
        var id = DeskFolder.newID()
        while FileManager.default.fileExists(atPath: folder.record(id).path) { id = DeskFolder.newID() }
        var r = DeskRecord(id: id, agent: p.agent.id, agentName: p.agent.name, project: p.project, cwd: p.cwd, lane: nil,
                           startedAt: Date().timeIntervalSince1970, task: p.task)
        do { try folder.prepare(binary: binary) } catch { return .failure(.init(why: "Its folder could not be made: \(error.localizedDescription)")) }
        if p.lane {
            // The rules of a colliding session's lane: a new branch from the last commit,
            // beside the repository, and nothing changed in the checkout.
            switch Lanes.plan(cwd: p.cwd, agent: p.agent.id, id: id).flatMap({ l in Lanes.create(l).map { l } }) {
            case .failure(let why): return .failure(.init(why: why.message))
            case .success(let lane):
                r.lane = lane.place.branch
                r.cwd = Lanes.inside(lane, cwd: p.cwd)
            }
        }
        let spec = DeskSpec(record: r, argv: p.argv, cols: size.cols, rows: size.rows)
        let said = DeskProcess.spawnHost(folder.link.path, input: LinkProtocol.encode(spec), env: ProcessInfo.processInfo.environment)
        guard said == "ok", let up = folder.load(id) else {
            folder.remove(id)
            let why = said.flatMap { $0.isEmpty ? nil : $0 } ?? "it did not answer"
            return .failure(.init(why: "The background session could not be opened: \(why)" + (r.lane.map { ". Its copy is on branch \($0)" } ?? "")))
        }
        return .success(up)
    }

    // MARK: - Using one

    /// Text, then a key, at exactly this desk. `sure` holds the key back until the text
    /// can be seen there. False when the desk did not take it.
    func type(_ d: Desk, text: String, key: LinkKey?, sure: Bool = false, done: @escaping (Bool) -> Void) {
        guard d.isRunning, let pipe = d.pipe else { done(false); return }
        let id = nextID
        nextID += 1
        d.typed[id] = done
        pipe.send(DeskFrame.ask(.type(id: id, text: text, key: key, sure: sure, until: Date().timeIntervalSince1970 + Self.patience)))
        // Later than the desk itself gives up, so that "no" is never said of something typed.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience + 5) { [weak d] in d?.typed.removeValue(forKey: id)?(false) }
    }

    /// What was asked for and is not typed yet is not typed any more: things have changed
    /// since it was let through.
    func hush(_ d: Desk) { d.pipe?.send(DeskFrame.ask(.hush)) }

    /// Hangs up on a running one; an ended one is taken off the list.
    func end(_ d: Desk) {
        guard d.isRunning else { forget(d.id); return }
        d.pipe?.send(DeskFrame.ask(.end))
    }

    /// Its screen now and whenever it changes, until `who` asks for another or is gone.
    func follow(_ id: String?, for who: AnyObject, send: @escaping (LinkScreen) -> Void) {
        let before = followers[ObjectIdentifier(who)]?.desk
        followers[ObjectIdentifier(who)] = id.map { Follower(who: who, desk: $0, send: send) }
        if let before, before != id { settle(before) }
        guard let id else { return }
        guard let d = find(id) else { send(Self.words(id, "This session is gone.")); return }
        if d.isRunning { d.pipe?.send(DeskFrame.ask(.screens(true))) }
        else { send(d.screen ?? Self.words(id, "It ended while AgentBar was not running, so its last screen is not here.")) }
    }

    private func show(_ s: LinkScreen) {
        for (k, f) in followers where f.desk == s.desk {
            if f.who == nil { followers[k] = nil } else { f.send(s) }
        }
        settle(s.desk)
    }

    /// Nobody looks at it any more: it stops sending.
    private func settle(_ id: String) {
        guard let d = find(id), d.isRunning, !followers.values.contains(where: { $0.desk == id && $0.who != nil }) else { return }
        d.screen = nil
        d.pipe?.send(DeskFrame.ask(.screens(false)))
    }

    private static func words(_ id: String, _ s: String) -> LinkScreen {
        LinkScreen(desk: id, cols: size.cols, rows: 1, lines: [[.init(t: s, s: 2)]], above: 0)
    }

    // MARK: - On the Mac

    /// The window it is in, brought forward, or a new one. Says where.
    func show(_ d: Desk, done: ((Bool, String) -> Void)? = nil) {
        guard d.isRunning else { done?(false, "It has ended"); return }
        if let by = d.status.shownBy, by > 0 {
            TerminalFocus.focus(term: d.status.shownIn ?? "", pid: by, cwd: d.record.cwd)
            done?(true, "It is open on the Mac"); return
        }
        // The app may have moved since the desk was opened.
        if let binary { try? folder.prepare(binary: binary) }
        let argv = [folder.link.path, "attach", d.id], now = sessions().filter { $0.termProgram != "AgentBar" }, open = terminal
        DispatchQueue.global(qos: .userInitiated).async {
            let r = open(argv, now)
            DispatchQueue.main.async {
                switch r {
                case .success(let app): done?(true, "Opened in \(app)")
                case .failure(let why): if let done { done(false, why.why) } else { NSSound.beep() }
                }
            }
        }
    }

    /// The person's own terminal, or Terminal where that one takes no command (Warp).
    static func inTerminal(_ argv: [String], sessions: [Session]) -> Result<String, Refusal> {
        guard !AgentBarHome.isSandbox else { return .failure(.init(why: "This is a sandbox copy of AgentBar. It opens no window")) }
        let mine = TerminalApp.preferred(sessions: sessions), apple = TerminalApp.known[0], home = NSHomeDirectory()
        if Launcher.takesCommand(mine), Launcher.hand(argv, cwd: home, to: mine) { return .success(mine.name) }
        if mine.bundleID != apple.bundleID, Launcher.hand(argv, cwd: home, to: apple) { return .success(apple.name) }
        return .failure(.init(why: "The Mac did not let AgentBar open a terminal. Allow it there: "
                              + "System Settings, Privacy & Security, Automation"))
    }

    /// The approve button of an agent that has no hook for it (`Agent.approveKeys`), for a
    /// session at a desk: the same keys, into its own terminal instead of whatever window
    /// is in front. True when it was one.
    func approve(_ s: Session) -> Bool {
        guard let d = desk(of: s), let keys = s.agent.approveKeys else { return false }
        switch keys {
        case [36]: type(d, text: "", key: .enter) { if !$0 { NSSound.beep() } }
        case [16, 36]: type(d, text: "y", key: .enter) { if !$0 { NSSound.beep() } }
        default: show(d)
        }
        return true
    }
}

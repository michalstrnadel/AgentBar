import Foundation

/// Hands the tasks a person lined up to the agents, one after another, also while they
/// sleep. It decides *when*; *how* is the road every prompt and every new session takes
/// (`TaskHands`), with all its checks.
///
/// - **Only what the person wrote.** A task comes from the paired iPhone, signed like a
///   prompt, or from the launcher on this Mac. No link, rule or agent can add one,
///   change one or start one.
/// - **Once.** A task is written down as on its way before it goes. After a crash it counts
///   as handed over only with proof; without it, the person is asked (`unsure`).
/// - **One at a time in a folder,** and in a session. A worktree of its own is a place of
///   its own.
/// - **It stops by itself:** behind a task that failed or waits for an answer, while
///   everything is stopped, while the limit is used up, and after so many started with
///   nobody there. It never answers anything.
///
/// Main queue only.
final class TaskQueue {
    static let shared = TaskQueue()

    static let limit = 30
    /// Finished ones stay on the list this long, and no more than so many.
    static let keep: Double = 7 * 86_400, kept = 12
    /// A task for a moment longer past than this (the Mac slept) is asked about again.
    static let late: Double = 12 * 3_600
    /// The furthest ahead a task may be set.
    static let ahead: Double = 7 * 86_400
    /// A turn is over once it has been over this long: another may follow at once.
    static let calm: TimeInterval = 3
    /// An agent that took a prompt begins well within this.
    static let begins: TimeInterval = 180

    /// How many it starts while nobody is there. Under the number of background sessions,
    /// which stay open to be looked at.
    static var most: Int {
        get { let n = UserDefaults.standard.integer(forKey: "tasksAlone"); return n > 0 ? n : 6 }
        set { UserDefaults.standard.set(newValue, forKey: "tasksAlone") }
    }

    private let store: TaskStore
    private(set) var tasks: [QueuedTask]
    private(set) var alone: Int
    private var primed = false
    private var stepping = false
    /// The person was told that so many are enough.
    private var stopped = false
    /// Since when each running one looks finished, or was handed over (`uptime`).
    private var calmSince: [String: (row: Double, at: TimeInterval)] = [:], handedAt: [String: TimeInterval] = [:]
    private var timer: Timer?
    var onChange: (() -> Void)?
    var world = TaskWorld()
    var hands = TaskHands()

    init(store: TaskStore = TaskStore()) {
        self.store = store
        let p = store.load()
        tasks = p.tasks; alone = p.alone
    }

    // MARK: - Life

    /// After the background sessions were found again, so that what was on its way when the
    /// app went away can be settled.
    func start() {
        settle()
        NotificationCenter.default.addObserver(forName: PauseSwitch.didChange, object: nil, queue: .main) { [weak self] _ in self?.step() }
        watch()
    }

    /// The sessions, the first time: before that nothing is known about any of them.
    func observe() { primed = true; step() }

    /// The person is here: at the Mac, or with a command from their phone.
    func seen() { if primed, alone > 0 { alone = 0; save(); step() } }

    /// Time brings some of it about. Without an open task there is no timer.
    private func watch() {
        let wanted = tasks.contains(where: \.isOpen)
        guard wanted != (timer != nil) else { return }
        timer?.invalidate(); timer = nil
        guard wanted else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.step() }
        timer?.tolerance = 2
    }

    @discardableResult
    private func save() -> Bool {
        let now = world.now()
        let old = tasks.filter { $0.state == .done }.sorted { ($0.endedAt ?? 0) > ($1.endedAt ?? 0) }
        let gone = Set(old.enumerated().filter { $0.offset >= Self.kept || now - ($0.element.endedAt ?? now) > Self.keep }.map(\.element.id))
        tasks.removeAll { gone.contains($0.id) }
        let ok = store.save(.init(tasks: tasks, alone: alone))
        if ok { store.prune(Set(tasks.compactMap(\.photo))) }
        return ok
    }

    private func changed() { save(); watch(); onChange?() }

    /// What a crash or a quit left on its way.
    private func settle() {
        var moved = false
        for i in tasks.indices where tasks[i].state == .handing {
            moved = true
            switch hands.proof(tasks[i]) {
            case .desk(let d): tasks[i].desk = d; tasks[i].state = .working; tasks[i].why = ""; hands.note(tasks[i], true)
            case .taken: tasks[i].session = tasks[i].follows; tasks[i].state = .working; tasks[i].why = ""; hands.note(tasks[i], true)
            case .none:
                tasks[i].state = .unsure
                tasks[i].why = "AgentBar was closed while it handed this over. Look whether it arrived"
                hands.tell(tasks[i])
            }
        }
        if moved { changed() }
    }

    // MARK: - A step

    /// Looks at everything once, and hands over what may go.
    func step() {
        // Handing one over may answer at once, and lands here again.
        guard primed, !stepping else { return }
        stepping = true
        let before = tasks
        if !world.away(), alone > 0 { alone = 0 }
        follow()
        var next: Int?
        for i in tasks.indices where tasks[i].state == .waiting {
            var t = tasks[i]
            let why = block(&t)
            if why == nil, next == nil { next = i }
            t.why = why ?? ""
            tasks[i] = t
        }
        if tooMany != stopped {
            stopped = tooMany
            if stopped, var t = tasks.first(where: { $0.state == .waiting }) { t.why = "\(alone) started while you were away, and the rest waits until you say so"; hands.tell(t) }
        }
        if before != tasks { changed() }
        stepping = false
        if let next { hand(tasks[next].id) }
    }

    /// Why nothing goes now, whichever it is. Nil when something may.
    var held: String? {
        if store.isForeign { return "A newer AgentBar wrote this list. Update this one to go on" }
        if world.paused() { return "Everything is stopped. Resume first" }
        return tooMany ? "\(alone) tasks started while you were away. Should the rest go on?" : nil
    }
    private var tooMany: Bool { alone >= Self.most && world.away() && tasks.contains { $0.state == .waiting } }

    /// Why this one does not go now; nil when it may. "" when all it waits for is its time.
    private func block(_ t: inout QueuedTask) -> String? {
        let now = world.now(), date = Date(timeIntervalSince1970: now), name = Agent.byID(t.agent).name
        switch t.when {
        case .next: break
        case .unknown: return "This AgentBar does not know when it should start. Change that"
        case .at(let at):
            guard now >= at else { return "" }
            guard now - at < Self.late else {
                t.state = .failed; t.endedAt = now
                t.why = "Its time passed while the Mac was asleep or off"
                hands.tell(t)
                return t.why
            }
        case .refill:
            guard var r = t.refill else { return "Nothing says when \(name)'s limit refills" }
            let state = r.look(t.agent, world.usage(), now: date)
            if r != t.refill { t.refill = r }
            switch state {
            case .refilled: break
            case .waits: return ""
            case .unproven:
                // Nothing newer to read, as nobody has asked the provider since. Then one goes
                // alone, and is the check.
                let others = tasks.contains { $0.id != t.id && $0.agent == t.agent && ($0.isRunning || $0.state.holds) }
                guard now - r.resetsAt >= TaskRefill.patience, !others else { return "Checking that \(name)'s limit has refilled" }
            }
        }
        if let held { return held }
        if t.via == "phone", !world.prompts() { return DeskHub.notAllowed }
        if TaskRefill.isUsedUp(t.agent, model: t.model, world.usage(), now: date) { return "\(name)'s limit is used up" }
        if let why = t.follows.map({ blockAfter($0, t, name) }) ?? blockNew(t) { return why }
        // One handing-over at a time, in whichever folder.
        return tasks.contains { $0.state == .handing } ? "" : nil
    }

    /// Into a session that runs already.
    private func blockAfter(_ id: String, _ t: QueuedTask, _ name: String) -> String? {
        if let why = behind(t, tasks.filter { $0.follows == id }) { return why }
        guard let s = world.sessions().first(where: { $0.id == id }) else { return "That session has ended. Start it as a new task instead" }
        if s.state.waitsOnHuman || world.asking().contains(id) { return "\(name) waits for your answer first" }
        if Self.busy(s) || s.stopping { return "" }
        if s.hitLimit { return "\(name) has reached its limit" }
        if s.failed { return "\(name)'s last turn failed" }
        if s.label == StopOne.stopped { return "You stopped \(name). Write to it first" }
        guard rested(id, s.ts) else { return "" }
        return world.promptBlock(s)
    }

    /// A session of its own.
    private func blockNew(_ t: QueuedTask) -> String? {
        guard world.exists(t.cwd) else { return "The folder is not there now" }
        if world.desks() >= Desks.limit { return "\(Desks.limit) sessions already run in the background. End one first" }
        guard !t.lane else { return nil }
        let here = world.top(t.cwd)
        if let why = behind(t, tasks.filter { $0.follows == nil && !$0.lane && world.top($0.cwd) == here }) { return why }
        for s in world.sessions() where s.entrypoint != "cloud" && s.started && !s.cwd.isEmpty {
            let asks = s.state.waitsOnHuman || world.asking().contains(s.id)
            guard asks || Self.busy(s) else { continue }
            if world.top(s.cwd) == here { return asks ? "\(s.agent.name) waits for your answer in this folder" : "After \(s.agent.name), which works in this folder" }
        }
        return nil
    }

    /// Whether another one of the same line stands in front.
    private func behind(_ t: QueuedTask, _ line: [QueuedTask]) -> String? {
        for o in line where o.id != t.id {
            switch o.state {
            case .working, .handing: return "After the one before it"
            case .needsYou: return "The one before it waits for your answer"
            case .failed: return "The one before it failed"
            case .unsure: return "Nobody knows whether the one before it arrived"
            default: break
            }
        }
        return nil
    }

    /// It has been quiet for a moment since the row was last written, by a clock nobody sets.
    private func rested(_ key: String, _ row: Double) -> Bool {
        if calmSince[key]?.row != row { calmSince[key] = (row, world.uptime()) }
        return world.uptime() - calmSince[key]!.at >= Self.calm
    }

    /// Also while its subagents go on after the turn. A server it left running is not work.
    private static func busy(_ s: Session) -> Bool {
        s.state.isWorking || s.background?.tasks.contains { $0.type.contains("agent") } == true
    }

    // MARK: - Handing over

    private func hand(_ id: String) {
        guard let i = tasks.firstIndex(where: { $0.id == id && $0.state == .waiting }) else { return }
        let was = tasks[i]
        tasks[i].state = .handing
        tasks[i].token = ShowStore.newID()
        tasks[i].startedAt = world.now()
        tasks[i].began = false
        tasks[i].before = was.follows.flatMap { f in world.sessions().first { $0.id == f }?.ts }
        if world.away() { alone += 1 }
        // Nothing goes that is not written down first.
        guard save() else {
            tasks[i] = was
            tasks[i].why = "The Mac could not write its list down"
            onChange?()
            return
        }
        onChange?()
        let t = tasks[i]
        handedAt[t.id] = world.uptime()
        hands.give(t, t.photo.map { store.photos.appendingPathComponent($0) }) { [weak self] r in self?.handed(t, r) }
    }

    private func handed(_ was: QueuedTask, _ r: Result<String?, TaskHands.Refusal>) {
        guard let i = tasks.firstIndex(where: { $0.id == was.id && $0.token == was.token && ($0.state == .handing || $0.state == .unsure) }) else { return }
        switch r {
        case .success(let desk):
            tasks[i].state = .working
            tasks[i].desk = desk
            tasks[i].session = was.follows
            handedAt[was.id] = world.uptime()
            hands.note(tasks[i], false)
        case .failure(let why): fail(i, why.why)
        }
        changed()
        step()
    }

    // MARK: - Following what runs

    private func follow() {
        for i in tasks.indices where tasks[i].state == .handing {
            // Given up on, not repeated. Should the answer come after all, it still counts.
            guard let at = handedAt[tasks[i].id], world.uptime() - at > Self.begins else { continue }
            tasks[i].state = .unsure
            tasks[i].why = "Nothing said whether it arrived. Look before you send it again"
            hands.tell(tasks[i])
        }
        for i in tasks.indices where tasks[i].state == .working || tasks[i].state == .needsYou {
            let t = tasks[i], desk = t.desk.map { world.desk($0) } ?? nil
            if t.session == nil, let s = desk?.session { tasks[i].session = s }
            if t.branch == nil, let b = desk?.lane { tasks[i].branch = b }
            guard let s = tasks[i].session.flatMap({ id in world.sessions().first { $0.id == id } }) else { missing(i, desk); continue }
            if s.state.waitsOnHuman || world.asking().contains(s.id) {
                tasks[i].state = .needsYou; tasks[i].began = true; tasks[i].why = ""
                calmSince[t.id] = nil
                continue
            }
            tasks[i].state = .working
            if Self.busy(s) {
                tasks[i].began = true; calmSince[t.id] = nil
                continue
            }
            // Finished before anyone looked: its last prompt is this one, and it is news.
            if !t.began { tasks[i].began = (s.state == .done || s.failed) && s.ts != t.before && Self.sameWords(s.prompt, t.text) }
            guard tasks[i].began else {
                let since = handedAt[t.id] ?? world.uptime()
                handedAt[t.id] = since
                if world.uptime() - since > Self.begins, t.follows != nil { fail(i, "It was sent, and \(s.agent.name) did not begin") }
                continue
            }
            guard rested(t.id, s.ts) else { continue }
            if s.hitLimit, let why = s.failure, !why.isEmpty { fail(i, PhoneTalk.text(why, limit: 200), told: true) }
            else if s.failed {
                let why = s.failure ?? s.label
                fail(i, why.isEmpty ? "The turn ended with an error" : "The turn ended with an error: " + PhoneTalk.text(why, limit: 200), told: true)
            } else if s.label == StopOne.stopped { fail(i, "You stopped it", told: true) }
            else if s.decayed { fail(i, "It went quiet and never said that it was finished") }
            else { finish(i, s.recap); tasks[i].branch = tasks[i].branch ?? s.gitBranch }
        }
    }

    /// No row for it: not yet, not any more, or its agent never writes one.
    private func missing(_ i: Int, _ desk: TaskWorld.Desk?) {
        let t = tasks[i]
        guard t.desk != nil else { fail(i, "Its session ended before it was finished"); return }
        // One that has just been started may not be on the list of them yet.
        if desk == nil, let at = handedAt[t.id], world.uptime() - at < 10 { return }
        guard let desk else { fail(i, "Its session ended while AgentBar was closed"); return }
        guard let code = desk.exited else { return }
        if code == 0, !t.began { finish(i, "") }
        else { fail(i, code == 0 ? "Its session ended before it was finished" : "Its agent ended with an error (\(code))") }
    }

    private func finish(_ i: Int, _ said: String) {
        tasks[i].state = .done; tasks[i].why = ""; tasks[i].endedAt = world.now()
        let words = PhoneTalk.text(said, limit: 300)
        tasks[i].result = words.isEmpty ? nil : words
        calmSince[tasks[i].id] = nil
    }

    /// `told`: something else tells the person already.
    private func fail(_ i: Int, _ why: String, told: Bool = false) {
        tasks[i].state = .failed; tasks[i].why = why; tasks[i].endedAt = world.now()
        calmSince[tasks[i].id] = nil
        if !told { hands.tell(tasks[i]) }
    }

    /// A row keeps only the beginning of a prompt, on one line.
    static func sameWords(_ row: String, _ text: String) -> Bool {
        func bare(_ s: String) -> String { String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60)) }
        let a = bare(row).replacingOccurrences(of: "…", with: "")
        return !a.isEmpty && bare(text).hasPrefix(a)
    }

    // MARK: - The person's changes

    /// Does it, or says why not.
    func change(_ c: LinkTaskChange, via: String = "phone") -> (ok: Bool, said: String) {
        if store.isForeign { return (false, held ?? "") }
        switch c {
        case .add(let d):
            if let r = d.ref, tasks.contains(where: { $0.ref == r }) { return (true, "It is in line") }
            guard tasks.filter(\.isOpen).count < Self.limit else { return (false, "\(Self.limit) tasks wait already") }
            var t = QueuedTask(text: "", agent: d.agent, cwd: "", project: "")
            t.via = via; t.addedAt = world.now(); t.ref = d.ref.map { String($0.prefix(64)) }
            if let why = write(d, onto: &t, via: via) { return (false, why) }
            if let p = d.photo {
                switch store.keep(p) {
                case .failure(let why): return (false, why.text)
                case .success(let name): t.photo = name
                }
            }
            return put("It is in line") { tasks.append(t) }
        case .edit(let id, let rev, let d):
            guard let i = index(id) else { return (false, Self.gone) }
            guard tasks[i].state == .waiting else { return (false, "It has started already") }
            guard tasks[i].rev == rev else { return (false, "It changed meanwhile. Look at it again") }
            var t = tasks[i]
            if let why = write(d, onto: &t, via: via) { return (false, why) }
            t.rev += 1; t.why = ""; t.via = via
            return put("Changed") { tasks[i] = t }
        case .move(let id, let before):
            guard let i = index(id), tasks[i].state == .waiting else { return (false, "It has started already") }
            guard before != id else { return (true, "") }
            guard before.map({ index($0) != nil }) ?? true else { return (false, Self.gone) }
            return put("Moved") {
                let t = tasks.remove(at: i)
                tasks.insert(t, at: before.flatMap(index) ?? tasks.count)
            }
        case .again(let id):
            guard let i = index(id) else { return (false, Self.gone) }
            guard tasks[i].state.holds else { return (false, "It has started already") }
            return put("It goes again") {
                let t = tasks[i]
                tasks[i].state = .waiting; tasks[i].when = .next; tasks[i].why = ""; tasks[i].rev += 1
                tasks[i].token = nil; tasks[i].desk = nil; tasks[i].session = nil; tasks[i].startedAt = nil; tasks[i].endedAt = nil
                tasks[i].began = false; tasks[i].refill = nil; tasks[i].via = via
                calmSince[t.id] = nil; handedAt[t.id] = nil
            }
        case .goOn(nil): alone = 0; return put("It goes on") {}
        case .goOn(let id?):
            guard let i = index(id) else { return (false, Self.gone) }
            guard tasks[i].state.holds else { return (false, "It is not in the way") }
            return put("The rest goes on") { tasks.remove(at: i) }
        case .takeBack(let id):
            guard let i = index(id) else { return (true, "Taken back") }
            switch tasks[i].state {
            case .waiting, .done, .unknown: break
            case .handing: return (false, "Too late, it is on its way")
            case .working, .needsYou: return (false, "It has started already. Stop it instead")
            // Taking this one away lets others go, so that is said with a signature.
            case .failed, .unsure: if tasks.contains(where: { $0.state == .waiting && waits($0, behind: tasks[i]) }) { return (false, "Others wait behind it. Say whether they go on") }
            }
            return put("Taken back") { tasks.remove(at: i) }
        case .clear: return put("Cleared") { tasks.removeAll { $0.state == .done } }
        }
    }

    private static let gone = "It is not on the list any more"
    private func index(_ id: String) -> Int? { tasks.firstIndex { $0.id == id } }

    private func waits(_ t: QueuedTask, behind o: QueuedTask) -> Bool {
        if let f = o.follows { return t.follows == f }
        return t.follows == nil && !t.lane && !o.lane && world.top(t.cwd) == world.top(o.cwd)
    }

    /// The change is on the disk, or it did not happen.
    private func put(_ said: String, _ change: () -> Void) -> (Bool, String) {
        let was = (tasks, alone)
        change()
        guard save() else { (tasks, alone) = was; return (false, "The Mac could not write its list down") }
        watch(); onChange?()
        // Not in here: whoever asked hears first that it is in line.
        DispatchQueue.main.async { [weak self] in self?.step() }
        return (true, said)
    }

    /// The draft onto the task, checked, or why not.
    private func write(_ d: LinkTaskDraft, onto t: inout QueuedTask, via: String) -> String? {
        if via == "phone", !world.prompts() { return DeskHub.notAllowed }
        guard let text = PhonePrompts.clean(d.text) else {
            return d.text.count > PhonePrompts.limit ? "Too long for one task" : "A task needs words, and cannot start with ! or /"
        }
        if t.photo != nil || d.photo != nil, text.count > PhonePrompts.limit - 300 { return "Too long for one task" }
        t.text = text
        if let f = d.follows {
            guard let s = world.sessions().first(where: { $0.id == f }) else { return "That session has ended" }
            // Waiting for an answer passes; being unable to take a prompt does not.
            if !s.state.waitsOnHuman, !world.paused(), let why = world.promptBlock(s) { return why }
            t.follows = f; t.agent = s.agentID; t.cwd = s.cwd; t.project = PhonePushWords.project(of: s); t.model = nil; t.lane = false
        } else {
            guard let a = world.agents().first(where: { $0.id == d.agent }) else { return "The Mac has no command for that agent" }
            guard a.takesPrompt else { return "\(a.name) takes no task when it starts" }
            guard AgentModels.arguments(d.model, for: d.agent) != nil else { return AgentModels.unknown }
            // The folder it has stays good, though it may have dropped off the list since.
            if t.cwd.isEmpty || PhoneStart.id(t.cwd) != d.project {
                guard let f = world.folder(d.project) else { return "That folder is not there any more" }
                t.cwd = f.cwd; t.project = f.name
            }
            t.follows = nil; t.agent = d.agent; t.model = d.model; t.lane = d.lane
        }
        let now = world.now(), same = d.when == t.when
        t.when = d.when
        switch d.when {
        case .next: t.refill = nil
        case .unknown: return "Update AgentBar on the Mac for that"
        case .at(let at):
            t.refill = nil
            guard same || (at > now - 120 && at < now + Self.ahead) else { return at < now ? "That time has passed" : "Pick a time within a week" }
        case .refill:
            if same, t.refill != nil { break }
            guard let r = TaskRefill.next(for: t.agent, model: t.model, world.usage(), now: Date(timeIntervalSince1970: now))
            else { return "Nothing says when \(Agent.byID(t.agent).name)'s limit refills" }
            t.refill = r
        }
        return nil
    }

    // MARK: - Shown

    func works(on session: String) -> Bool { tasks.contains { $0.isRunning && $0.session == session } }

    var link: LinkTasks {
        let ids = Set(world.sessions().map(\.id)), readings = world.usage(), date = Date(timeIntervalSince1970: world.now())
        var out = LinkTasks(list: tasks.map { $0.link(ids.contains) }, held: tasks.contains { $0.state == .waiting } ? held ?? "" : "")
        out.asks = tooMany && !world.paused() ? true : nil
        for a in world.agents() { if let r = TaskRefill.next(for: a.id, model: nil, readings, now: date) { out.refills[a.id] = r.resetsAt } }
        let due = tasks.filter { $0.state == .waiting }.compactMap { t -> Double? in
            if case .at(let at) = t.when { return at }
            return t.when == .refill ? t.refill?.resetsAt : nil
        }.filter { $0 > world.now() }
        if let last = due.max(), !world.awake(last) { out.mayDoze = true }
        return out
    }
}

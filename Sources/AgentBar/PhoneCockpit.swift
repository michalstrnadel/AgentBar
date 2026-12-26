import Foundation

/// The parts of the iPhone app that look at the Mac rather than at one request: what the
/// agents remember, what happened, how the machine is, and their local pages. `PhoneHub`
/// hands the message over; each is answered to the phone that asked. Main queue only.
extension PhoneHub.Prefs {
    /// Reading and changing what the agents remember. Follows the prompts' switch until
    /// the person sets it: an instruction file steers an agent as a prompt does.
    static var memory: Bool {
        get { testing || (enabled && (UserDefaults.standard.object(forKey: "phoneAppMemory") as? Bool ?? prompts)) }
        set { UserDefaults.standard.set(newValue, forKey: "phoneAppMemory") }
    }
    /// Pages the agents' dev servers show on this Mac. Off by default.
    static var preview: Bool {
        get { testing || (enabled && UserDefaults.standard.bool(forKey: "phoneAppPreview")) }
        set {
            UserDefaults.standard.set(newValue, forKey: "phoneAppPreview")
            if !newValue { PhonePreview.shared.stop() }
        }
    }
}

enum PhoneCockpit {
    static let memoryOff = "Turn on Memory on the iPhone on the Mac: Settings ▸ iPhone App"

    static func answer(_ m: PhoneMessage, to peer: PhoneHub.Peer, sessions: [Session]) {
        switch m {
        case .wantMemories:
            guard PhoneHub.Prefs.memory else { peer.send(.memories([])); return }
            memories(sessions) { [weak peer] in peer?.send(.memories($0)) }
        case .wantMemory(let id):
            guard PhoneHub.Prefs.memory else {
                peer.send(.memory(LinkMemoryText(id: id, text: "", digest: Data(), missing: memoryOff))); return
            }
            listed(id, sessions) { home in
                let t = AgentMemoryStore.shared.text(id, home: home)
                DispatchQueue.main.async { [weak peer] in peer?.send(.memory(t)) }
            }
        case .wantLog(let before):
            DispatchQueue.global(qos: .userInitiated).async {
                let page = PhoneLog.page(before: before)
                DispatchQueue.main.async { [weak peer] in peer?.send(.log(page)) }
            }
        case .wantMac: watch(peer)
        case .wantMachine(let since): PhoneBusy.want(by: peer, since: since)
        case .fetch(let f):
            let ports = Set(sessions.flatMap(AgentPortsCache.shared.ports))
            PhonePreview.shared.fetch(f, for: .init(id: ObjectIdentifier(peer), send: { [weak peer] in peer?.send($0) },
                                                    backlog: { [weak peer] in peer?.pipe.backlog ?? 0 },
                                                    slow: peer.pipe is RelayPipe),
                                      allowed: PhoneHub.Prefs.preview, ports: ports,
                                      mayChange: AgentPortsCache.shared.startedByAgent(f.port))
        default: break
        }
    }

    static func left(_ peer: PhoneHub.Peer) {
        PhonePreview.shared.left(ObjectIdentifier(peer))
        watching.removeAll { $0.peer == nil || $0.peer === peer }
        PhoneBusy.left(peer)
    }

    // MARK: - Memory

    private static func projects(_ sessions: [Session]) -> [AgentMemoryPlaces.Project] {
        let now = sessions.filter { $0.entrypoint != "cloud" }.sorted { $0.ts > $1.ts }.map { ($0.project, $0.cwd) }
        let then = HistoryStore.cached().sorted { $0.endedAt > $1.endedAt }.map { ($0.project, $0.cwd) }
        var seen = Set<String>()
        return (now + then).filter { !$0.1.isEmpty && seen.insert($0.1).inserted }.map { .init(name: $0.0, cwd: $0.1) }
    }

    /// A copy under test has a home of its own, so that it never shows anybody's memories.
    private static var home: URL {
        PhoneHub.Prefs.testing ? AgentBarHome.url("home", isDirectory: true) : FileManager.default.homeDirectoryForCurrentUser
    }

    @discardableResult
    private static func scan(_ sessions: [Session]) -> [LinkMemory] {
        let places = AgentMemoryPlaces(home: home, environment: PhoneHub.Prefs.testing ? [:] : ProcessInfo.processInfo.environment,
                                       seen: Set(sessions.map(\.agentID) + HistoryStore.cached().map(\.agent)))
        return AgentMemoryStore.shared.list(places, projects: projects(sessions))
    }

    private static func memories(_ sessions: [Session], done: @escaping ([LinkMemory]) -> Void) {
        AgentMemoryStore.shared.queue.async {
            let list = scan(sessions)
            DispatchQueue.main.async { done(list) }
        }
    }

    /// An id the Mac gave out before it was restarted is looked for once more.
    private static func listed(_ id: String, _ sessions: [Session], then: @escaping (URL) -> Void) {
        AgentMemoryStore.shared.queue.async {
            if AgentMemoryStore.shared.entries[id] == nil { scan(sessions) }
            then(home)
        }
    }

    static func save(_ memory: String, text: String, base: Data, id: String, sessions: [Session], done: @escaping (Bool, String) -> Void) {
        guard PhoneHub.Prefs.memory else { done(false, memoryOff); return }
        listed(memory, sessions) { home in
            let r = AgentMemoryStore.shared.save(memory, text: text, base: base, home: home,
                                                 backups: AgentBarHome.url("memory-backups", isDirectory: true))
            DispatchQueue.main.async {
                switch r {
                case .saved(let place, let top):
                    // Which file, never what it says.
                    PhoneHub.record(["kind": "memory", "file": place, "top": top, "change": "edited"], id: id)
                    done(true, "Saved")
                case .same: done(true, "Nothing to change")
                case .no(let why): done(false, why)
                }
            }
        }
    }

    // MARK: - The machine

    /// A phone that asked `wantMac` hears back at once, then every five seconds until
    /// fifteen have passed since it last asked: a closed page stops costing anything.
    static let every: TimeInterval = 5, patience: TimeInterval = 15
    private struct Watcher { weak var peer: PhoneHub.Peer?; var until: Date }
    private static var watching: [Watcher] = []
    private static var beat: Timer?

    private static func watch(_ peer: PhoneHub.Peer) {
        let isNew = !watching.contains { $0.peer === peer }
        watching.removeAll { $0.peer == nil || $0.peer === peer }
        watching.append(Watcher(peer: peer, until: Date().addingTimeInterval(patience)))
        if isNew { machine(to: [peer]) }
        guard beat == nil else { return }
        beat = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { _ in
            watching.removeAll { $0.peer == nil || $0.until < Date() }
            guard !watching.isEmpty else { beat?.invalidate(); beat = nil; PhoneMachine.rest(); return }
            machine(to: watching.compactMap(\.peer))
        }
    }

    private static func machine(to peers: [PhoneHub.Peer]) {
        let ports = PhoneMachine.ports(PhoneHub.shared.sessions(), of: AgentPortsCache.shared.ports)
        // Somebody looks: what was installed since the last look counts.
        Computers.shared.lookAgain()
        PageShare.shared.lookAtTool()
        let preview = PhoneHub.Prefs.preview, block = PageShare.shared.shareBlock, mails = PageShare.shared.mailBlock, computers = Computers.shared.offer
        DispatchQueue.global(qos: .utility).async {
            let m = PhoneMachine.read(ports: ports, previewAllowed: preview, shareBlock: block, mailBlock: mails, computers: computers)
            DispatchQueue.main.async { peers.forEach { $0.send(.mac(m)) } }
        }
    }
}

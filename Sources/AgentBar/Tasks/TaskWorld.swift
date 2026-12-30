import Foundation

/// What `TaskQueue` looks at. Replaced in tests.
struct TaskWorld {
    struct Desk { var session: String?; var exited: Int?; var lane: String? }

    var now: () -> Double = { Date().timeIntervalSince1970 }
    /// Runs on while the clock is set, and stands still while the Mac sleeps.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var sessions: () -> [Session] = { AgentActions.currentSessions() }
    /// Sessions with a request in front of the person.
    var asking: () -> Set<String> = { Set(PhoneHub.shared.requests().map(\.sessionId)) }
    var paused: () -> Bool = { PauseSwitch.shared.isPaused }
    var prompts: () -> Bool = { PhoneHub.Prefs.prompts }
    var usage: () -> [UsageCenter.Reading] = { UsageCenter.shared.readings }
    var away: () -> Bool = { PhoneRules.isAway(idle: InputIdle.seconds(), locked: ScreenLock.shared.isLocked) }
    var exists: (String) -> Bool = { p in
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
    }
    /// The checkout a folder belongs to: a worktree is one of its own.
    var top: (String) -> String = { let p = Collisions.canonical($0); return Collisions.toplevel(p) ?? p }
    var folder: (String) -> (name: String, cwd: String)? = { DeskHub.folder($0, sessions: AgentActions.currentSessions()) }
    var agents: () -> [Agent] = { PhoneStart.shared.offer.agents.isEmpty ? Launcher.launchableAgents() : PhoneStart.shared.offer.agents }
    var promptBlock: (Session) -> String? = { s in
        // Prompts from the phone have a switch of their own, looked at where a task is from there.
        if Desks.shared.desk(of: s) != nil { return DeskHub.block(for: s) }
        if s.entrypoint == "cloud" { return "This one runs in the cloud" }
        guard s.agentID == "claude" else { return "\(s.agent.name) takes no follow-up here. Start it as a new task instead" }
        guard s.takesPrompts else { return "Needs AgentBar's Claude Code mod in this session" }
        return PhonePrompts.sending.contains(s.id) ? "Another prompt is on its way" : nil
    }
    /// How many run in the background, and one of them.
    var desks: () -> Int = { Desks.shared.all.filter(\.isRunning).count }
    var desk: (String) -> Desk? = { id in Desks.shared.find(id).map { Desk(session: $0.session, exited: $0.record.exited, lane: $0.record.lane) } }
    /// Whether the Mac is sure to be awake at that time, as far as AgentBar has a say.
    var awake: (Double) -> Bool = { t in
        let k = KeepAwake.shared
        guard k.isOn, k.currentChoice != .whileAgentsWork else { return false }
        return k.deadline.map { $0.timeIntervalSince1970 >= t } ?? (k.currentChoice == .indefinite)
    }
}

/// How `TaskQueue` hands a task over, and what it tells about it. Replaced in tests.
struct TaskHands {
    struct Refusal: Error, Equatable { var why: String }
    enum Proof: Equatable { case desk(String), taken, none }

    /// The answer on the main queue: the background session it started, or nil for one it
    /// went into.
    var give: (QueuedTask, _ photo: URL?, @escaping (Result<String?, Refusal>) -> Void) -> Void = TaskHands.give
    /// Whether a handing-over that AgentBar did not see the end of arrived.
    var proof: (QueuedTask) -> Proof = TaskHands.proof
    /// Into the ledger. `late`: found out only after a restart, so perhaps written already.
    var note: (QueuedTask, _ late: Bool) -> Void = TaskHands.note
    /// To the person who is away: it wants them.
    var tell: (QueuedTask) -> Void = { PhoneHub.shared.push.task($0) }

    private static func give(_ t: QueuedTask, _ photo: URL?, done: @escaping (Result<String?, Refusal>) -> Void) {
        guard let token = t.token, let text = photo.map({ PromptPhoto.words(t.text, $0.path) }) ?? t.text
        else { done(.failure(.init(why: "Too long for one task"))); return }
        guard let session = t.follows else {
            var desk: String?
            DeskHub.perform(.start(agent: t.agent, project: PhoneStart.id(t.cwd), text: text, how: .init(lane: t.lane, model: t.model)),
                            id: token, sessions: AgentActions.currentSessions(), prompts: t.via == "mac" || PhoneHub.Prefs.prompts, task: token,
                            folder: (t.project, t.cwd), record: { fact, _ in desk = fact["desk"] as? String }) { ok, said in
                done(ok ? .success(desk) : .failure(.init(why: said)))
            }
            return
        }
        PhonePrompts.send(text, to: session, id: token) { taken in
            if taken { done(.success(nil)); return }
            // The mod may have read it in the very moment it was given up on.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                done(acked(session, token) ? .success(nil) : .failure(.init(why: "The session did not pick it up")))
            }
        }
    }

    private static func acked(_ session: String, _ token: String) -> Bool { PhonePrompts.sidecar(session)?["prompt_ack"] as? String == token }

    private static func proof(_ t: QueuedTask) -> Proof {
        guard let token = t.token else { return .none }
        guard let session = t.follows else {
            return DeskFolder.standard.records().first { $0.task == token }.map { .desk($0.id) } ?? .none
        }
        if acked(session, token) { return .taken }
        // Not taken so far, and from now on it cannot be: the person is asked instead.
        let left = PhonePrompts.url(session)
        if let d = try? Data(contentsOf: left), (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["id"] as? String == token {
            try? FileManager.default.removeItem(at: left)
        }
        return .none
    }

    private static func note(_ t: QueuedTask, late: Bool) {
        guard let token = t.token else { return }
        var fact: [String: Any] = ["kind": "prompt", "queued": true, "top": t.cwd, "session": t.follows ?? t.desk ?? "", "agent": t.agent,
                                   "text": String(t.text.prefix(300))]
        if t.follows == nil { fact["started"] = t.agent; fact["desk"] = t.desk ?? "" }
        let id = "task-" + token
        if late, DecisionLedger.events().contains(where: { $0.toolUseId == "event:\(t.via)-" + id }) { return }
        PhoneHub.record(fact, id: id, via: t.via)
    }
}

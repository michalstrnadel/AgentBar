import CryptoKit
import Foundation

/// Desks, from the paired iPhone: start one, type at it, end it, put it on the Mac's
/// screen. The rules of every command hold (`PhoneHub`), and three of its own:
///
/// - One command types at one desk, which AgentBar holds, and at nothing else.
/// - Prompts have to be allowed on the Mac, and with everything stopped only the
///   interrupt key gets through.
/// - What a phone may not allow it may not type its way through either: while a session
///   waits for something that reaches too far, only Escape and interrupt do.
enum DeskHub {
    static let notAllowed = "Turn on prompts on the Mac: Settings ▸ iPhone App"
    static let stopped = "Everything is stopped. Resume first"

    static func perform(_ action: LinkAction, id: String, desks: Desks = .shared, sessions: [Session],
                        prompts: Bool = PhoneHub.Prefs.prompts, paused: Bool = PauseSwitch.shared.isPaused, task: String? = nil, folder known: (name: String, cwd: String)? = nil,
                        record: @escaping ([String: Any], String) -> Void = { PhoneHub.record($0, id: $1) },
                        done: @escaping (Bool, String) -> Void) {
        switch action {
        case .start(let agent, let project, let raw, let how):
            guard prompts else { done(false, notAllowed); return }
            guard !paused else { done(false, stopped); return }
            let blank = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard let text = blank ? "" : PhonePrompts.clean(raw) else { done(false, "A task cannot start with ! or /"); return }
            guard AgentModels.arguments(how.model, for: agent) != nil else { done(false, AgentModels.unknown); return }
            var takes = true
            desks.open({
                guard let f = known ?? folder(project, sessions: sessions) else { return .failure(.init(why: "That folder is not there any more")) }
                guard let a = Launcher.launchableAgents().first(where: { $0.id == agent }),
                      let argv = Launcher.argv(for: .init(agent: a, cwd: f.cwd, prompt: text, model: how.model))
                else { return .failure(.init(why: "The Mac has no command for that agent")) }
                takes = a.takesPrompt || text.isEmpty
                return .success(.init(agent: a, cwd: f.cwd, project: f.name, argv: argv, lane: how.lane, task: task))
            }, done: { r in
                switch r {
                case .failure(let why): done(false, why.why)
                case .success(let d):
                    record(["kind": "prompt", "started": agent, "top": d.record.cwd, "session": d.id, "desk": d.id, "agent": agent,
                            "text": String(text.prefix(300))], id)
                    done(true, "\(d.record.agentName) started in \(d.record.project)" + (d.record.lane == nil ? "" : ", in its own copy")
                         + (takes ? "" : ". It takes no task this way, so type it at its desk"))
                }
            })
        case .type(let desk, let raw, let key):
            guard prompts else { done(false, notAllowed); return }
            guard let d = desks.find(desk), d.isRunning else { done(false, "That session has ended"); return }
            guard let text = DeskKeys.clean(raw) else { done(false, "Too long for one message"); return }
            guard !text.isEmpty || key != nil else { done(false, "Nothing to type"); return }
            guard !paused || (text.isEmpty && key == .interrupt) else { done(false, stopped); return }
            if desks.isFar(d), !text.isEmpty || (key != .escape && key != .interrupt) {
                done(false, "It asks for something that is only allowed on the Mac"); return
            }
            guard !PhonePrompts.isShell(text) else { done(false, "A line that starts with ! runs without asking, so type it on the Mac"); return }
            desks.type(d, text: text, key: key) { ok in
                // An arrow says nothing by itself; what sends something does.
                if ok, !text.isEmpty || key == .enter || key == .interrupt {
                    record(["kind": "prompt", "top": d.record.cwd, "session": d.session ?? d.id, "desk": d.id, "agent": d.record.agent,
                            "text": String((text.isEmpty ? "[\(key!.rawValue)]" : text).prefix(300))], id)
                }
                // The screen itself says what a key did.
                done(ok, ok ? "" : "It did not take that")
            }
        case .endDesk(let desk):
            guard let d = desks.find(desk) else { done(false, "That session has ended"); return }
            let was = d.isRunning
            desks.end(d)
            if was { record(["kind": "desk", "change": "ended", "top": d.record.cwd, "session": d.session ?? d.id, "desk": d.id,
                             "agent": d.record.agent], id) }
            done(true, was ? "Ending it" : "Removed")
        case .showDesk(let desk):
            guard let d = desks.find(desk) else { done(false, "That session has ended"); return }
            desks.show(d, done: done)
        default: done(false, "This Mac does not know that command")
        }
    }

    // MARK: - Prompts

    /// Why a prompt cannot go to the session at this desk, nil when it can.
    static func block(for s: Session, paused: Bool = PauseSwitch.shared.isPaused) -> String? {
        if paused { return stopped }
        return s.state.waitsOnHuman ? "\(s.agent.name) waits for an answer first" : nil
    }

    /// A prompt for a session that has a desk goes in there, whichever agent it is, and is
    /// sent off only once it can be seen in front of it. False when it has none.
    static func prompt(_ text: String, session: String, desks: Desks = .shared, done: @escaping (Bool) -> Void) -> Bool {
        guard let d = desks.desk(session: session) else { return false }
        guard let t = DeskKeys.clean(text) else { done(false); return true }
        desks.type(d, text: t, key: .enter, sure: true, done: done)
        return true
    }

    // MARK: - Folders

    /// The folder a phone means: looked up now, among the ones it may have been offered.
    static func folder(_ id: String, sessions: [Session]) -> (name: String, cwd: String)? {
        PhoneStart.folders(sessions: sessions, history: HistoryStore.cached(), limit: 200).first { $0.id == id }.map { ($0.name, $0.cwd) }
    }
}

import Cocoa

/// The launcher writing into the list of tasks instead of starting one now: ⌘⏎ lines up
/// what is typed, and from a row's or a task's menu the field is only for that.
///
/// Only words the person typed. What a link filled in, or AgentBar wrote to carry a session
/// over, can be started from here as ever, and never lined up to start by itself.
extension LauncherPanel {
    enum Line { case after(Session), edit(QueuedTask) }

    func show(line: Line) {
        var words = ""
        if case .edit(let t) = line { words = t.text }
        show(writing: line, words: words)
    }

    var mayLineUp: Bool { Self.mayLineUp(fromLink: fromLink, handedFrom: handedFrom, lane: lane) }
    static func mayLineUp(fromLink: Bool, handedFrom: String?, lane: String?) -> Bool { !fromLink && handedFrom == nil && lane == nil }

    func lineHint(_ l: Line) -> String {
        switch l {
        case .after(let s): return "⏎ goes to \(s.agent.name) in \(PhonePushWords.project(of: s)) when this turn is over · esc closes"
        case .edit: return "⏎ changes this task · esc closes"
        }
    }

    /// ⌘⏎, or Return where the field is only for this.
    func lineUp() {
        let text = field.stringValue, r: (ok: Bool, said: String)
        switch line {
        case .after(let s)?:
            r = TaskQueue.shared.change(.add(.init(text: text, agent: s.agentID, project: PhoneStart.id(s.cwd), follows: s.id)), via: "mac")
        case .edit(let t)?:
            r = TaskQueue.shared.change(.edit(id: t.id, rev: t.rev, .init(text: text, agent: t.agent, project: PhoneStart.id(t.cwd), follows: t.follows,
                                                                       model: t.model, lane: t.lane, when: t.when)), via: "mac")
        case nil:
            guard mayLineUp else { say("Only words you typed yourself can wait in line. ⏎ starts it now"); return }
            guard let (agent, cwd) = chosen else { return }
            r = TaskQueue.shared.change(.add(.init(text: text, agent: agent.id, project: PhoneStart.id(cwd))), via: "mac")
        }
        if r.ok { field.stringValue = ""; close() } else { say(r.said) }
    }
}

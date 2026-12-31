import Foundation

/// What a notification on the paired iPhone says. Who and what for in the title, the thing itself
/// in the body; discreet, only what kind of thing. All of it travels sealed.
enum PhonePushWords {
    typealias Said = (note: LinkPushNote, category: ApplePush.Category)

    private static func title(_ agent: String, _ project: String) -> String {
        PhoneSnapshot.cut(PhoneSnapshot.plain(project.isEmpty ? agent : "\(agent) in \(project)"), 120)
    }

    static func project(of s: Session) -> String { s.project.isEmpty ? (s.cwd as NSString).lastPathComponent : s.project }

    static func project(of r: ApprovalRequest, _ sessions: [Session]) -> String {
        sessions.first { $0.id == r.sessionId }.map(project) ?? (r.cwd as NSString).lastPathComponent
    }

    static func waits(_ r: ApprovalRequest, project: String, discreet: Bool, task: Bool = false) -> Said {
        let a = PhoneSnapshot.ask(r, project: project)
        var note = LinkPushNote.asked(a, project: project, agent: r.agent.id)
        if discreet { note.title = "\(a.agentName) \(a.kind.wants())"; note.body = "Open AgentBar to read it" }
        note.title = PhoneSnapshot.cut(PhoneSnapshot.plain(note.title), 120)
        note.body = (task ? "Your lined-up task waits for this\n" : "") + PhoneTalk.text(note.body)
        return (note, a.kind == .question ? .news : a.mayAllow ? .ask : .askFar)
    }

    static func failed(_ s: Session, discreet: Bool) -> Said {
        let label = PhoneTalk.text(s.failure ?? s.label, limit: 300), p = project(of: s)
        if s.hitLimit {
            return (LinkPushNote(kind: .failed, title: title(s.agent.name, p),
                                 body: discreet || label.isEmpty ? "Its usage limit is reached" : label,
                                 session: s.id, project: p, agent: s.agentID), .news)
        }
        return (LinkPushNote(kind: .failed, title: title(s.agent.name, p),
                             body: discreet || label.isEmpty ? "The turn ended with an error" : "The turn ended with an error: \(label)",
                             session: s.id, project: p, agent: s.agentID), .news)
    }

    /// One lined up for an agent stopped, and the ones behind it wait (`TaskQueue`). The
    /// words of the task are the person's own, and still not for a lock screen when discreet.
    static func task(_ t: QueuedTask, discreet: Bool) -> Said {
        let words = PhoneSnapshot.cut(ApprovalRequest.oneLine(PhoneSnapshot.plain(t.text)), 120)
        return (LinkPushNote(kind: .failed, title: title(Agent.byID(t.agent).name, t.project),
                             body: "A lined-up task needs you. \(t.why)" + (discreet || words.isEmpty ? "" : "\n\(words)"),
                             session: t.session, project: t.project, agent: t.agent), .news)
    }

    static func stuck(_ s: Session, _ stuck: Stuck, discreet: Bool) -> Said {
        let p = project(of: s)
        return (LinkPushNote(kind: .failed, title: title(s.agent.name, p),
                             body: (discreet ? "Goes in circles" : stuck.text) + ". It goes on until you write to it or stop it",
                             session: s.id, project: p, agent: s.agentID, stuck: true), .news)
    }

    /// `trip` is a fact from `events.d` (docs/protocol.md).
    static func alarm(_ trip: [String: Any], sessions: [Session], discreet: Bool) -> Said {
        let id = trip["session"] as? String ?? "", s = sessions.first { $0.id == id }
        let top = trip["top"] as? String ?? trip["repo"] as? String ?? ""
        let p = s.map(project) ?? (top as NSString).lastPathComponent
        let who = s?.agent.name ?? (trip["agent"] as? String).map { Agent.byID($0).name } ?? "AgentBar"
        let stopped = trip["action"] as? String == "paused"
        var body = discreet ? "A tripwire fired" : PhoneTalk.text(SessionDetail.tripSentence(trip), limit: 400)
        if stopped { body += ". Everything is stopped" }
        return (LinkPushNote(kind: .alarm, title: title(who, p), body: body, session: id.isEmpty ? nil : id,
                             project: p.isEmpty ? nil : p, agent: s?.agentID), .news)
    }

    /// The title and the note are the agent's own words, cut and cleaned (`ShowStore`).
    static func shown(_ s: LinkShow, discreet: Bool) -> Said {
        let who = s.agent.map { Agent.byID($0).name } ?? "An agent", p = s.project ?? ""
        let words = PhoneTalk.text([s.title, s.note].filter { !$0.isEmpty }.joined(separator: "\n"), limit: 300)
        return (LinkPushNote(kind: .shown, title: title(who, p), body: discreet || words.isEmpty ? "Has something to show you" : words,
                             session: s.session, project: p.isEmpty ? nil : p, agent: s.agent, show: s.id), .news)
    }

    static func quiet(_ summary: String) -> Said {
        (LinkPushNote(kind: .quiet, title: "All quiet", body: summary), .news)
    }

    static func day(_ d: LinkDay, on day: String, discreet: Bool) -> Said? {
        LinkPushNote.dayReady(d, on: day, discreet: discreet).map { ($0, .news) }
    }

    static func limit(_ e: Notifier.Event) -> Said { (LinkPushNote(kind: .limit, title: e.title, body: e.body, session: e.id), .news) }

    static func test(mac: String) -> Said {
        (LinkPushNote(kind: .quiet, title: "It works", body: "Notifications from \(mac) reach this iPhone", session: LinkPushNote.test), .news)
    }
}

import Foundation

/// One session, at length: what it changed this turn and since it began, file by
/// file; its project's rewind points; the stops and trips that hit it; the shell
/// commands it ran (from the tape), the far-reaching ones marked; the approvals
/// answered for it; and what it cost. What the Session page draws and
/// `agentbar session <id>` prints — the island keeps its one line.
///
/// Built from plain values so it can be tested without a window, a `node` or a
/// ledger on disk: the engine's JSON (`snapshot.js session`), the ledger's rows and
/// the session's own fields go in, a value comes out. Nothing here changes
/// anything; the page's one action is the Rewind page's held button.
struct SessionDetail: Equatable {
    /// Who the page is about. A live row or a history line, reduced to what the
    /// page says, so a session that has ended still has a page.
    struct Subject: Equatable {
        var id: String
        var agent: String
        var agentName = ""
        var project = ""
        var cwd = ""
        var model = ""
        var state = ""
        var prompt = ""
        var startedAt: TimeInterval = 0
        var endedAt: TimeInterval = 0
        var costUsd: Double?
        var tokens: Int?
        var isLive = false

        var agentDisplayName: String { Agent.byID(agent, name: agentName).name }

        init(id: String, agent: String, agentName: String = "", project: String = "", cwd: String = "",
             model: String = "", state: String = "", prompt: String = "", startedAt: TimeInterval = 0,
             endedAt: TimeInterval = 0, costUsd: Double? = nil, tokens: Int? = nil, isLive: Bool = false) {
            self.id = id; self.agent = agent; self.agentName = agentName; self.project = project
            self.cwd = cwd; self.model = model; self.state = state; self.prompt = prompt
            self.startedAt = startedAt; self.endedAt = endedAt; self.costUsd = costUsd
            self.tokens = tokens; self.isLive = isLive
        }

        init(_ s: Session) {
            self.init(id: s.id, agent: s.agentID, agentName: s.agentName, project: s.project, cwd: s.cwd,
                      model: s.model, state: s.state.rawValue, prompt: s.prompt, startedAt: s.startedAt,
                      costUsd: s.costUsd, isLive: true)
        }

        init(_ r: HistoryStore.Record) {
            self.init(id: r.sessionId, agent: r.agent, agentName: r.agentName, project: r.project, cwd: r.cwd,
                      model: r.model, state: r.state, prompt: r.prompt, startedAt: r.startedAt,
                      endedAt: r.endedAt, costUsd: r.costUsd, tokens: r.weight?.total)
        }

        /// Cloud rows have no work tree on this Mac, so no points and no tape.
        var isLocal: Bool { !cwd.isEmpty }
    }

    struct FileChange: Equatable {
        var path: String
        /// git's letter: A added, M modified, D deleted, R moved, T type changed.
        var status: String
        var added: Int
        var removed: Int
        var binary = false
        /// Where it was before it was moved.
        var was: String?
    }

    /// A diff from one point to the work tree as it is now.
    struct Changes: Equatable {
        var since: Date
        var files: [FileChange] = []
        var total = 0, added = 0, removed = 0
        var isEmpty: Bool { total == 0 }
        /// The engine lists at most a few hundred files; the totals count all.
        var hidden: Int { max(0, total - files.count) }
    }

    /// One shell command off the tape.
    struct Command: Equatable {
        var at: Date
        var text: String
        /// Changes files in place (the engine's risky table).
        var risky = false
        /// A point was taken just before it, so it can be rewound past.
        var protected = false
        /// Why a risky command ran without a point ("busy", "budget"), when one did.
        var why = ""
        /// What it did that no rewind can take back, one hint per reach.
        var external: [String] = []

        /// The commands the page draws in ink rather than grey.
        var isFlagged: Bool { !external.isEmpty || (risky && !protected) }
    }

    /// A stop, a resume, a trip or a rewind that touched this session.
    struct Event: Equatable {
        var at: Date
        var kind: String
        var text: String
    }

    var subject: Subject
    /// The project is a git work tree and rewind keeps points for it.
    var isProtected = false
    /// The engine could not read the work tree just now (a snapshot held the lock).
    var busy = false
    /// A local session the engine gave no answer for (node missing, or hooks older
    /// than the `session` verb): the page must not call that "not a git project".
    var engineMissing = false
    var top = ""
    var turn: Changes?
    var overall: Changes?
    /// The project's points, newest first; `mine` marks this session's.
    var points: [Rewind.Point] = []
    var commands: [Command] = []
    var events: [Event] = []
    var approvals: [DecisionLedger.Record] = []

    var ownPoints: [Rewind.Point] { points.filter { $0.session == subject.id } }
    var flaggedCommands: [Command] { commands.filter(\.isFlagged) }
    var byRules: Int { approvals.filter { $0.via == "rule" && $0.decision != "watch" }.count }
    var byYou: Int { approvals.filter { $0.isPersonal && $0.decision != "watch" }.count }

    // MARK: - Building (pure)

    /// The page's value from what the engine said (`engine` may be nil: node
    /// missing, a cloud row) and the ledger's rows, oldest first.
    static func make(subject: Subject, engine: [String: Any]?, ledger: [DecisionLedger.Record],
                     commandLimit: Int = 120) -> SessionDetail {
        var d = SessionDetail(subject: subject)
        d.engineMissing = engine == nil && subject.isLocal
        if let o = engine {
            d.isProtected = o["protected"] as? Bool == true
            d.busy = o["busy"] as? Bool == true
            d.top = o["top"] as? String ?? ""
            d.turn = changes(o["turn"])
            d.overall = changes(o["overall"])
            d.points = (o["points"] as? [[String: Any]] ?? []).compactMap(Rewind.point)
            d.commands = Array((o["tape"] as? [[String: Any]] ?? []).compactMap(command).suffix(commandLimit).reversed())
        }
        d.approvals = ledger.filter { $0.event.isEmpty && $0.sessionId == subject.id }
            .sorted { $0.ts > $1.ts }
        d.events = events(ledger.filter { !$0.event.isEmpty }, subject: subject, top: d.top)
        return d
    }

    static func changes(_ v: Any?) -> Changes? {
        guard let o = v as? [String: Any] else { return nil }
        let ts = (o["sinceTs"] as? NSNumber)?.doubleValue ?? 0
        var c = Changes(since: Date(timeIntervalSince1970: ts / 1000))
        c.files = (o["files"] as? [[String: Any]] ?? []).compactMap(fileChange)
        let total = o["total"] as? [String: Any] ?? [:]
        c.total = max(int(total["files"]), c.files.count)
        c.added = int(total["added"])
        c.removed = int(total["removed"])
        return c
    }

    static func fileChange(_ f: [String: Any]) -> FileChange? {
        guard let p = f["path"] as? String, !p.isEmpty else { return nil }
        return FileChange(path: p, status: f["status"] as? String ?? "M", added: int(f["added"]),
                          removed: int(f["removed"]), binary: f["binary"] as? Bool == true, was: f["was"] as? String)
    }

    static func command(_ e: [String: Any]) -> Command? {
        guard let text = e["cmd"] as? String, !text.isEmpty else { return nil }
        let ts = (e["ts"] as? NSNumber)?.doubleValue ?? 0
        return Command(at: Date(timeIntervalSince1970: ts / 1000), text: text,
                       risky: e["risky"] as? Bool == true, protected: e["protected"] as? Bool == true,
                       why: e["why"] as? String ?? "", external: e["external"] as? [String] ?? [])
    }

    /// The event rows that belong on this page: a trip naming this session, a
    /// rewind of its project, and the stops and resumes while it was open (a stop
    /// stops everyone, so it hit this session too). Newest first.
    static func events(_ rows: [DecisionLedger.Record], subject: Subject, top: String) -> [Event] {
        let from = subject.startedAt > 0 ? subject.startedAt : 0
        let to = subject.endedAt > 0 ? subject.endedAt : .infinity
        var out: [Event] = []
        for r in rows {
            let detail = r.detail.data(using: .utf8)
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let at = Date(timeIntervalSince1970: r.ts)
            switch r.event {
            case "trip":
                guard detail["session"] as? String == subject.id else { continue }
                out.append(Event(at: at, kind: "trip", text: tripSentence(detail)))
            case "rewind":
                let projectTop = detail["top"] as? String ?? r.cwd
                guard !projectTop.isEmpty, projectTop == top || projectTop == subject.cwd else { continue }
                out.append(Event(at: at, kind: "rewind", text: r.display))
            case "stop" where detail["session"] != nil:
                guard detail["session"] as? String == subject.id else { continue }
                out.append(Event(at: at, kind: "stop", text: "Stopped by you" + (r.via == "phone" ? ", from the iPhone" : "")))
            case "stop", "resume":
                guard r.ts >= from, r.ts <= to else { continue }
                out.append(Event(at: at, kind: r.event, text: r.event == "stop" ? "Every agent stopped" : "Resumed"))
            default:
                continue
            }
        }
        return out.sorted { $0.at > $1.at }
    }

    /// "The same command ran 8 times in a row" — what a trip says, in a line.
    static func tripSentence(_ d: [String: Any]) -> String {
        let what = d["what"] as? String ?? ""
        switch d["wire"] as? String ?? "" {
        case "loop":
            let n = int(d["count"])
            return "Loop: the same command ran \(n) times in a row" + (what.isEmpty ? "" : " — \(what)")
        case "canary": return "Canary: a decoy secret showed up in a tool's output" + (what.isEmpty ? "" : " (\(what))")
        case "burn": return "Burn: spend passed the hourly limit"
        case "policy:protect": return "Policy: a write to \(what) was refused"
        case "policy:refuse": return "Policy: a command was refused — \(what)"
        case let w: return w.isEmpty ? "Tripped" : "Tripped: \(w)"
        }
    }

    private static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    // MARK: - Words

    /// "+320 −80 · 14 files".
    static func stat(_ c: Changes) -> String {
        "+\(c.added) −\(c.removed) · \(c.total) file\(c.total == 1 ? "" : "s")"
    }

    /// A line of plain text for the CLI and the page's accessibility: everything
    /// the page says, in reading order.
    var lines: [String] {
        var out: [String] = []
        let who = [subject.agentDisplayName, subject.project].filter { !$0.isEmpty }.joined(separator: " · ")
        out.append(who.isEmpty ? subject.id : who)
        if !isProtected {
            out.append("Not a git project here, so no rewind points or tape.")
        } else {
            if let t = turn { out.append("This turn: " + Self.stat(t)) }
            if let o = overall { out.append("Since it began: " + Self.stat(o)) }
            out.append("\(ownPoints.count) rewind point\(ownPoints.count == 1 ? "" : "s") of its own, \(points.count) in the project")
            out.append("\(commands.count) command\(commands.count == 1 ? "" : "s") on the tape, \(flaggedCommands.count) flagged")
        }
        for e in events { out.append(e.text) }
        if !approvals.isEmpty { out.append("Approvals: \(byYou) by you, \(byRules) by your rules") }
        return out
    }
}

extension SessionDetail {
    /// The engine's answer for a subject, off the main queue: one `node`.
    static func engine(cwd: String, session: String) -> [String: Any]? {
        guard !cwd.isEmpty else { return nil }
        return Rewind.call(["session", cwd, session], timeout: 15)
    }

    /// Everything the page needs, read now. Slow (a `node`, the ledger): call off
    /// the main queue.
    static func load(_ subject: Subject) -> SessionDetail {
        make(subject: subject, engine: subject.isLocal ? engine(cwd: subject.cwd, session: subject.id) : nil,
             ledger: DecisionLedger.all())
    }
}

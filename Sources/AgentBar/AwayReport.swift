import Foundation

/// While you were away, at length: what each session did over a span the person
/// picks — since they last left the Mac, overnight, or the last day — with what it
/// changed, what your rules answered for it, what tripped and what it spent.
///
/// The island's `AwayRecap` says it in one line, once, on coming back. This is the
/// page behind it, in Your Day's window, and it is only ever opened by a click (the
/// menu's **While You Were Away…**, Your Day's Share menu): a report that opened
/// itself every morning would be a recap on a schedule (CLAUDE.md rule 2).
/// `agentbar away [--since …]` prints the same thing.
struct AwayReport: Equatable {
    enum Span: Equatable {
        /// The last time the person left the Mac for longer than `AwaySpans.minimum`.
        case sinceAway(from: TimeInterval, to: TimeInterval)
        /// 20:00 the evening before to 09:00, or to now while it is still night.
        case overnight
        /// The last 24 hours.
        case day

        func bounds(now: TimeInterval, calendar: Calendar = .current) -> (TimeInterval, TimeInterval) {
            switch self {
            case .sinceAway(let from, _):
                // Everything since the person left, up to now: what finished after they
                // came back is still news to whoever opened the report.
                return (from, now)
            case .day:
                return (now - 86_400, now)
            case .overnight:
                return AwayReport.night(now: now, calendar: calendar)
            }
        }
    }

    /// One session's line.
    struct Row: Equatable {
        enum Outcome: String { case done, failed, waiting, working, ended }
        var sessionId: String
        var agent: String
        var agentName = ""
        var project = ""
        var cwd = ""
        var outcome: Outcome
        var at: TimeInterval
        var change: RepoChange?
        var byRules = 0
        var byYou = 0
        var trips: [String] = []
        var costUsd: Double?
        var tokens: Int?
        /// The history line or live row it came from, so a click can open its page.
        var subject: SessionDetail.Subject

        var agentDisplayName: String { Agent.byID(agent, name: agentName).name }
    }

    /// A live row, reduced to what the report reads — `Session` itself is built
    /// from a file, and the report is tested without one.
    struct Live: Equatable {
        var id: String
        var agent: String
        var agentName = ""
        var project = ""
        var cwd = ""
        var state: String
        var ts: TimeInterval
        var startedAt: TimeInterval = 0
        var costUsd: Double?

        init(id: String, agent: String, agentName: String = "", project: String = "", cwd: String = "",
             state: String, ts: TimeInterval, startedAt: TimeInterval = 0, costUsd: Double? = nil) {
            self.id = id; self.agent = agent; self.agentName = agentName; self.project = project
            self.cwd = cwd; self.state = state; self.ts = ts; self.startedAt = startedAt; self.costUsd = costUsd
        }

        init(_ s: Session) {
            self.init(id: s.id, agent: s.agentID, agentName: s.agentName, project: s.project, cwd: s.cwd,
                      state: s.failed ? Session.State.error.rawValue : s.state.rawValue, ts: s.ts, startedAt: s.startedAt, costUsd: s.costUsd)
        }
    }

    var since: TimeInterval
    var until: TimeInterval
    var rows: [Row] = []
    /// Rules that answered, across every session (some rows have no session left).
    var byRules = 0
    var byYou = 0
    var stops = 0
    var rewinds = 0
    /// Trips that named no session still on the list, said here so none is lost.
    var otherTrips: [String] = []

    var done: Int { rows.filter { $0.outcome == .done || $0.outcome == .ended }.count }
    var failed: Int { rows.filter { $0.outcome == .failed }.count }
    var waiting: Int { rows.filter { $0.outcome == .waiting }.count }
    var working: Int { rows.filter { $0.outcome == .working }.count }
    var trips: Int { rows.reduce(otherTrips.count) { $0 + $1.trips.count } }
    var filesChanged: Int { rows.compactMap(\.change).reduce(0) { $0 + $1.files } }
    var cost: Double? {
        let known = rows.compactMap(\.costUsd)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
    var isEmpty: Bool { rows.isEmpty && byRules == 0 && stops == 0 && rewinds == 0 && otherTrips.isEmpty }

    // MARK: - Building (pure)

    /// The report over `[since, until]`.
    ///
    /// A session is on it when it ended in the span (its history line), or it is
    /// still open and wrote its state in the span — waiting on the person, or
    /// still at work. A live row overrides its own history line: a session that
    /// finished a turn and then asked a question is waiting, not done.
    static func make(since: TimeInterval, until: TimeInterval, history: [HistoryStore.Record],
                     live: [Live], ledger: [DecisionLedger.Record]) -> AwayReport {
        var report = AwayReport(since: since, until: until)
        var rows: [String: Row] = [:]
        for h in history where h.endedAt >= since && h.endedAt <= until {
            let outcome: Row.Outcome = h.state == "error" ? .failed : h.state == "done" ? .done : .ended
            rows[h.sessionId] = Row(sessionId: h.sessionId, agent: h.agent, agentName: h.agentName,
                                    project: h.project, cwd: h.cwd, outcome: outcome, at: h.endedAt,
                                    change: h.change.flatMap { $0.isEmpty ? nil : $0 },
                                    costUsd: h.costUsd, tokens: h.weight?.total,
                                    subject: SessionDetail.Subject(h))
        }
        for l in live where l.ts >= since && l.ts <= until {
            let outcome: Row.Outcome
            switch l.state {
            case "permission", "question": outcome = .waiting
            case "thinking", "tool": outcome = .working
            case "error": outcome = .failed
            case "done": outcome = .done
            default:
                // Idle between turns, and no turn ended in the span: nothing to say.
                guard rows[l.id] != nil else { continue }
                outcome = rows[l.id]!.outcome
            }
            var row = rows[l.id] ?? Row(sessionId: l.id, agent: l.agent, agentName: l.agentName, project: l.project,
                                        cwd: l.cwd, outcome: outcome, at: l.ts,
                                        subject: SessionDetail.Subject(id: l.id, agent: l.agent))
            row.outcome = outcome
            row.at = max(row.at, l.ts)
            if let c = l.costUsd { row.costUsd = c }
            row.subject = SessionDetail.Subject(id: l.id, agent: l.agent, agentName: l.agentName, project: l.project,
                                                cwd: l.cwd, state: l.state, startedAt: l.startedAt,
                                                costUsd: row.costUsd, tokens: row.tokens, isLive: true)
            rows[l.id] = row
        }

        for r in ledger where r.ts >= since && r.ts <= until {
            if r.event.isEmpty {
                guard r.decision != "watch" else { continue }
                let byRule = r.via == "rule"
                if byRule { report.byRules += 1 } else if r.isPersonal { report.byYou += 1 }
                if rows[r.sessionId] != nil {
                    if byRule { rows[r.sessionId]!.byRules += 1 } else if r.isPersonal { rows[r.sessionId]!.byYou += 1 }
                }
                continue
            }
            switch r.event {
            case "stop": report.stops += 1
            case "rewind": report.rewinds += 1
            case "trip":
                let d = r.detail.data(using: .utf8)
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                let line = SessionDetail.tripSentence(d)
                if let s = d["session"] as? String, rows[s] != nil { rows[s]!.trips.append(line) }
                else { report.otherTrips.append(line) }
            default: break
            }
        }
        // What wants the person first, then what broke, then the rest by time.
        let rank: [Row.Outcome: Int] = [.waiting: 0, .failed: 1, .working: 2, .done: 3, .ended: 3]
        report.rows = rows.values.sorted {
            let a = rank[$0.outcome] ?? 9, b = rank[$1.outcome] ?? 9
            if a != b { return a < b }
            if $0.trips.isEmpty != $1.trips.isEmpty { return !$0.trips.isEmpty }
            return $0.at > $1.at
        }
        return report
    }

    /// The last night as a span: 20:00 until 09:00, clipped to now. After 20:00 it
    /// is tonight so far; before, the night that began the evening before.
    static func night(now: TimeInterval, calendar: Calendar = .current) -> (TimeInterval, TimeInterval) {
        let date = Date(timeIntervalSince1970: now)
        let today = calendar.startOfDay(for: date)
        let tonight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: today)!
        if date >= tonight { return (tonight.timeIntervalSince1970, now) }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: yesterday)!
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: today)!
        return (evening.timeIntervalSince1970, min(now, morning.timeIntervalSince1970))
    }

    // MARK: - Words

    /// "3 done · 1 failed · 2 waiting" — each clause only when it says something.
    var headline: String {
        var parts: [String] = []
        if done > 0 { parts.append("\(done) done") }
        if failed > 0 { parts.append("\(failed) failed") }
        if waiting > 0 { parts.append("\(waiting) waiting on you") }
        if working > 0 { parts.append("\(working) still working") }
        return parts.isEmpty ? "Nothing finished" : parts.joined(separator: " · ")
    }

    /// A trip's line without what it quoted (a command, a path), for an image.
    static func shortTrip(_ line: String) -> String {
        let kind = line.split(separator: ":", maxSplits: 1).first.map(String.init) ?? line
        return kind == line ? line : "\(kind) tripwire went off"
    }

    static func outcomeWord(_ o: Row.Outcome) -> String {
        switch o {
        case .done: return "done"
        case .failed: return "failed"
        case .waiting: return "waiting on you"
        case .working: return "working"
        case .ended: return "ended"
        }
    }
}

/// When the person last left the Mac, kept across launches so the report can offer
/// "since you left" after the island's one-line recap is long gone. One idle read
/// every half minute; nothing else is watched.
final class AwaySpans {
    static let shared = AwaySpans()
    /// Shorter than this was a coffee, not an absence.
    static let minimum: TimeInterval = 10 * 60
    private static let fromKey = "awayLastFrom", toKey = "awayLastTo"

    private var leftAt: TimeInterval?
    private var timer: Timer?

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let span = self.step(idle: InputIdle.seconds(), now: Date().timeIntervalSince1970) {
                UserDefaults.standard.set(span.from, forKey: Self.fromKey)
                UserDefaults.standard.set(span.to, forKey: Self.toKey)
            }
        }
    }

    /// One look at the idle clock: a finished absence when the person just came
    /// back from one at least `minimum` long. Pure apart from `leftAt`.
    func step(idle: TimeInterval, now: TimeInterval) -> (from: TimeInterval, to: TimeInterval)? {
        if idle >= AwayWatch.awayAfter {
            if leftAt == nil { leftAt = now - idle }
            return nil
        }
        guard let left = leftAt, idle < 30 else { return nil }
        leftAt = nil
        let back = now - idle
        return back - left >= Self.minimum ? (left, back) : nil
    }

    /// The last absence, if one was seen.
    static var last: (from: TimeInterval, to: TimeInterval)? {
        let d = UserDefaults.standard
        let from = d.double(forKey: fromKey), to = d.double(forKey: toKey)
        return from > 0 && to > from ? (from, to) : nil
    }
}

import Foundation

/// Agent Arena: the agents on this Mac side by side, over a span — the same four
/// numbers for each, from the per-day aggregates (`DayLog`).
///
/// A comparison, not a verdict. Each figure is something AgentBar measured, and an
/// agent with too little behind it is listed but not ranked: a median of three
/// turns is an anecdote. The order is turns finished — how much each one did here —
/// and nothing on the card says better or worse; the numbers do that or nothing does.
///
/// - **Median turn**: a turn is one working stretch (`WorkSpans`), so this is how
///   long a typical run of thinking and tools lasted before it stopped.
/// - **Waited on you**: the share of turns during which, or right after which, one
///   of its requests sat waiting for your answer. Only for the agents whose
///   permission prompts pass through AgentBar; for the rest nobody can know.
/// - **Ended in error**: sessions the agent itself reported as failed.
/// - **Cost per working hour**: where a cost was kept (`costUsd`), that cost over
///   the working time of the same sessions. Absent when nothing was measured.
struct AgentArena: Equatable {
    /// Fewer turns than this and an agent is listed, not ranked.
    static let minTurns = 10
    /// Less measured working time than this and a cost per hour is not quoted:
    /// five minutes at $1 is not "$12 an hour".
    static let minCostSeconds: TimeInterval = 10 * 60
    /// The agents whose permission requests reach AgentBar (`requests.d`) — the only
    /// ones for which "waited on you" is a measurement rather than a zero.
    static let asksThroughAgentBar: Set<String> = ["claude", "codex", "copilot"]

    struct Entry: Equatable {
        let id: String
        let name: String
        var turns = 0
        var sessions = 0
        var seconds: TimeInterval = 0
        var medianTurn: TimeInterval?
        /// 0…1, nil when it cannot be known for this agent.
        var waitedShare: Double?
        var errors = 0
        var costPerHour: Double?
        var costSessions = 0
    }

    /// Enough data, most turns first.
    var ranked: [Entry] = []
    /// Too little to compare, most turns first.
    var unranked: [Entry] = []

    var isEmpty: Bool { ranked.isEmpty && unranked.isEmpty }

    static func make(days: [DayLog.Day]) -> AgentArena {
        struct Acc { var name = ""; var turns: [Int] = []; var waited = 0; var sessions = 0
                     var seconds: TimeInterval = 0; var errors = 0
                     var cost = 0.0; var costSessions = 0; var costSeconds: TimeInterval = 0 }
        var by: [String: Acc] = [:]
        for d in days {
            for (id, a) in d.agents {
                var x = by[id] ?? Acc()
                if x.name.isEmpty { x.name = a.name }
                x.turns += a.turns
                x.waited += a.waitedTurns
                x.sessions += a.sessions
                x.seconds += a.seconds
                x.errors += a.errors
                x.cost += a.cost
                x.costSessions += a.costSessions
                x.costSeconds += a.costSeconds
                by[id] = x
            }
        }
        var entries: [Entry] = []
        for (id, x) in by where x.sessions > 0 {
            var e = Entry(id: id, name: Agent.byID(id, name: x.name).name)
            e.turns = x.turns.count
            e.sessions = x.sessions
            e.seconds = x.seconds
            e.medianTurn = median(x.turns)
            if asksThroughAgentBar.contains(id), !x.turns.isEmpty {
                e.waitedShare = Double(min(x.waited, x.turns.count)) / Double(x.turns.count)
            }
            e.errors = x.errors
            if x.costSessions > 0, x.costSeconds >= minCostSeconds {
                e.costPerHour = x.cost / (x.costSeconds / 3_600)
                e.costSessions = x.costSessions
            }
            entries.append(e)
        }
        let order: (Entry, Entry) -> Bool = { a, b in
            a.turns != b.turns ? a.turns > b.turns : a.sessions != b.sessions ? a.sessions > b.sessions : a.id < b.id
        }
        var arena = AgentArena()
        arena.ranked = entries.filter { $0.turns >= minTurns }.sorted(by: order)
        arena.unranked = entries.filter { $0.turns < minTurns }.sorted(by: order)
        return arena
    }

    /// The middle value; the mean of the two middle ones for an even count.
    static func median(_ xs: [Int]) -> TimeInterval? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? TimeInterval(s[mid]) : TimeInterval(s[mid - 1] + s[mid]) / 2
    }

    // MARK: - Words

    /// "4m 12s", "38s", "1h 5m" — a turn is short enough that seconds matter.
    static func turnLength(_ s: TimeInterval) -> String {
        let n = Int(s.rounded())
        if n < 60 { return "\(max(1, n))s" }
        if n < 3_600 { return n % 60 == 0 ? "\(n / 60)m" : "\(n / 60)m \(n % 60)s" }
        return HistoryDigest.duration(s)
    }

    static func percent(_ x: Double) -> String { "\(Int((x * 100).rounded())) %" }

    static func dollars(_ x: Double) -> String {
        x >= 100 ? String(format: "$%.0f", x) : String(format: "$%.2f", x)
    }

    /// "Gemini (6 turns), Cursor (2 turns)".
    static func notEnough(_ entries: [Entry]) -> String {
        entries.map { "\($0.name) (\($0.turns) turn\($0.turns == 1 ? "" : "s"))" }.joined(separator: ", ")
    }

    /// What the card says about one agent, as a sentence — for VoiceOver and tests.
    static func spoken(_ e: Entry) -> String {
        var parts = ["\(e.name): \(e.turns) turns"]
        if let m = e.medianTurn { parts.append("median turn \(turnLength(m))") }
        if let w = e.waitedShare { parts.append("\(percent(w)) waited on you") }
        parts.append("\(e.errors) ended in error")
        if let c = e.costPerHour { parts.append("\(dollars(c)) per working hour") }
        return parts.joined(separator: ", ")
    }
}

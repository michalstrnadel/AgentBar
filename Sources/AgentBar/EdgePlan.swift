import Cocoa

/// What the island shows when it sits on a screen edge, decided from plain values:
/// which stage it is in, whose rings the rail lists and what each one says. No
/// panel, pointer or store in here, so the answers can be read and tested.
enum EdgePlan {
    struct Inputs: Equatable {
        /// The pointer rested on it (or something holds it open).
        var open = false
        /// The whole panel: a ring was clicked, or the keyboard queue, a game or the
        /// office has it.
        var full = false
        /// The pointer is at the edge, or only just left.
        var near = false
        var waiting = false
        var flashing = false
        /// The ring under the pointer, or the one it went to its card from.
        var pointed: String?
        /// The card the person pinned.
        var pinned: String?
    }

    /// Something waiting swells the dot into the nub, the one change this island
    /// makes unasked, as the pill under the notch turns to "approve?". It never
    /// goes further than that without the pointer.
    static func stage(_ i: Inputs) -> EdgeRailView.Stage {
        if i.full { return .full }
        if i.open || i.pinned != nil {
            return (i.pointed ?? i.pinned).map { .card(agentID: $0) } ?? .rail
        }
        return i.near || i.waiting || i.flashing ? .nub : .dot
    }

    // MARK: - Who is in the rail

    /// Agents in one fixed order, so rings and dots hold their places while the
    /// sessions behind them trade priority.
    static func ordered(_ ids: Set<String>) -> [String] {
        let known = Agent.all.map(\.id)
        return ids.sorted { a, b in
            let (x, y) = (known.firstIndex(of: a) ?? .max, known.firstIndex(of: b) ?? .max)
            return x == y ? a < b : x < y
        }
    }

    /// Every agent with a session, then whoever else the island's usage line would
    /// name (`UsageCenter.relevant`). Never empty: the rail is a way to the menu.
    static func agents(sessions: [Session], relevant: [UsageCenter.Reading]) -> [String] {
        var ids = Set(sessions.map(\.agentID))
        let covered = Set(ids.compactMap(UsageCenter.provider(forAgent:)))
        for r in relevant where !covered.contains(r.provider) {
            // The provider's own agent, by the table that maps the other way.
            let id = r.provider.lowercased()
            if UsageCenter.provider(forAgent: id) == r.provider { ids.insert(id) }
        }
        return ids.isEmpty ? ["claude"] : ordered(ids)
    }

    static func rings(_ agents: [String], sessions: [Session],
                      readings: [UsageCenter.Reading], now: Date = Date()) -> [EdgeRing] {
        agents.map { id in
            let top = top(of: id, in: sessions)
            let waiting = top?.state.waitsOnHuman == true
            let used = used(reading(for: id, in: readings), now: now)
            let caption = waiting ? word(top) : used.map(EdgeRing.percent) ?? word(top)
            return EdgeRing(agentID: id, name: name(of: id, in: sessions), usedPercent: used,
                            caption: caption, waiting: waiting)
        }
    }

    /// The window closest to running out, of those still open. An expired one says
    /// nothing about now.
    static func used(_ reading: UsageCenter.Reading?, now: Date = Date()) -> Double? {
        reading?.windows.filter { !$0.expired(now: now) && $0.usedPercent.isFinite }
            .map(\.usedPercent).max()
    }

    static func reading(for agent: String, in readings: [UsageCenter.Reading]) -> UsageCenter.Reading? {
        UsageCenter.provider(forAgent: agent).flatMap { p in readings.first { $0.provider == p } }
    }

    static func name(of agent: String, in sessions: [Session]) -> String {
        (sessions.first { $0.agentID == agent }?.agent ?? Agent.byID(agent)).name
    }

    /// The agent's most urgent session; the first of equals.
    static func top(of agent: String, in sessions: [Session]) -> Session? {
        sessions.filter { $0.agentID == agent }.enumerated()
            .max { ($0.element.priority, -$0.offset) < ($1.element.priority, -$1.offset) }?.element
    }

    /// The state in a word, for a ring whose provider publishes no limit.
    static func word(_ s: Session?) -> String {
        switch s?.state {
        case .permission: return "approve?"
        case .question:   return "answer?"
        case .error:      return "failed"
        case .done:       return "done"
        case .some(let state) where state.isWorking: return "working"
        default:          return "idle"
        }
    }

    /// The card's sentence when there is no limit to show.
    static func sentence(_ s: Session?) -> String {
        guard let s else { return "Nothing running." }
        let place = s.project.isEmpty ? "" : " in \(s.project)"
        switch s.state {
        case .error: return "Failed\(place)"
        case .done:  return "Done\(place)"
        case let state where state.isWorking:
            return s.label.isEmpty ? "Working\(place)" : "\(s.label)\n\(s.project)"
        default:     return "Idle\(place)"
        }
    }

    /// The dots: an agent at work in its own colour, one whose session failed in
    /// red, and nobody else.
    static func dots(_ sessions: [Session]) -> [NSColor] {
        ordered(Set(sessions.map(\.agentID))).compactMap { id in
            guard let s = top(of: id, in: sessions) else { return nil }
            if s.state == .error { return .systemRed }
            return s.state.isWorking || s.state.waitsOnHuman ? IconRenderer.legibleOnDark(s.agent.brand) : nil
        }
    }
}

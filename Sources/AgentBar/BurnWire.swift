import Foundation

/// The burn tripwire: spending past the person's own rate stops everyone. The hooks
/// cannot see cost, so this one lives in the app; the threshold is the same file the
/// others read (`tripwires.json`, `burn`: dollars per hour; 0 or missing is off), set
/// with `agentbar tripwire burn 20` or in Settings.
///
/// The rate is measured, not guessed: for each session, what its cost rose by over
/// the last hour of samples, summed. A trip writes the same two things a hook's trip
/// does — a `trip` fact for the ledger and the `paused` file — so it is a refusal
/// like any other stop, and Hold to resume is the way on (rule 3).
final class BurnWire {
    static let shared = BurnWire()
    static let window: TimeInterval = 3600

    /// Per session: (when, cost) samples within the window, oldest first.
    private var samples: [String: [(at: Date, cost: Double)]] = [:]
    /// One trip per stop: after a resume the window starts afresh.
    private var tripped = false

    static var limit: Double {
        let url = AgentBarHome.url("tripwires.json")
        guard let data = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let n = (o["burn"] as? NSNumber)?.doubleValue, n.isFinite, n > 0 else { return 0 }
        return n
    }

    func observe(_ sessions: [Session], now: Date = Date(), limit: Double = BurnWire.limit) {
        if PauseSwitch.shared.isPaused {
            // A stop, from anywhere, resets the clock: what was spent before it is
            // not spent again after the resume.
            samples.removeAll()
            tripped = false
            return
        }
        guard limit > 0 else { samples.removeAll(); return }
        let rate = record(sessions, now: now)
        guard !tripped, rate >= limit else { return }
        tripped = true
        trip(rate: rate, limit: limit)
    }

    /// Adds this tick's samples and returns the spend over the window, in dollars.
    @discardableResult
    func record(_ sessions: [Session], now: Date) -> Double {
        var total = 0.0
        var seen = Set<String>()
        for s in sessions {
            guard let cost = s.costUsd, cost.isFinite, cost >= 0 else { continue }
            seen.insert(s.id)
            var list = samples[s.id, default: []].filter { now.timeIntervalSince($0.at) <= Self.window }
            list.append((now, cost))
            samples[s.id] = list
            if let first = list.first { total += max(0, cost - first.cost) }
        }
        for id in samples.keys where !seen.contains(id) { samples[id] = nil }
        return total
    }

    func reset() { samples.removeAll(); tripped = false }

    private func trip(rate: Double, limit: Double) {
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        let fact: [String: Any] = ["ts": ms, "kind": "trip", "wire": "burn", "via": "app",
                                   "what": String(format: "$%.2f in the last hour (limit $%.2f)", rate, limit),
                                   "action": "paused"]
        let events = AgentBarHome.url("events.d", isDirectory: true)
        try? FileManager.default.createDirectory(at: events, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: fact) {
            try? data.write(to: events.appendingPathComponent("\(ms)-\(getpid())-trip.json"), options: .atomic)
        }
        let paused = AgentBarHome.url("paused")
        if !FileManager.default.fileExists(atPath: paused.path) {
            try? Data("{\"since\":\(ms),\"via\":\"tripwire:burn\",\"frozen\":[]}\n".utf8).write(to: paused, options: .atomic)
        }
        PauseSwitch.shared.refresh()
    }
}

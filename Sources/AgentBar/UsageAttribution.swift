import Foundation

/// Who spent the window. A provider says "you are at 72 % of your 5 hours"; only
/// something that also watches the sessions can say *which work* got it there.
/// Each time a window's percentage rises, the rise is split among that provider's
/// sessions that were working during it (equally: the provider does not say more),
/// and kept under the session's project. A rise with nobody working — a chat in
/// the browser, another Mac — is "elsewhere", which is an answer too.
///
/// In memory only, and per window: when a window resets its tally starts over,
/// because last week's spenders are not this week's news.
final class UsageAttribution {
    static let shared = UsageAttribution()

    struct Share: Equatable {
        let label: String       // project, or "elsewhere"
        let percent: Double     // points of the window
    }

    /// A session counts as working through a refresh if it worked within this long.
    static let grace: TimeInterval = 90
    static let elsewhere = "elsewhere"

    private let lock = NSLock()
    /// provider → (session id → (project, last seen working))
    private var working: [String: [String: (project: String, at: Date)]] = [:]
    /// window key → (last percent, tally by label)
    private var tallies: [String: (last: Double, reset: TimeInterval, by: [String: Double])] = [:]

    /// From the session store, on every tick.
    func observe(_ sessions: [Session], now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        for s in sessions where s.state.isWorking {
            guard let provider = UsageCenter.provider(forAgent: s.agentID) else { continue }
            working[provider, default: [:]][s.id] = (s.project.isEmpty ? s.agentName : s.project, now)
        }
        for (p, map) in working {
            working[p] = map.filter { now.timeIntervalSince($0.value.at) < 3600 }
        }
    }

    private static func key(_ provider: String, _ w: UsageWindow) -> String { provider + "\u{0}" + w.name }

    /// From each usage refresh. A rise is split among who was working.
    func record(_ readings: [UsageCenter.Reading], now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        for r in readings {
            let active = (working[r.provider] ?? [:]).values.filter { now.timeIntervalSince($0.at) <= Self.grace }
            for w in r.windows where !w.expired(now: now) {
                let k = Self.key(r.provider, w)
                let reset = (w.resetsAt?.timeIntervalSince1970 ?? 0).rounded()
                guard var t = tallies[k], abs(t.reset - reset) <= 60, w.usedPercent >= t.last - UsagePace.jitter else {
                    // First sight, a reset, or a drop: start a tally from here.
                    tallies[k] = (w.usedPercent, reset, [:])
                    continue
                }
                let rise = w.usedPercent - t.last
                if rise > 0 {
                    let labels = Set(active.map(\.project))
                    if labels.isEmpty {
                        t.by[Self.elsewhere, default: 0] += rise
                    } else {
                        for l in labels { t.by[l, default: 0] += rise / Double(labels.count) }
                    }
                }
                t.last = max(t.last, w.usedPercent)  // a point back and forth is not spent twice
                tallies[k] = t
            }
        }
    }

    /// Largest first; only what moved the window by at least half a point.
    func shares(provider: String, window: UsageWindow) -> [Share] {
        lock.lock(); defer { lock.unlock() }
        guard let t = tallies[Self.key(provider, window)] else { return [] }
        return t.by.filter { $0.value >= 0.5 }
            .map { Share(label: $0.key, percent: $0.value) }
            .sorted { $0.percent > $1.percent }
    }

    /// "parser 9% · api 4% · elsewhere 2%", at most three names.
    static func line(_ shares: [Share]) -> String? {
        guard !shares.isEmpty else { return nil }
        var parts = shares.prefix(3).map { "\($0.label) \(Int($0.percent.rounded()))%" }
        let rest = shares.dropFirst(3).reduce(0) { $0 + $1.percent }
        if rest >= 0.5 { parts.append("others \(Int(rest.rounded()))%") }
        return parts.joined(separator: " · ")
    }

    /// A tally as if it had been measured: the render harness and tests.
    func prime(provider: String, window: UsageWindow, by: [String: Double]) {
        lock.lock(); defer { lock.unlock() }
        tallies[Self.key(provider, window)] = (window.usedPercent,
                                               (window.resetsAt?.timeIntervalSince1970 ?? 0).rounded(), by)
    }

    func reset() { lock.lock(); working.removeAll(); tallies.removeAll(); lock.unlock() }
}

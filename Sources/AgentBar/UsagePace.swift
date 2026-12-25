import Foundation

/// When a quota window runs out at the pace you are going.
///
/// "73 % used" is a fact about the past; the question at 14:00 is whether the
/// afternoon fits. This keeps the last few hours of each window's readings and
/// fits a line through the recent ones. It speaks only when the line says the
/// window ends **before it resets** — a forecast that changes nothing would be
/// a number to read and nothing to do — and it never notifies: a forecast wants
/// no answer (CLAUDE.md rule 2).
final class UsagePace {
    static let shared = UsagePace()

    struct Sample: Equatable { let t: TimeInterval; let used: Double }

    struct Forecast: Equatable {
        /// When the window reaches 100 % at this pace.
        let runsOutAt: Date
        /// Percent per hour, for the tooltip.
        let perHour: Double
    }

    /// How far back the fit looks, and how much it needs before it says anything.
    static let fitWindow: TimeInterval = 45 * 60
    static let minSpan: TimeInterval = 10 * 60
    static let minSamples = 4
    static let keep: TimeInterval = 3 * 3600
    /// Sessions answered at the same moment disagree by a point: 64, 63, 64. A fall this
    /// small with the same reset is that, not a window that started over.
    static let jitter: Double = 2

    private var series: [String: [Sample]] = [:]
    private var resets: [String: Date] = [:]
    private let lock = NSLock()

    static func key(_ provider: String, _ window: String) -> String { provider + "\u{0}" + window }

    /// Called with every refresh's readings. A window whose reset moved, or whose
    /// percentage fell by more than `jitter`, started over: its history is dropped.
    func record(_ readings: [UsageCenter.Reading], now: TimeInterval = Date().timeIntervalSince1970) {
        lock.lock(); defer { lock.unlock() }
        for r in readings {
            for w in r.windows where !w.expired() {
                let k = Self.key(r.provider, w.name)
                var s = series[k] ?? []
                if let reset = w.resetsAt, let was = resets[k], abs(reset.timeIntervalSince(was)) > 60 { s = [] }
                var used = w.usedPercent
                if let last = s.last, used < last.used {
                    if last.used - used <= Self.jitter { used = last.used } else { s = [] }
                }
                if let reset = w.resetsAt { resets[k] = reset }
                if s.last?.used != used || (s.last.map { now - $0.t > 300 } ?? true) {
                    s.append(Sample(t: now, used: used))
                }
                s.removeAll { now - $0.t > Self.keep }
                series[k] = s
            }
        }
    }

    func forecast(provider: String, window: UsageWindow,
                  now: TimeInterval = Date().timeIntervalSince1970) -> Forecast? {
        lock.lock()
        let s = series[Self.key(provider, window.name)] ?? []
        lock.unlock()
        return Self.forecast(s, used: window.usedPercent, resetsAt: window.resetsAt, now: now)
    }

    /// The fit, pure. Least squares over the samples of the last `fitWindow`; a
    /// flat or falling line, too few points, or too short a span says nothing.
    static func forecast(_ samples: [Sample], used: Double, resetsAt: Date?,
                         now: TimeInterval) -> Forecast? {
        let recent = samples.filter { now - $0.t <= fitWindow }
        guard recent.count >= minSamples, let first = recent.first, let last = recent.last,
              last.t - first.t >= minSpan, used < 100 else { return nil }
        let n = Double(recent.count)
        let mt = recent.reduce(0) { $0 + $1.t } / n
        let mu = recent.reduce(0) { $0 + $1.used } / n
        var num = 0.0, den = 0.0
        for s in recent { num += (s.t - mt) * (s.used - mu); den += (s.t - mt) * (s.t - mt) }
        guard den > 0 else { return nil }
        let slope = num / den                       // percent per second
        guard slope * 3600 >= 1 else { return nil }  // under 1 %/h is not a pace
        let eta = now + (100 - used) / slope
        // Only a window that ends before it starts over is worth a sentence; with
        // no reset known, only one that ends within the working day.
        if let resetsAt { guard eta < resetsAt.timeIntervalSince1970 else { return nil } }
        else { guard eta - now < 12 * 3600 else { return nil } }
        return Forecast(runsOutAt: Date(timeIntervalSince1970: eta), perHour: slope * 3600)
    }

    /// "out ~15:40", the island's half-line.
    static func short(_ f: Forecast, now: Date = Date()) -> String {
        "out ~" + UsageCenter.when(f.runsOutAt, now: now)
    }

    /// "At this pace: limit ~15:40 (+18 %/h)".
    static func sentence(_ f: Forecast, now: Date = Date()) -> String {
        "At this pace: limit ~\(UsageCenter.when(f.runsOutAt, now: now)) (+\(Int(f.perHour.rounded())) %/h)"
    }

    // MARK: - Against an even pace

    /// Where an even pace would have this window by now, in percent: the share of
    /// the window that has passed. Nil before 3 % of it has (a window ten minutes
    /// old says nothing about the week), and for a window with no known length.
    static func expected(_ w: UsageWindow, now: Date = Date()) -> Double? {
        guard let resets = w.resetsAt, let length = w.duration, length > 0, !w.expired(now: now) else { return nil }
        let elapsed = length - resets.timeIntervalSince(now)
        guard elapsed >= 0.03 * length, elapsed <= length else { return nil }
        return elapsed / length * 100
    }

    struct Even: Equatable {
        /// Where an even pace would be, percent.
        let expected: Double
        /// Used minus expected: positive is spending faster than the window lasts.
        let delta: Double
        /// When the window runs out at the average pace so far; nil when it lasts.
        let runsOutAt: Date?
    }

    /// The window measured against its own clock. The average so far, not the
    /// last half hour (that is `forecast`): it answers "is this week going well",
    /// where the fit answers "is this afternoon".
    static func even(_ w: UsageWindow, now: Date = Date()) -> Even? {
        guard let expected = expected(w, now: now), let resets = w.resetsAt, let length = w.duration else { return nil }
        let elapsed = expected / 100 * length
        var out: Date?
        if w.usedPercent > 0, w.usedPercent < 100 {
            let rate = w.usedPercent / elapsed                  // percent per second
            let eta = now.addingTimeInterval((100 - w.usedPercent) / rate)
            if eta < resets { out = eta }
        } else if w.usedPercent >= 100 {
            out = now
        }
        return Even(expected: expected, delta: w.usedPercent - expected, runsOutAt: out)
    }

    /// Ahead of an even pace by more than this is worth a line in the menu.
    static let aheadWorthSaying: Double = 8

    /// "12 % ahead of pace · runs out ~Thu" — only when ahead enough to matter;
    /// a window going fine says nothing.
    static func sentence(_ e: Even, now: Date = Date()) -> String? {
        guard e.delta >= aheadWorthSaying else { return nil }
        var s = "\(Int(e.delta.rounded()))% ahead of pace"
        if let out = e.runsOutAt { s += " · runs out ~\(UsageCenter.when(out, now: now))" }
        return s
    }

    /// The tooltip's longer form, for any window with a pace.
    static func describe(_ e: Even, now: Date = Date()) -> String {
        let d = Int(abs(e.delta).rounded())
        let where_ = d < 3 ? "on an even pace" : e.delta > 0 ? "\(d)% ahead of an even pace" : "\(d)% in reserve"
        let end = e.runsOutAt.map { "runs out ~\(UsageCenter.when($0, now: now))" } ?? "lasts until it resets"
        return "\(where_.prefix(1).uppercased() + where_.dropFirst()); at this rate it \(end)."
    }

    /// Less than half an hour left at this pace.
    static func urgent(_ f: Forecast, now: Date = Date()) -> Bool {
        f.runsOutAt.timeIntervalSince(now) < 30 * 60
    }
}

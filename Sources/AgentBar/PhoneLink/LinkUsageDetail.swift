import Foundation

/// How the limits went and what used them, for the usage page while it is open
/// (`wantUsage`). Two kinds of number live here and are never mixed: what a provider said
/// (`used`, `end`, the course) and what this Mac works out from its own logs (`takers`,
/// tokens, dollars). The second is an estimate, and the page says so.
struct LinkUsageDetail: Codable, Equatable {
    struct Point: Codable, Equatable { var t: Double; var used: Double }

    /// A stretch one session worked, by when it was: a session has no other name here.
    struct Sitting: Codable, Equatable, Identifiable {
        var id: String
        var agent: String
        var from: Double
        var to: Double
        var used: Double?
        var tokens: Int?
        var cost: Double?
        var unpriced: Int?
    }

    /// Who used it: a project, "others" for the small ones together, or `unseen`.
    struct Taker: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        /// Used while nothing on this Mac was seen working: the web, another computer.
        var unseen: Bool?
        /// Points of the limit. Nil where there is no limit to have points of.
        var used: Double?
        var tokens: Int?
        /// At API prices; nil when no model it used has a known one.
        var cost: Double?
        /// Its tokens that no known price covers, so not in `cost`. Nil when there are none,
        /// and from a Mac that does not say. The same wherever a cost is.
        var unpriced: Int?
        /// Its points so far at each point of the span's course.
        var course: [Double]
        var sittings: [Sitting]
    }

    struct Model: Codable, Equatable, Identifiable {
        var name: String
        var tokens: Int
        var cost: Double?
        var unpriced: Int?
        var id: String { name }
    }

    /// One limit from where it started to its reset, or, for a provider that states no
    /// limit, "today" and "week" with what the logs hold.
    struct Span: Codable, Equatable, Identifiable {
        var name: String
        var start: Double
        /// The reset. Nil when the provider names none.
        var end: Double?
        var used: Double?
        var course: [Point]
        var outlook: LinkOutlook?
        var takers: [Taker]
        var models: [Model]
        var tokens: Int?
        var cost: Double?
        var unpriced: Int?
        /// Shared out by who was working, not by tokens: the agent keeps none this Mac reads.
        var byTime: Bool?
        var id: String { name }
        var isLimit: Bool { used != nil }
    }

    struct Provider: Codable, Equatable, Identifiable {
        var name: String
        /// When the provider last said how it stands.
        var asOf: Double?
        var spans: [Span]
        var id: String { name }
    }

    /// What every agent together cost on one day.
    struct Day: Codable, Equatable, Identifiable {
        var start: Double
        var tokens: Int
        var cost: Double?
        var unpriced: Int?
        var id: Double { start }
    }

    var ts: Double
    var providers: [Provider]
    /// The last seven, today last. Empty when no log was read.
    var days: [Day]
}

/// Whether a limit lasts to its reset. Worked out here for both, so that a phone paired
/// with an older Mac says the same thing from the little it knows.
struct LinkOutlook: Codable, Equatable {
    /// When it is all used at this pace; nil when it lasts.
    var runsOutAt: Double?
    /// Used by the reset, at this pace. 100 when it runs out.
    var atReset: Double
    /// From the last three quarters of an hour, not from the average since it started.
    var recent: Bool

    static let day: Double = 86_400
    /// How far back "lately" looks, and the rise under which nothing much is going on.
    static let lately: Double = 45 * 60, still = 0.75

    /// Nil when nothing honest can be said: no reset, no known length, or just started.
    /// - recentOut: where the last readings lead, when they lead to the end (`UsagePace`).
    /// - recentRise: points used in the last three quarters of an hour, when known.
    static func make(used: Double, resetsAt: Double?, length: Double?, recentOut: Double? = nil, recentRise: Double? = nil, now: Double) -> LinkOutlook? {
        guard used.isFinite, let reset = resetsAt, reset > now else { return nil }
        if used >= 99.5 { return LinkOutlook(runsOutAt: now, atReset: 100, recent: false) }
        // An afternoon is judged by its last hour. A week is not: nobody works the nights.
        if (length ?? 0) <= day {
            if let out = recentOut, out < reset { return LinkOutlook(runsOutAt: max(now, out), atReset: 100, recent: true) }
            if let rise = recentRise, rise < still { return LinkOutlook(runsOutAt: nil, atReset: used, recent: true) }
        }
        guard let length, length > 0 else { return nil }
        let gone = length - (reset - now)
        guard gone >= 0.03 * length, gone <= length else { return nil }
        guard used > 0 else { return LinkOutlook(runsOutAt: nil, atReset: 0, recent: false) }
        let out = now + (100 - used) * gone / used
        return out < reset ? LinkOutlook(runsOutAt: out, atReset: 100, recent: false)
            : LinkOutlook(runsOutAt: nil, atReset: min(100, used * length / gone), recent: false)
    }
}

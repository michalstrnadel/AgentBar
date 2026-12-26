import Foundation

/// AgentBar Wrapped: a year with your agents, as a handful of slides.
///
/// The model, and only that — pure sums over the per-day lines in `days.jsonl`
/// (`DayLog`), held to the rules `DayWrap` keeps: a figure with nothing behind it
/// gets no slide, nothing is estimated, and **the span is said out loud**. The
/// journals behind the day lines keep thirty days, so on a Mac that started keeping
/// them in October the year begins in October, and the card says "since 14 Oct"
/// rather than letting ten weeks pass for twelve months.
struct Wrapped: Equatable {
    var year: Int
    /// 1 January, local, and the moment it was added up.
    var start: TimeInterval
    var end: TimeInterval
    /// The first day there is a line for; nil when there is none.
    var since: TimeInterval?
    /// The zone the year was added up in, so "since 14 Oct" names the same day
    /// the line is for wherever it is drawn.
    var timeZone: TimeZone = .current
    /// Days with any agent work or decision on them.
    var activeDays = 0

    var sessions = 0
    var timed = 0
    var failed = 0
    var prompts = 0
    var agentSeconds: TimeInterval = 0
    var agents: [DayWrap.AgentShare] = []
    var projects: [DayWrap.ProjectShare] = []

    var answered = 0
    var allowed = 0
    var denied = 0
    var byRules = 0
    var autoRefused = 0
    /// Seconds agents sat blocked on you, and the middle of your answer times.
    var waited: TimeInterval = 0
    var medianWait: TimeInterval?

    var handsOff: TimeInterval = 0
    var handsOffAt: TimeInterval = 0
    var handsOffAway: TimeInterval = 0
    var handsOffOf: TimeInterval = 0
    var night: TimeInterval = 0
    var nightTogether: TimeInterval = 0
    var nightPeak = 0
    var peak = 0
    var peakAt: TimeInterval = 0
    var longest: TimeInterval = 0
    var longestAgent = ""
    var bestDay: TimeInterval = 0
    var bestDaySeconds: TimeInterval = 0
    /// Agent time per calendar month, January first. A month before the record
    /// began is nil — not zero: nobody was counting.
    var months: [TimeInterval?] = Array(repeating: nil, count: 12)

    var persona = DayWrap.Persona(title: "The Builder", reason: "", symbol: "hammer.fill")
    var arena = AgentArena()
    /// As `DayWrap.spend`, since 1 January. The logs may begin later than the day lines.
    var spend: CostSummary?

    var pending = false
    var isEmpty: Bool { sessions == 0 }

    /// The record starts after the year did — a day's grace for a first line that
    /// is 1 January itself.
    var partial: Bool { (since ?? start) >= start + 86_400 }

    static func yearStart(_ now: TimeInterval, _ calendar: Calendar = .current) -> (year: Int, start: TimeInterval) {
        let d = Date(timeIntervalSince1970: now)
        let y = calendar.component(.year, from: d)
        let s = calendar.date(from: DateComponents(year: y, month: 1, day: 1)) ?? calendar.startOfDay(for: d)
        return (y, s.timeIntervalSince1970)
    }

    static func placeholder(now: TimeInterval = Date().timeIntervalSince1970, calendar: Calendar = .current) -> Wrapped {
        let (y, s) = yearStart(now, calendar)
        var w = Wrapped(year: y, start: s, end: now)
        w.timeZone = calendar.timeZone
        w.pending = true
        return w
    }

    // MARK: - Building (pure)

    static func make(days all: [DayLog.Day], now: TimeInterval = Date().timeIntervalSince1970,
                     calendar: Calendar = .current) -> Wrapped {
        let (y, s) = yearStart(now, calendar)
        var w = Wrapped(year: y, start: s, end: now)
        w.timeZone = calendar.timeZone
        let days = all.filter { $0.start >= s && $0.start <= now }.sorted { $0.start < $1.start }
        w.since = days.first?.start
        w.activeDays = days.filter { !$0.isEmpty }.count

        var byAgent: [String: DayWrap.AgentShare] = [:]
        var byProject: [String: DayWrap.ProjectShare] = [:]
        var waits: [Int] = []
        if let first = w.since {
            let m0 = calendar.component(.month, from: Date(timeIntervalSince1970: first)) - 1
            let mNow = calendar.component(.month, from: Date(timeIntervalSince1970: now)) - 1
            for m in m0...max(m0, mNow) where m < 12 { w.months[m] = 0 }
        }
        for d in days {
            let m = calendar.component(.month, from: Date(timeIntervalSince1970: d.start)) - 1
            if (0..<12).contains(m) { w.months[m] = (w.months[m] ?? 0) + d.agentSeconds }
            w.sessions += d.sessions
            w.timed += d.timed
            w.failed += d.failed
            w.prompts += d.prompts
            w.agentSeconds += d.agentSeconds
            w.answered += d.answered
            w.allowed += d.allowed
            w.denied += d.denied
            w.byRules += d.byRules
            w.autoRefused += d.autoRefused
            w.waited += d.waited
            waits += d.waits
            w.handsOffAway += d.handsOffAway
            w.handsOffOf += d.handsOffOf
            if d.handsOff > w.handsOff { w.handsOff = d.handsOff; w.handsOffAt = d.handsOffAt }
            w.night += d.night
            w.nightTogether += d.nightTogether
            w.nightPeak = max(w.nightPeak, d.nightPeak)
            if d.peak > w.peak { w.peak = d.peak; w.peakAt = d.peakAt }
            if d.longest > w.longest { w.longest = d.longest; w.longestAgent = d.longestAgent }
            if d.agentSeconds > w.bestDaySeconds { w.bestDaySeconds = d.agentSeconds; w.bestDay = d.start }
            for (id, a) in d.agents {
                var share = byAgent[id] ?? DayWrap.AgentShare(id: id, name: Agent.byID(id, name: a.name).name,
                                                              seconds: 0, sessions: 0)
                share.seconds += a.seconds
                share.sessions += a.sessions
                byAgent[id] = share
            }
            for (name, secs) in d.projects {
                var p = byProject[name] ?? DayWrap.ProjectShare(name: name, seconds: 0, sessions: 0)
                p.seconds += secs
                p.sessions += 1   // days it was worked on: a session per day is all a day line keeps
                byProject[name] = p
            }
        }
        let sorted = waits.sorted()
        if !sorted.isEmpty { w.medianWait = TimeInterval(sorted[sorted.count / 2]) }
        w.agents = byAgent.values.sorted {
            $0.seconds != $1.seconds ? $0.seconds > $1.seconds
                : $0.sessions != $1.sessions ? $0.sessions > $1.sessions : $0.id < $1.id
        }
        w.projects = Array(byProject.values.sorted {
            $0.seconds != $1.seconds ? $0.seconds > $1.seconds
                : $0.sessions != $1.sessions ? $0.sessions > $1.sessions : $0.name < $1.name
        }.prefix(5))
        w.arena = AgentArena.make(days: days)
        w.persona = persona(for: w, calendar: calendar)
        return w
    }

    /// Who you were this year — by `DayWrap`'s own table, read with the year's sums,
    /// so a persona means the same thing on every card.
    static func persona(for y: Wrapped, calendar: Calendar = .current) -> DayWrap.Persona {
        var d = DayWrap(range: .month, start: y.start, end: y.end)
        d.sessions = y.sessions
        d.timed = y.timed
        d.agentSeconds = y.agentSeconds
        d.peak = y.peak
        d.peakAt = y.peakAt
        d.nightSeconds = y.night
        d.nightTogether = y.nightTogether
        d.nightPeak = y.nightPeak
        if y.longest > 0 {
            d.longest = DayWrap.Longest(agent: y.longestAgent, project: "", task: "", seconds: y.longest)
        }
        d.waits.answered = y.answered
        d.waits.byRules = y.byRules
        d.waits.median = y.medianWait
        d.handsOffSeconds = y.handsOffAway
        d.handsOffOf = y.handsOffOf
        d.agents = y.agents
        var p = DayWrap.persona(for: d, calendar: calendar, phrase: "this year")
        if p.title == "The Orchestrator" {
            p = DayWrap.Persona(title: p.title,
                                reason: "\(y.peak) agents working at once at \(DayWrap.clock(y.peakAt, calendar)) "
                                    + "on \(WrapRenderer.dayName(y.peakAt)).",
                                symbol: p.symbol)
        }
        return p
    }

    /// This Mac's year: the day lines brought up to date, then added up. Writes
    /// `days.jsonl` and reads transcripts — off the main queue.
    /// `buckets` as in `DayWrap.load`.
    static func load(buckets: [CostLedger.Key: CostLedger.Bucket], now: TimeInterval = Date().timeIntervalSince1970, calendar: Calendar = .current) -> Wrapped {
        var w = make(days: DayLog.refresh(now: now, calendar: calendar), now: now, calendar: calendar)
        if !buckets.isEmpty { w.spend = CostSummary.year(buckets, now: Date(timeIntervalSince1970: now), calendar: calendar) }
        return w
    }

    // MARK: - Sharing

    /// Without the project names, which a stranger should not read. Agents and
    /// numbers stay — they are the point of sharing it.
    func shareSafe() -> Wrapped {
        var w = self
        let letters = ["A", "B", "C", "D", "E"]
        w.projects = projects.enumerated().map { i, p in
            DayWrap.ProjectShare(name: "Project \(letters[min(i, letters.count - 1)])",
                                 seconds: p.seconds, sessions: p.sessions)
        }
        w.spend = nil
        return w
    }

    /// The year as it leaves the Mac: names and money only where the person said so.
    func leaving(names: Bool, spend money: Bool) -> Wrapped {
        var w = names ? self : shareSafe()
        w.spend = money ? spend : nil
        return w
    }

    // MARK: - Words

    /// "2026" or "2026 · since 14 Oct" — what the card's header says about its span.
    var spanLine: String {
        guard partial, let since else { return "\(year)" }
        return "\(year) · since \(Self.shortDate(since, in: timeZone))"
    }

    static func shortDate(_ t: TimeInterval, in zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.timeZone = zone
        f.dateFormat = "d MMM"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    /// "1,284h" for a year's worth, "5h 42m" below a hundred hours.
    static func hours(_ s: TimeInterval) -> String {
        s >= 100 * 3_600 ? WrapStyle.grouped(Int((s / 3_600).rounded())) + "h" : HistoryDigest.duration(s)
    }
}

// MARK: - Arena over a recap's range

extension AgentArena {
    /// This Mac's arena over the span a recap covers, from the journals directly —
    /// for a day, a week or a month, all still inside their thirty days. Reads
    /// transcripts: off the main queue.
    static func load(_ range: DayWrap.Range, now: TimeInterval = Date().timeIntervalSince1970,
                     calendar: Calendar = .current) -> AgentArena {
        let (start, end) = DayWrap.span(range, now: now, calendar: calendar)
        let history = HistoryStore.read().filter { $0.endedAt >= start && $0.endedAt <= end }
        var work: [String: WorkSpans.Read] = [:]
        for r in history { if let w = DayLog.transcript(r) { work[r.sessionId] = w } }
        return make(days: DayLog.days(from: start, to: end, history: history, ledger: DecisionLedger.read(),
                                      work: work, calendar: calendar))
    }
}

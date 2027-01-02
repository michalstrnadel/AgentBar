import Foundation

/// AgentBar Wrapped: a year with your agents, as a handful of slides.
///
/// The model, and only that — pure sums over the per-day lines in `days.jsonl`
/// (`DayLog`), held to the rules `DayWrap` keeps: a figure with nothing behind it
/// gets no slide, nothing is estimated, and **the span is said out loud**. Days from
/// before AgentBar was there have their prompts and only some of their hours (`PastWork`), so
/// on a Mac that began in October the card says "since 14 Oct" rather than letting
/// ten weeks pass for twelve months.
struct Wrapped: Equatable {
    /// What is added up: one calendar year, or everything there is a record of.
    enum Span: Equatable { case year(Int), all }

    /// Of `Span.all` the year it ends in.
    var year: Int
    /// 1 January, local, and the moment it was added up: for a year that is over, its last second.
    var start: TimeInterval
    var end: TimeInterval
    /// The first day there is a line for; nil when there is none.
    var since: TimeInterval?
    /// Until when the hours are only what old logs still knew: the first day AgentBar counted
    /// itself, or the end where it counted none of it. Nil where it counted all.
    var partlyUntil: TimeInterval?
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
    /// Agent time per calendar month from the one `start` is in, so January first for a year,
    /// which always has twelve. A month before the record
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

    /// None of it was counted by AgentBar itself.
    var allFromLogs: Bool { (partlyUntil ?? -.infinity) >= end }
    /// Where the hours begin to be whole, when that is later than the year does.
    var countedSince: TimeInterval? { allFromLogs ? nil : partlyUntil ?? (partial ? since : nil) }

    static func yearStart(_ now: TimeInterval, _ calendar: Calendar = .current) -> (year: Int, start: TimeInterval) {
        let d = Date(timeIntervalSince1970: now)
        let y = calendar.component(.year, from: d)
        let s = calendar.date(from: DateComponents(year: y, month: 1, day: 1)) ?? calendar.startOfDay(for: d)
        return (y, s.timeIntervalSince1970)
    }

    /// Where a year begins and ends. One that is still going on ends now.
    static func bounds(_ year: Int, now: TimeInterval, calendar: Calendar = .current) -> (start: TimeInterval, end: TimeInterval) {
        func first(_ y: Int) -> TimeInterval { (calendar.date(from: DateComponents(year: y, month: 1, day: 1)) ?? Date(timeIntervalSince1970: now)).timeIntervalSince1970 }
        return (first(year), min(now, first(year + 1) - 1))
    }

    static func placeholder(year: Int? = nil, now: TimeInterval = Date().timeIntervalSince1970, calendar: Calendar = .current) -> Wrapped {
        let y = year ?? yearStart(now, calendar).year, (s, e) = bounds(y, now: now, calendar: calendar)
        var w = Wrapped(year: y, start: s, end: e)
        w.timeZone = calendar.timeZone
        w.pending = true
        return w
    }

    // MARK: - Building (pure)

    /// `span` nil is this year. `since`: where `Span.all` begins when something other than
    /// the day lines, such as the spending, goes back further.
    static func make(days all: [DayLog.Day], span: Span? = nil, since: TimeInterval? = nil,
                     now: TimeInterval = Date().timeIntervalSince1970, calendar: Calendar = .current) -> Wrapped {
        let thisYear = yearStart(now, calendar).year
        var w: Wrapped
        switch span ?? .year(thisYear) {
        case .year(let y):
            let (s, e) = bounds(y, now: now, calendar: calendar)
            w = Wrapped(year: y, start: s, end: e)
        case .all:
            let first = [all.filter { !$0.isEmpty }.map(\.start).min(), since].compactMap { $0 }.min() ?? now
            w = Wrapped(year: thisYear, start: min(first, now), end: now)
        }
        w.timeZone = calendar.timeZone
        let end = w.end
        let days = all.filter { $0.start >= w.start && $0.start <= end }.sorted { $0.start < $1.start }
        func months(from a: TimeInterval, to b: TimeInterval) -> Int {
            let x = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: a)), y = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: b))
            return ((y.year ?? 0) - (x.year ?? 0)) * 12 + (y.month ?? 0) - (x.month ?? 0)
        }
        if span == .all { w.months = Array(repeating: nil, count: months(from: w.start, to: end) + 1) }
        w.since = days.first?.start
        w.activeDays = days.filter { !$0.isEmpty }.count
        if days.contains(where: \.fromLogs) { w.partlyUntil = days.first { !$0.fromLogs }?.start ?? end }

        var byAgent: [String: DayWrap.AgentShare] = [:]
        var byProject: [String: DayWrap.ProjectShare] = [:]
        var waits: [Int] = []
        if let first = w.since {
            let m0 = months(from: w.start, to: first)
            for m in m0...max(m0, months(from: w.start, to: end)) where w.months.indices.contains(m) { w.months[m] = 0 }
        }
        for d in days {
            let m = months(from: w.start, to: d.start)
            if w.months.indices.contains(m) { w.months[m] = (w.months[m] ?? 0) + d.agentSeconds }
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
        w.arena = AgentArena.make(days: days.filter { !$0.fromLogs })
        w.persona = persona(for: w, calendar: calendar, phrase: span == .all ? "so far" : "in \(w.year)")
        return w
    }

    /// Who you were that year — by `DayWrap`'s own table, read with the year's sums,
    /// so a persona means the same thing on every card.
    static func persona(for y: Wrapped, calendar: Calendar = .current, phrase: String? = nil) -> DayWrap.Persona {
        var d = DayWrap(range: .month, start: y.start, end: y.end)
        d.sessions = y.sessions
        // A few minutes an old log held are not what a year came to.
        d.timed = y.allFromLogs && y.agentSeconds < Double(y.sessions) * 60 ? 0 : y.timed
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
        var p = DayWrap.persona(for: d, calendar: calendar, phrase: phrase ?? "in \(y.year)")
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
    static func load(_ span: Span? = nil, buckets: [CostLedger.Key: CostLedger.Bucket], now: TimeInterval = Date().timeIntervalSince1970, calendar: Calendar = .current) -> Wrapped {
        // Brought up to date as of now, whichever year is asked for.
        add(span, days: DayLog.refresh(now: now, calendar: calendar), buckets: buckets, now: now, calendar: calendar)
    }

    /// The day lines and the spending over one span. Pure.
    static func add(_ span: Span?, days: [DayLog.Day], buckets: [CostLedger.Key: CostLedger.Bucket], now: TimeInterval, calendar: Calendar = .current) -> Wrapped {
        let first = span == .all ? buckets.filter { $0.value.weight.total > 0 }.map(\.key.day).min().flatMap(CostLedger.day)?.timeIntervalSince1970 : nil
        var w = make(days: days, span: span, since: first, now: now, calendar: calendar)
        if !buckets.isEmpty { w.spend = .make(buckets, from: Date(timeIntervalSince1970: w.start), to: Date(timeIntervalSince1970: w.end), calendar: calendar) }
        return w
    }

    /// The years there is anything to tell of, newest first; this one always. Shown the other
    /// way round, as years go; phones know this one as the first.
    static func years(days: [DayLog.Day], buckets: [CostLedger.Key: CostLedger.Bucket], now: TimeInterval = Date().timeIntervalSince1970, calendar: Calendar = .current) -> [Int] {
        let this = yearStart(now, calendar).year
        let told = days.filter { !$0.isEmpty }.map(\.day) + buckets.filter { $0.value.weight.total > 0 }.map(\.key.day)
        return Set(told.compactMap { Int($0.prefix(4)) }.filter { $0 > 2000 && $0 < this } + [this]).sorted(by: >)
    }

    private static var known: (key: String, years: [Int])?
    /// The same for this Mac. Asked with every snapshot, so the file is read again only once
    /// it or the year has changed. Main queue.
    static func years(buckets: [CostLedger.Key: CostLedger.Bucket], now: Date = Date()) -> [Int] {
        let at = (try? FileManager.default.attributesOfItem(atPath: DayLog.fileURL.path))?[.modificationDate] as? Date
        let key = "\(at?.timeIntervalSince1970 ?? 0) \(buckets.count) \(yearStart(now.timeIntervalSince1970).year)"
        if let known, known.key == key { return known.years }
        let y = years(days: DayLog.read(), buckets: buckets, now: now.timeIntervalSince1970)
        known = (key, y)
        return y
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
        if allFromLogs { return "\(year) · from old logs" }
        return countedSince.map { "\(year) · since \(Self.shortDate($0, in: timeZone))" } ?? "\(year)"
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
    /// for a day, a week or a month, all still inside the journals' thirty days. Reads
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

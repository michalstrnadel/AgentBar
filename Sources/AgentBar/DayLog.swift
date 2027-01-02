import Foundation

/// One line per day, kept for as long as a year-in-review needs: `days.jsonl`.
///
/// `history.jsonl` and `decisions.jsonl` hold thirty days and move the rest to the archive
/// (`Archive`): they are read whole each time, and carry prompts and command lines. A year
/// needs something else: the totals of each day, and nothing
/// a stranger should not read. So the app writes one aggregate line per local day,
/// once that day is over, from the same history and ledger Your Day reads:
///
/// - **What goes in**: counts and seconds per agent, the length of each turn, how
///   many of them waited on you, errors, cost where it was measured; seconds per
///   project *name*; your decisions as counts and how long each one kept an agent
///   waiting. No prompt, label, command, path, session id or model.
/// - **What it is**: a cache of numbers that were already on disk. Losing the file
///   loses the past, not anything that can be recomputed; it is back-filled from
///   whatever the thirty-day journals still hold, and every day it covers is a day
///   those journals covered whole.
///
/// A day is written while it is going on too (it changes as sessions end), and is
/// left alone once it is more than a day old: by then nothing can end in it any more.
/// Only the macOS app writes it, by an atomic replace (`docs/protocol.md`).
enum DayLog {
    static let fileURL = AgentBarHome.url("days.jsonl")

    /// A hundred years: every year stays there to look back on, at some 300 KB each. Only a
    /// bound for a file that went wrong.
    static let maxDays = 36_600
    /// 2 since a session's work counts on every day it worked. A line of version 1 has only
    /// the sessions that ended that day, and is worked out again while the journals reach it.
    static let version = 2
    /// A working stretch shorter than this is a state flickering, not a turn.
    static let minTurn: TimeInterval = 5
    /// The most turn lengths or answer waits one line keeps per list: a bound on a
    /// line's size for a day that went very wrong. A median over 400 is the median.
    static let maxListed = 400
    /// A request asked within this long after a stretch ended was that turn stopping
    /// to wait for you.
    static let askedAfter: TimeInterval = 60

    /// One agent's day.
    struct AgentDay: Equatable {
        /// What a generic agent called itself (`HistoryStore.Record.agentName`).
        var name = ""
        var sessions = 0
        /// Working seconds, from the stretches (`WorkSpans`), clipped to the day.
        var seconds: TimeInterval = 0
        /// Each turn's length in whole seconds: a working stretch of `minTurn` or more.
        var turns: [Int] = []
        /// Turns during which, or right after which, a request of theirs waited on you.
        var waitedTurns = 0
        /// Sessions that ended in `error` — the agent's own report, never a decayed row.
        var errors = 0
        /// What the sessions that ended today had cost, where a number was kept
        /// (`costUsd`), and the working seconds of exactly those sessions.
        var cost: Double = 0
        var costSessions = 0
        var costSeconds: TimeInterval = 0
    }

    struct Day: Equatable {
        /// "2026-12-01", local.
        var day: String
        /// Local midnight that began it.
        var start: TimeInterval
        var version = DayLog.version
        /// Put together afterwards from what the agents themselves kept (`PastWork`). Its
        /// prompts are all there; its hours are only those some agent still had a record of.
        var fromLogs = false
        /// Those that ended this day, so a session that worked for a week is one, not seven.
        /// What was worked is counted on the day it was, whenever the session ended.
        var sessions = 0
        var timed = 0
        var failed = 0
        var prompts = 0
        var comebacks = 0
        var agentSeconds: TimeInterval = 0
        var busySeconds: TimeInterval = 0
        var agents: [String: AgentDay] = [:]
        /// Working seconds by project name; a project whose sessions had no stretches is 0.
        var projects: [String: TimeInterval] = [:]
        /// Your own answers, and what your rules and auto mode decided.
        var answered = 0
        var allowed = 0
        var denied = 0
        var byRules = 0
        var autoRefused = 0
        /// Seconds agents sat blocked on your answers, in all and one by one.
        var waited: TimeInterval = 0
        var waits: [Int] = []
        var night: TimeInterval = 0
        var nightTogether: TimeInterval = 0
        var nightPeak = 0
        var peak = 0
        var peakAt: TimeInterval = 0
        /// The day's longest stretch with nothing from you, and when it began; the
        /// work done more than ten minutes after you last touched anything, and the
        /// busy time that is measured against (`DayWrap.handsOff`).
        var handsOff: TimeInterval = 0
        var handsOffAt: TimeInterval = 0
        var handsOffAway: TimeInterval = 0
        var handsOffOf: TimeInterval = 0
        /// The longest single working stretch, and whose.
        var longest: TimeInterval = 0
        var longestAgent = ""

        var isEmpty: Bool { sessions == 0 && prompts == 0 && agentSeconds == 0 && answered == 0 && byRules == 0 && autoRefused == 0 }
    }

    // MARK: - Computing a day (pure)

    /// The day that began at `dayStart` and ends at `dayEnd`, from the journals as
    /// Your Day reads them: the sessions that ended in it, the stretches worked in it
    /// also by sessions that ended later, and the decisions made in it.
    static func compute(dayStart: TimeInterval, dayEnd: TimeInterval,
                        history: [HistoryStore.Record], ledger: [DecisionLedger.Record],
                        work: [String: WorkSpans.Read] = [:], calendar: Calendar = .current) -> Day {
        func worked(_ r: HistoryStore.Record) -> [WorkSpans.Span] {
            WorkSpans.clipped(work[r.sessionId]?.spans ?? r.spans ?? [], from: dayStart, to: dayEnd)
        }
        let ended = history.filter { $0.endedAt >= dayStart && $0.endedAt <= dayEnd }
        // Went on after this day. Here it is only the work: how it ended, what it cost and
        // what it changed belong to the day it ends.
        let wentOn = history.filter { $0.endedAt > dayEnd && !worked($0).isEmpty }.map { r in
            var r = r
            r.endedAt = dayEnd; r.state = "done"; r.decayed = false
            r.weight = nil; r.change = nil; r.costUsd = nil; r.comebacks = nil
            return r
        }
        // Your Day's own sums, for a day that ends at `dayEnd`: one source of truth
        // for the night shift, the hands-off stretch and the peak.
        let w = DayWrap.make(.today, history: ended + wentOn, ledger: ledger, work: work,
                             now: dayEnd, calendar: calendar)
        var d = Day(day: key(dayStart, calendar), start: dayStart)
        d.sessions = w.sessions - wentOn.count
        d.timed = w.timed - Set(wentOn.map(\.sessionId)).count
        d.failed = w.failed
        d.prompts = w.prompts
        d.comebacks = w.comebacks
        d.agentSeconds = w.agentSeconds
        d.busySeconds = w.busySeconds
        d.answered = w.waits.answered
        d.allowed = w.receipt.approvals
        d.denied = w.receipt.denials
        d.byRules = w.waits.byRules
        d.autoRefused = w.waits.autoRefused.count
        d.waited = w.waits.waited
        d.night = w.nightSeconds
        d.nightTogether = w.nightTogether
        d.nightPeak = w.nightPeak
        d.peak = w.peak
        d.peakAt = w.peakAt
        d.handsOff = w.handsOffLongest
        d.handsOffAt = w.handsOffAt
        d.handsOffAway = w.handsOffSeconds
        d.handsOffOf = w.handsOffOf
        if let l = w.longest { d.longest = l.seconds; d.longestAgent = l.agent }

        let start = w.start, end = w.end
        let decisions = ledger.filter { $0.ts >= start && $0.ts <= end }
        d.waits = Array(decisions.filter(\.isPersonal).map { Int($0.waited.rounded()) }.filter { $0 > 0 }
            .prefix(maxListed))
        // When each of your answers was asked for, by session: what tells a turn that
        // stopped to wait on you from one that simply finished.
        var asked: [String: [TimeInterval]] = [:]
        for r in ledger where r.isPersonal && !r.sessionId.isEmpty {
            asked[r.sessionId, default: []].append(r.ts - max(0, r.waited))
        }

        for (i, r) in (ended + wentOn).enumerated() {
            var a = d.agents[r.agent] ?? AgentDay(name: r.agentName)
            if i < ended.count { a.sessions += 1 }
            if r.state == "error", !r.decayed { a.errors += 1 }
            let spans = worked(r)
            let seconds = spans.reduce(0) { $0 + $1.seconds }
            a.seconds += seconds
            let questions = asked[r.sessionId] ?? []
            for s in spans where s.seconds >= minTurn {
                if a.turns.count < maxListed { a.turns.append(Int(s.seconds.rounded())) }
                if questions.contains(where: { $0 >= s.start - 5 && $0 <= s.end + askedAfter }) {
                    a.waitedTurns += 1
                }
            }
            if let c = r.costUsd {
                a.cost += c
                a.costSessions += 1
                a.costSeconds += seconds
            }
            d.agents[r.agent] = a
            let name = r.project.isEmpty ? (r.cwd as NSString).lastPathComponent : r.project
            if !name.isEmpty { d.projects[name, default: 0] += seconds }
        }
        return d
    }

    /// Every local day from the one holding `from` to the one holding `to`, each
    /// computed whole (the last one up to `to`).
    static func days(from: TimeInterval, to: TimeInterval, history: [HistoryStore.Record],
                     ledger: [DecisionLedger.Record], work: [String: WorkSpans.Read] = [:],
                     calendar: Calendar = .current) -> [Day] {
        var out: [Day] = []
        var day = calendar.startOfDay(for: Date(timeIntervalSince1970: from))
        let last = Date(timeIntervalSince1970: to)
        while day <= last {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            let end = min(next.timeIntervalSince1970 - 0.001, to)
            out.append(compute(dayStart: day.timeIntervalSince1970, dayEnd: end, history: history,
                               ledger: ledger, work: work, calendar: calendar))
            day = next
        }
        return out
    }

    /// "2026-12-01" for the local day holding `t`.
    static func key(_ t: TimeInterval, _ calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: t))
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: - Keeping the file

    /// The days to (re)compute now, and the ones to leave as they are: a day already
    /// in the file is left alone once it is two days old; a missing one is filled in
    /// as long as the journals cover it whole — from the first midnight after their
    /// thirty days began. From `since` on every day is due: a session that ended just now
    /// may have worked on days that were written without it. Returns local midnights,
    /// oldest first.
    static func due(existing: Set<String>, since: TimeInterval? = nil, now: TimeInterval,
                    calendar: Calendar = .current, keep: TimeInterval = HistoryStore.maxAge) -> [TimeInterval] {
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: now))
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return [] }
        let oldest = calendar.startOfDay(for: Date(timeIntervalSince1970: now - keep))
        guard var day = calendar.date(byAdding: .day, value: 1, to: oldest) else { return [] }
        var out: [TimeInterval] = []
        let from = since.map { min(yesterday, calendar.startOfDay(for: Date(timeIntervalSince1970: $0))) } ?? yesterday
        while day <= today {
            if day >= from || !existing.contains(key(day.timeIntervalSince1970, calendar)) {
                out.append(day.timeIntervalSince1970)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    /// The file's days merged with freshly computed ones: a computed day replaces
    /// the line it shares a date with; an empty computed day adds nothing. A line with
    /// more work in it stays: it was written while a transcript was there that is gone now.
    /// Oldest first, at most `maxDays`.
    static func merged(_ existing: [Day], _ fresh: [Day]) -> [Day] {
        var byDay = Dictionary(existing.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        for d in fresh {
            // A line keeps whole seconds, so a second less is the same.
            if var old = byDay[d.day], old.start == d.start.rounded(.down), old.agentSeconds > d.agentSeconds + 1 {
                old.version = version   // Looked at; not again.
                byDay[d.day] = old
            } else if !d.isEmpty { byDay[d.day] = d }
        }
        return Array(byDay.values.sorted { $0.day < $1.day }.suffix(maxDays))
    }

    /// Every line that parses, one per date (the last line for a date wins), oldest first.
    static func read(url: URL = DayLog.fileURL) -> [Day] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var byDay: [String: Day] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let d = Day(jsonLine: String(line)) else { continue }
            byDay[d.day] = d
        }
        return byDay.values.sorted { $0.day < $1.day }
    }

    static func write(_ days: [Day], url: URL = DayLog.fileURL) {
        let body = days.compactMap { d -> String? in
            guard let data = try? JSONSerialization.data(withJSONObject: d.json, options: [.sortedKeys]) else { return nil }
            return String(data: data, encoding: .utf8)
        }.joined(separator: "\n")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (body.isEmpty ? "" : body + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static let lock = NSLock()

    /// Adds days put together from old logs. One AgentBar counted itself is never touched;
    /// one from logs gives way only to a fuller one. Returns what is in the file then.
    @discardableResult
    static func add(past: [Day], url: URL = DayLog.fileURL) -> [Day] {
        lock.lock(); defer { lock.unlock() }
        let old = read(url: url)
        var byDay = Dictionary(old.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        for d in past where !d.isEmpty {
            guard let o = byDay[d.day] else { byDay[d.day] = d; continue }
            guard o.fromLogs else { continue }
            // A transcript may be gone by now, and a list of prompts longer.
            var x = o.agentSeconds + 1 >= d.agentSeconds ? o : d
            x.prompts = max(o.prompts, d.prompts); x.sessions = max(o.sessions, d.sessions)
            byDay[d.day] = x
        }
        let all = byDay.values.sorted { $0.day < $1.day }
        if all != old { write(all, url: url) }
        return all
    }

    /// Brings the file up to date from this Mac's journals and returns every day in
    /// it. Reads the transcripts of the sessions behind the days it computes — off
    /// the main queue. `transcripts` is injectable so tests read no home directory.
    @discardableResult
    static func refresh(url: URL = DayLog.fileURL, now: TimeInterval = Date().timeIntervalSince1970,
                        calendar: Calendar = .current,
                        history: [HistoryStore.Record]? = nil, ledger: [DecisionLedger.Record]? = nil,
                        transcripts: (HistoryStore.Record) -> WorkSpans.Read? = DayLog.transcript) -> [Day] {
        lock.lock()
        defer { lock.unlock() }
        let existing = read(url: url)
        let history = history ?? HistoryStore.read()
        // Each transcript once, however many days it covers.
        var work: [String: WorkSpans.Read] = [:], looked = Set<String>()
        func look(from start: TimeInterval) {
            for r in history where r.endedAt >= start && r.endedAt <= now && looked.insert(r.sessionId).inserted {
                if let w = transcripts(r) { work[r.sessionId] = w }
            }
        }
        // How far back the sessions heard from since yesterday reach.
        let known = Set(existing.filter { $0.version >= version }.map(\.day))
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: now))
        let yesterday = (calendar.date(byAdding: .day, value: -1, to: today) ?? today).timeIntervalSince1970
        look(from: yesterday)
        let since = history.filter { $0.endedAt >= yesterday && $0.endedAt <= now }
            .compactMap { (work[$0.sessionId]?.spans ?? $0.spans)?.map(\.start).min() }.min()
        let due = due(existing: known, since: since, now: now, calendar: calendar)
        guard let first = due.first else { return existing }
        look(from: first)
        let ledger = ledger ?? DecisionLedger.read()
        var fresh: [Day] = []
        for start in due {
            let next = calendar.date(byAdding: .day, value: 1, to: Date(timeIntervalSince1970: start))?
                .timeIntervalSince1970 ?? start + 86_400
            let end = min(next - 0.001, now)
            fresh.append(compute(dayStart: start, dayEnd: end, history: history.filter { $0.endedAt <= now }, ledger: ledger,
                                 work: work, calendar: calendar))
        }
        let all = merged(existing, fresh)
        if all != existing { write(all, url: url) }
        return all
    }

    /// A Claude session's stretches from its transcript, the way Your Day reads them.
    static func transcript(_ r: HistoryStore.Record) -> WorkSpans.Read? {
        r.agent == "claude" ? WorkSpans.claude(sessionId: r.sessionId, cwd: r.cwd) : nil
    }
}

// MARK: - JSON

extension DayLog.AgentDay {
    var json: [String: Any] {
        var o: [String: Any] = ["sessions": sessions, "seconds": Int(seconds.rounded()), "turns": turns,
                                "waitedTurns": waitedTurns, "errors": errors]
        if !name.isEmpty { o["name"] = name }
        // Absent rather than zero: nobody measured it.
        if costSessions > 0 {
            o["cost"] = (cost * 10_000).rounded() / 10_000
            o["costSessions"] = costSessions
            o["costSeconds"] = Int(costSeconds.rounded())
        }
        return o
    }

    init(json o: [String: Any]) {
        func int(_ k: String) -> Int { max(0, (o[k] as? NSNumber)?.intValue ?? 0) }
        name = Session.displayName(o["name"])
        sessions = int("sessions")
        seconds = TimeInterval(int("seconds"))
        turns = ((o["turns"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }.filter { $0 > 0 }
            .prefix(DayLog.maxListed).map { $0 }
        waitedTurns = min(int("waitedTurns"), turns.count)
        errors = int("errors")
        if let c = (o["cost"] as? NSNumber)?.doubleValue, c.isFinite, c >= 0, c < 1e6 {
            cost = c
            costSessions = int("costSessions")
            costSeconds = TimeInterval(int("costSeconds"))
        }
    }
}

extension DayLog.Day {
    var json: [String: Any] {
        var o: [String: Any] = [
            "v": version, "day": day, "start": Int(start),
            "sessions": sessions, "timed": timed, "failed": failed, "prompts": prompts, "comebacks": comebacks,
            "agentSeconds": Int(agentSeconds.rounded()), "busySeconds": Int(busySeconds.rounded()),
            "agents": agents.mapValues(\.json), "projects": projects.mapValues { Int($0.rounded()) },
            "answered": answered, "allowed": allowed, "denied": denied, "byRules": byRules,
            "autoRefused": autoRefused, "waited": Int(waited.rounded()), "waits": waits,
            "night": Int(night.rounded()), "nightTogether": Int(nightTogether.rounded()), "nightPeak": nightPeak,
            "peak": peak, "peakAt": Int(peakAt),
            "handsOff": Int(handsOff.rounded()), "handsOffAt": Int(handsOffAt),
            "handsOffAway": Int(handsOffAway.rounded()), "handsOffOf": Int(handsOffOf.rounded()),
            "longest": Int(longest.rounded()),
        ]
        if !longestAgent.isEmpty { o["longestAgent"] = longestAgent }
        if fromLogs { o["from"] = "logs" }
        return o
    }

    init?(jsonLine: String) {
        guard let data = jsonLine.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let day = o["day"] as? String, day.count == 10,
              let start = (o["start"] as? NSNumber)?.doubleValue
        else { return nil }
        func int(_ k: String) -> Int { max(0, (o[k] as? NSNumber)?.intValue ?? 0) }
        func secs(_ k: String) -> TimeInterval { TimeInterval(int(k)) }
        self.init(day: day, start: start)
        version = max(1, int("v"))
        fromLogs = o["from"] as? String == "logs"
        sessions = int("sessions"); timed = int("timed"); failed = int("failed")
        prompts = int("prompts"); comebacks = int("comebacks")
        agentSeconds = secs("agentSeconds"); busySeconds = secs("busySeconds")
        for (id, any) in (o["agents"] as? [String: Any]) ?? [:] {
            guard let a = any as? [String: Any], !id.isEmpty else { continue }
            agents[id] = DayLog.AgentDay(json: a)
        }
        for (name, any) in (o["projects"] as? [String: Any]) ?? [:] where !name.isEmpty {
            projects[name] = max(0, (any as? NSNumber)?.doubleValue ?? 0)
        }
        answered = int("answered"); allowed = int("allowed"); denied = int("denied")
        byRules = int("byRules"); autoRefused = int("autoRefused")
        waited = secs("waited")
        waits = ((o["waits"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }.filter { $0 > 0 }
        night = secs("night"); nightTogether = secs("nightTogether"); nightPeak = int("nightPeak")
        peak = int("peak"); peakAt = secs("peakAt")
        handsOff = secs("handsOff"); handsOffAt = secs("handsOffAt")
        handsOffAway = secs("handsOffAway"); handsOffOf = secs("handsOffOf")
        longest = secs("longest"); longestAgent = o["longestAgent"] as? String ?? ""
    }
}

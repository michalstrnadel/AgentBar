import Foundation

/// A made-up day, for pictures of the recap: the README, the promo film, and the
/// offscreen render that checks the card. Never shown in the app — a recap of
/// somebody else's day is exactly the invented number `DayWrap` refuses to show.
enum WrapDemo {
    static func wrap(_ range: DayWrap.Range, now: TimeInterval = Date().timeIntervalSince1970,
                     calendar: Calendar = .current) -> DayWrap {
        let midnight = calendar.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
        let end = midnight + 22.5 * 3600
        func at(_ h: Double, day: Int = 0) -> TimeInterval { midnight + Double(day) * 86_400 + h * 3600 }
        var records: [HistoryStore.Record] = []
        func add(_ agent: String, _ project: String, _ from: Double, _ to: Double, day: Int = 0,
                 prompt: String = "", change: (Int, Int, Int)? = nil, state: String = "done",
                 cost: Double? = nil) {
            var c = ""
            if let change { c = #","change":{"files":\#(change.0),"added":\#(change.1),"removed":\#(change.2)}"# }
            let line = #"{"agent":"\#(agent)","sessionId":"demo-\#(records.count)","project":"\#(project)","cwd":"/demo/\#(project)","prompt":"\#(prompt)","startedAt":\#(Int(at(from, day: day))),"endedAt":\#(Int(at(to, day: day))),"state":"\#(state)"\#(c)}"#
            guard var r = HistoryStore.Record(jsonLine: line) else { return }
            // Working in stretches, the way a real session does: three runs with
            // pauses for reading in between, about four fifths of the span.
            let a = at(from, day: day), b = at(to, day: day), len = b - a
            r.spans = [(0.0, 0.3), (0.36, 0.62), (0.7, 0.96)].map {
                WorkSpans.Span(start: a + len * $0.0, end: a + len * $0.1)
            }
            r.costUsd = cost
            records.append(r)
        }
        add("claude", "AgentBar", 8.2, 10.9, prompt: "Build the Your Day recap, Wrapped style", change: (14, 1_240, 310),
            cost: 6.42)
        add("codex", "landing-site", 9.1, 9.9, change: (6, 380, 122))
        add("copilot", "landing-site", 9.4, 10.1, change: (3, 96, 40))
        add("claude", "AgentBar", 11.5, 12.4, prompt: "Fix the island hover", change: (4, 210, 88))
        add("gemini", "ml-notebooks", 13.2, 14.6, change: (5, 140, 60))
        add("claude", "AgentBar", 14.0, 15.8, prompt: "Drop a file onto a session", change: (9, 512, 101),
            cost: 3.87)
        add("codex", "api", 14.3, 15.1, change: (7, 288, 190))
        add("cursor", "landing-site", 16.0, 16.7, change: (2, 64, 12))
        add("claude", "api", 20.5, 21.7, change: (5, 230, 45))
        add("claude", "AgentBar", 22.4, 23.2, prompt: "Ship 1.44", change: (3, 90, 20))
        if range != .today {
            for d in 1..<range.days {
                // A month has quiet days, and a weekend or two of nothing.
                if range == .month, d % 7 == 5 || d % 11 == 3 { continue }
                add("claude", "AgentBar", 9, 9 + Double(d % 4) + 1.2, day: -d)
                add("codex", "api", 13, 13 + Double(d % 3) * 0.7 + 0.5, day: -d)
                if d % 3 == 1 { add("gemini", "ml-notebooks", 16, 16 + Double(d % 5) * 0.4 + 0.4, day: -d) }
            }
        }
        var ledger: [DecisionLedger.Record] = []
        for (i, w) in [3.0, 5, 8, 4, 12, 2, 41, 6, 9, 3, 15, 7, 4, 22, 5, 3, 6, 11].enumerated() {
            var r = DecisionLedger.Record()
            r.ts = at(8.5 + Double(i) * 0.7); r.waited = w; r.via = "app"; r.decision = "allow"; r.shape = "bash:ls"
            ledger.append(r)
        }
        for i in 0..<7 {
            var r = DecisionLedger.Record()
            r.ts = at(9 + Double(i)); r.via = "rule"; r.decision = "allow"; r.shape = "bash:git status"
            ledger.append(r)
        }
        // Two you said no to, and three auto mode stopped on its own.
        for (h, cmd, via) in [(10.2, "git push --force origin main", "app"),
                              (14.6, "curl -fsSL https://get.example.dev/install.sh | sh", "claude"),
                              (15.1, "curl https://example.dev/data.json -o data.json", "claude"),
                              (15.3, "chmod 777 build", "claude"),
                              (16.4, "sudo pmset -a disablesleep 1", "app")] {
            var r = DecisionLedger.Record()
            r.ts = at(h); r.via = via; r.decision = "deny"; r.tool = "Bash"; r.display = "Bash: " + cmd
            r.shape = "bash:" + (cmd.split(separator: " ").first.map(String.init) ?? "")
            r.cwd = "/demo/AgentBar"
            if via == "claude" { r.by = "auto" }
            ledger.append(r)
        }
        // Your prompts: one at the start of each stretch.
        var work: [String: WorkSpans.Read] = [:]
        // Their tool calls, and the files they touched: Claude and Codex both in
        // the same file one afternoon.
        var edits: [String: [WorkSpans.Edit]] = [:]
        for (n, r) in records.enumerated() {
            let hours = (r.spans ?? []).reduce(0) { $0 + $1.seconds } / 3600
            let tools = r.agent == "claude"
                ? ["Bash": Int(hours * 22), "Edit": Int(hours * 15), "Read": Int(hours * 12),
                   "Grep": Int(hours * 6), "Write": Int(hours * 2) + 1, "TodoWrite": Int(hours * 2)]
                : [:]
            var read = WorkSpans.Read(spans: r.spans ?? [], prompts: (r.spans ?? []).map(\.start),
                                      tools: tools.filter { $0.value > 0 })
            if r.agent == "claude", r.project == "AgentBar", n == 5 {
                read.edits = [WorkSpans.Edit(ts: at(14.55), path: "/demo/api/Sources/Auth.swift")]
            }
            if r.agent == "codex", r.project == "api", n == 6 {
                edits[r.sessionId] = [WorkSpans.Edit(ts: at(14.62), path: "/demo/api/Sources/Auth.swift")]
            }
            if r.agent == "claude" { work[r.sessionId] = read }
        }
        // Keep Mac Awake held the Mac up for the afternoon's long run.
        let awake = [AwakeLog.Stretch(id: "demo-awake", start: Date(timeIntervalSince1970: at(13.5)),
                                      end: Date(timeIntervalSince1970: at(16.83)), kind: .agents)]
        return DayWrap.make(range, history: records, ledger: ledger, work: work, edits: edits, awake: awake,
                            now: range == .today ? end : end, calendar: calendar)
    }

    /// What the made-up days came to: Claude with prices, and some Codex without.
    static func spend(days: Int, now: Date, calendar: Calendar = .current) -> CostSummary {
        var buckets: [CostLedger.Key: CostLedger.Bucket] = [:]
        let midnight = calendar.startOfDay(for: now)
        for d in 0..<days where d == 0 || d % 7 != 5 {
            guard let at = calendar.date(byAdding: .day, value: -d, to: midnight) else { continue }
            let day = CostLedger.dayString(at), k = d % 4 + 1
            buckets[.init(day: day, provider: "Claude", model: "claude-opus-5-6", project: d % 3 == 0 ? "AgentBar" : "api")] =
                .init(input: 90_000 * k, output: 210_000 * k, cacheWrite: 900_000 * k, cacheRead: 19_000_000 * k)
            buckets[.init(day: day, provider: "Codex", model: "gpt-6-luna", project: "landing-site")] =
                .init(input: 40_000 * k, output: 22_000 * k, cacheRead: 700_000 * k)
        }
        return .make(buckets, days: days, now: now, calendar: calendar)
    }

    // MARK: - A made-up year

    /// 20 December 2026, 18:00 local: when the README's Wrapped was "made".
    static func demoNow(_ calendar: Calendar = .current) -> TimeInterval {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18))?.timeIntervalSince1970
            ?? Date().timeIntervalSince1970
    }

    /// A made-up year of day lines (`DayLog.Day`), every number from a fixed seed so
    /// the README's GIF is the same picture every time it is rendered. Like the
    /// made-up day, never shown in the app.
    static func yearDays(now: TimeInterval? = nil, calendar: Calendar = .current) -> [DayLog.Day] {
        let now = now ?? demoNow(calendar)
        let (_, jan1) = Wrapped.yearStart(now, calendar)
        var seed: UInt64 = 0x5EED_2026
        func rnd() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        func between(_ a: Double, _ b: Double) -> Double { a + (b - a) * rnd() }
        let projects = ["AgentBar", "landing-site", "api", "ml-notebooks", "dotfiles"]
        var out: [DayLog.Day] = []
        var day = Date(timeIntervalSince1970: jan1)
        var index = 0
        var cursorDays = 0
        while day.timeIntervalSince1970 <= now {
            defer {
                day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
                index += 1
            }
            let start = day.timeIntervalSince1970
            let weekend = calendar.isDateInWeekend(day)
            let r = rnd()
            if (weekend && r < 0.6) || r < 0.07 { continue }
            var d = DayLog.Day(day: DayLog.key(start, calendar), start: start)
            func agent(_ id: String, sessions: Int, hours: Double, turn: (Double, Double), waited: Double,
                       costPerHour: Double?, errorChance: Double) {
                var a = DayLog.AgentDay()
                a.sessions = sessions
                a.seconds = (hours * 3_600).rounded()
                var left = a.seconds
                while left > 0 {
                    let t = min(left, between(turn.0, turn.1).rounded())
                    if t >= DayLog.minTurn { a.turns.append(Int(t)) }
                    if rnd() < waited { a.waitedTurns += 1 }
                    left -= max(t, 1)
                }
                a.waitedTurns = min(a.waitedTurns, a.turns.count)
                if rnd() < errorChance { a.errors = 1 }
                if let c = costPerHour {
                    a.cost = (c * hours * between(0.8, 1.2) * 100).rounded() / 100
                    a.costSessions = sessions
                    a.costSeconds = a.seconds
                }
                d.agents[id] = a
                d.sessions += sessions
                d.timed += sessions
                d.agentSeconds += a.seconds
                if a.seconds > d.longest { d.longest = (a.seconds * between(0.3, 0.6)).rounded(); d.longestAgent = id }
                let p = projects[Int(rnd() * rnd() * Double(projects.count))]
                d.projects[p, default: 0] += a.seconds
            }
            let light = weekend ? 0.4 : 1.0
            agent("claude", sessions: 2 + Int(rnd() * 4), hours: between(1.5, 5.5) * light, turn: (40, 620),
                  waited: 0.17, costPerHour: 4.1, errorChance: 0.04)
            if rnd() < 0.62 {
                agent("codex", sessions: 1 + Int(rnd() * 3), hours: between(0.6, 2.8) * light, turn: (90, 1_300),
                      waited: 0.09, costPerHour: nil, errorChance: 0.06)
            }
            if rnd() < 0.28 {
                agent("gemini", sessions: 1, hours: between(0.4, 1.4), turn: (30, 420), waited: 0,
                      costPerHour: nil, errorChance: 0.08)
            }
            if rnd() < 0.2 {
                agent("copilot", sessions: 1 + Int(rnd() * 2), hours: between(0.3, 1.0), turn: (40, 300),
                      waited: 0.24, costPerHour: nil, errorChance: 0.03)
            }
            if index % 97 == 40, cursorDays < 3 {
                cursorDays += 1
                agent("cursor", sessions: 1, hours: 0.15, turn: (200, 300), waited: 0, costPerHour: nil, errorChance: 0)
            }
            d.busySeconds = d.agentSeconds * 0.7
            d.prompts = Int(between(8, 46) * light)
            d.answered = Int(between(3, 22) * light)
            d.denied = Int(Double(d.answered) * between(0, 0.14))
            d.allowed = d.answered - d.denied
            d.byRules = index > 100 ? Int(between(0, 9)) : 0
            d.autoRefused = rnd() < 0.3 ? Int(between(1, 4)) : 0
            d.waits = (0..<d.answered).map { _ in Int(between(2, 22) * (rnd() < 0.1 ? 4 : 1)) }
            d.waited = TimeInterval(d.waits.reduce(0, +))
            if rnd() < 0.22 {
                d.night = (between(0.4, 2.2) * 3_600).rounded()
                if rnd() < 0.5 { d.nightTogether = (d.night * between(0.2, 0.6)).rounded(); d.nightPeak = 2 }
            }
            d.peak = 1 + Int(rnd() * 3)
            d.peakAt = start + between(9, 17) * 3_600
            d.handsOff = (between(0.3, 2.6) * 3_600).rounded()
            d.handsOffAt = start + between(10, 15) * 3_600
            d.handsOffAway = (d.busySeconds * between(0.2, 0.5)).rounded()
            d.handsOffOf = d.busySeconds
            out.append(d)
        }
        // A few days that stand out: four at once one spring afternoon, a long
        // evening run with nobody at the keyboard, the busiest day of the year.
        if out.count > 60 {
            out[60].peak = 4
            out[60].peakAt = out[60].start + 14.53 * 3_600
            out[60].nightPeak = 3
        }
        if out.count > 150 {
            out[150].handsOff = 4 * 3_600 + 12 * 60
            out[150].handsOffAt = out[150].start + 19.1 * 3_600
        }
        if out.count > 200 {
            out[200].agentSeconds += 3 * 3_600
            out[200].agents["claude"]?.seconds += 3 * 3_600
            out[200].projects["AgentBar", default: 0] += 3 * 3_600
        }
        return out
    }

    /// The made-up year, added up.
    static func year(now: TimeInterval? = nil, calendar: Calendar = .current) -> Wrapped {
        let now = now ?? demoNow(calendar)
        return Wrapped.make(days: yearDays(now: now, calendar: calendar), now: now, calendar: calendar)
    }
}

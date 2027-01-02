import CryptoKit
import Foundation

/// What the paired iPhone is shown, worked out from the same stores every other
/// surface reads. Pure but for the few shared readings `live` gathers.
enum PhoneSnapshot {
    static func session(_ s: Session, promptBlock: String?) -> LinkSession {
        LinkSession(id: s.id, agent: s.agentID, agentName: s.agent.name, state: s.state.rawValue,
                    label: cut(s.label, 120),
                    project: s.project.isEmpty ? (s.cwd as NSString).lastPathComponent : s.project,
                    branch: s.gitBranch, startedAt: s.startedAt > 0 ? s.startedAt : s.ts, ts: s.ts, prompt: cut(s.prompt, 600),
                    recap: cut(s.recap, 2_000), activity: s.activity, model: s.modelChip,
                    context: s.contextPercent, cost: s.costUsd, todoDone: s.todo?.done, todoTotal: s.todo?.total, step: s.todo.flatMap { $0.now.isEmpty ? nil : plain($0.now) },
                    subagents: s.subagentCount, collision: s.collision != nil, cloud: s.entrypoint == "cloud",
                    scene: scene(s), promptBlock: promptBlock, stuck: s.stuck.map { LinkStuck(id: $0.id, text: $0.text) })
    }

    /// The picture the Mac's own mascot would show.
    static func scene(_ s: Session, now: TimeInterval = Date().timeIntervalSince1970) -> String {
        let scene: ClawdScene
        switch s.state {
        case .permission: scene = .approve
        case .question: scene = .ask
        case .error: scene = .sad
        default: scene = s.state.isWorking ? ClawdScene.scene(for: s, now: now) : ClawdScene.asleep(lastBusy: s.ts, now: now) ? .sleep : .walk
        }
        return scene.rawValue
    }

    static func ask(_ r: ApprovalRequest, project: String) -> LinkAsk {
        var a = LinkAsk(file: r.fileName, identity: r.identity, session: r.sessionId, agentName: r.agent.name,
                        project: project, kind: .other, title: r.toolName, intent: plain(r.intent), body: "",
                        path: r.filePath, edits: [], questions: [],
                        reaches: BlastRadius.chips(for: r, cwd: r.cwd).map {
                            .init(label: $0.label, severity: $0.severity.rawValue)
                        },
                        ts: r.ts, allowBlock: allowBlock(r))
        switch r.context {
        case .bash(let c): a.kind = .command; a.body = c
        case .diff(let old, let new, let more, let rest, let everywhere):
            a.kind = .edit
            a.edits = [.init(old: old, new: new)] + rest.map { .init(old: $0.old, new: $0.new) }
            if everywhere { a.body = "Replaces every occurrence" }
            if more > rest.count { a.body = "\(more - rest.count) more edits not shown" }
        case .write(let text, let target): a.kind = .write; a.body = text; a.title = target?.text ?? "Write"
        case .question(let qs):
            a.kind = .question
            a.questions = qs.map { q in
                .init(text: q.question, header: q.header,
                      options: q.options.map { .init(label: $0.label, detail: $0.description) }, multi: q.multiSelect)
            }
        case .plan(let text): a.kind = .plan; a.body = text
        case nil: a.body = cut(r.display, 600)
        }
        return a
    }

    /// Why Allow is not offered on the phone, or "" when it is: only a command that came
    /// whole and readable (`PhoneRules.readable`) or an edit all of which is there to be
    /// read, and nothing that reaches far.
    static func allowBlock(_ r: ApprovalRequest) -> String {
        if r.questions != nil { return "" }
        if r.isPlanRequest { return "A plan is approved in its own terminal" }
        if r.droppedInvisible { return "It hides a character you cannot see" }
        if BlastRadius.severity(of: BlastRadius.chips(for: r, cwd: r.cwd)) >= .high {
            return "It reaches too far for a phone"
        }
        // A name that draws as another name is not the file that was read.
        let pathOK = !r.filePath.isEmpty && whole(r.filePath, .max) && !r.filePath.contains("\n")
        switch r.context {
        case .bash(let c): return PhoneRules.readable(c) ? "" : "Too long to read whole here"
        case .diff(let old, let new, let more, let rest, _):
            let whole = more == rest.count && whole(old, 1500) && whole(new, 1500)
                && rest.allSatisfy { self.whole($0.old, 600) && self.whole($0.new, 600) }
            return whole && pathOK ? "" : "Too long to read whole here"
        case .write(let text, _): return whole(text, 1200) && pathOK ? "" : "Too long to read whole here"
        default: return "Only the Mac can show all of it"
        }
    }

    /// Not cut by the hook (`cap` in permission.js appends an ellipsis at its limit),
    /// and nothing in it a screen draws as something else.
    static func whole(_ s: String, _ cap: Int) -> Bool {
        if s.utf16.count >= cap, s.hasSuffix("…") { return false }
        return s.unicodeScalars.allSatisfy {
            $0 == "\n" || $0 == "\t" || $0 == "\r"
                || (!CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format)
        }
    }

    static func day(_ w: DayWrap) -> LinkDay {
        var d = LinkDay(range: w.range.rawValue, start: w.start, end: w.end, persona: w.persona.title,
                personaReason: w.persona.reason, personaSymbol: w.persona.symbol, sessions: w.sessions,
                failed: w.failed, agentSeconds: w.agentSeconds, busySeconds: w.busySeconds, prompts: w.prompts,
                peak: w.peak, bins: w.bins, binAgents: w.binAgents,
                agents: w.agents.prefix(6).map { .init(id: $0.id, name: $0.name, seconds: $0.seconds, sessions: $0.sessions) },
                projects: w.projects.prefix(6).map { .init(id: $0.name, name: $0.name, seconds: $0.seconds, sessions: $0.sessions) },
                longestTask: cut(w.longest?.task ?? "", 160), longestAgent: w.longest?.agent ?? "",
                longestSeconds: w.longest?.seconds ?? 0, files: w.filesChanged, added: w.linesAdded,
                removed: w.linesRemoved, answered: w.waits.answered, approvals: w.receipt.approvals,
                denials: w.receipt.denials, byRules: w.waits.byRules, waited: w.waits.waited, comebacks: w.comebacks,
                handsOff: w.handsOffLongest, nightSeconds: w.nightSeconds, awakeSeconds: w.keptAwake,
                cost: w.spend?.hasData == true ? w.spend?.knownCost : nil)
        d.spend = w.spend.map { spend($0) }
        return d
    }

    /// What a phone asks for by name: "today", "yesterday" for an evening's word opened the
    /// morning after, "week", "month", "year", "year-2026" for
    /// one that is over, "all". One this Mac does not know is today.
    static func recap(_ name: String, buckets: [CostLedger.Key: CostLedger.Bucket], now: Date = Date(), calendar: Calendar = .current) -> LinkDay {
        var d = told(name, buckets: buckets, now: now, calendar: calendar)
        guard !["today", "yesterday"].contains(d.range) else { return d }
        let days = DayLog.read()
        CommitLog.refresh(days: days, atMostEvery: 600, within: 4)
        d.cells = cells(of: d, days: days, buckets: buckets, commits: CommitLog.perDay(CommitLog.read(), calendar: calendar), calendar: calendar)
        return d
    }

    /// Every day of a recap something happened on. The hours of a week or a month are its own
    /// bars, so that the two never disagree.
    static func cells(of d: LinkDay, days: [DayLog.Day], buckets: [CostLedger.Key: CostLedger.Bucket], commits: [String: Int], calendar: Calendar = .current) -> [LinkCell] {
        // Commits are known from before AgentBar was: everything has to hold at least what its first year does.
        let from = d.range == "all" ? Date(timeIntervalSince1970: Wrapped.yearStart(d.start, calendar).start) : calendar.startOfDay(for: Date(timeIntervalSince1970: d.start)), to = Date(timeIntervalSince1970: d.end)
        let lines = Dictionary(days.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        let spent = Dictionary(CostSummary.make(buckets, from: from, to: to, calendar: calendar).days.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        var keys: [String] = [], day = from
        while day <= to {
            keys.append(DayLog.key(day.timeIntervalSince1970, calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        let own = ["week", "month"].contains(d.range) && d.bins.count == keys.count
        return keys.enumerated().compactMap { i, k in
            func some(_ n: Int?) -> Int? { n.flatMap { $0 > 0 ? $0 : nil } }
            let l = lines[k], s = spent[k], seconds = own ? d.bins[i] : l?.agentSeconds ?? 0
            let c = LinkCell(day: k, seconds: seconds >= 1 ? seconds.rounded() : nil, sessions: some(l?.sessions), prompts: some(l?.prompts), tokens: some(s?.tokens),
                             cost: s.flatMap { $0.tokens > $0.unpriced && $0.cost > 0 ? $0.cost : nil }, commits: some(commits[k]),
                             project: l?.projects.filter { $0.value >= 60 }.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { cut($0.key, 60) })
            return c == LinkCell(day: k) ? nil : c
        }
    }

    private static func told(_ name: String, buckets: [CostLedger.Key: CostLedger.Bucket], now: Date, calendar: Calendar) -> LinkDay {
        switch name {
        case "year": return year(Wrapped.load(buckets: buckets, now: now.timeIntervalSince1970, calendar: calendar), calendar: calendar)
        case "all": return year(Wrapped.load(.all, buckets: buckets, now: now.timeIntervalSince1970, calendar: calendar), range: name)
        case let past where pastYear(past) != nil:
            return year(Wrapped.load(pastYear(past).map { .year($0) }, buckets: buckets, now: now.timeIntervalSince1970, calendar: calendar), range: name)
        case "yesterday":
            return yesterday(DayWrap.load(.today, buckets: buckets, now: endOfYesterday(now, calendar), calendar: calendar), calendar: calendar)
        default: return day(DayWrap.load(DayWrap.Range(rawValue: name) ?? .today, buckets: buckets, now: now.timeIntervalSince1970, calendar: calendar))
        }
    }

    /// 2026 for "year-2026".
    static func pastYear(_ name: String) -> Int? {
        guard name.hasPrefix("year-"), let y = Int(name.dropFirst(5)), (2001 ... 9999).contains(y) else { return nil }
        return y
    }

    static func endOfYesterday(_ now: Date, _ calendar: Calendar) -> Double { calendar.startOfDay(for: now).timeIntervalSince1970 - 1 }
    /// A whole day that is over, told as one.
    static func yesterday(_ w: DayWrap, calendar: Calendar = .current) -> LinkDay {
        var w = w
        w.persona = DayWrap.persona(for: w, calendar: calendar, phrase: "that day")
        var d = day(w)
        d.range = "yesterday"
        return d
    }

    /// A year from its day lines. What they do not keep (files, lines, the longest task) stays nought.
    static func year(_ w: Wrapped, range: String = "year", calendar: Calendar = .current) -> LinkDay {
        // A year has its months up to now; everything so far has as many as it took.
        let month = range == "all" ? w.months.count : calendar.component(.month, from: Date(timeIntervalSince1970: w.end))
        var d = LinkDay(range: range, start: w.start, end: w.end, persona: w.persona.title, personaReason: w.persona.reason,
                        personaSymbol: w.persona.symbol, sessions: w.sessions, failed: w.failed, agentSeconds: w.agentSeconds,
                        busySeconds: 0, prompts: w.prompts, peak: w.peak, bins: w.months.prefix(month).map { $0 ?? 0 }, binAgents: [],
                        agents: w.agents.prefix(6).map { .init(id: $0.id, name: $0.name, seconds: $0.seconds, sessions: $0.sessions) },
                        projects: w.projects.map { .init(id: $0.name, name: $0.name, seconds: $0.seconds, sessions: $0.sessions) },
                        longestTask: "", longestAgent: w.longestAgent, longestSeconds: w.longest, files: 0, added: 0, removed: 0,
                        answered: w.answered, approvals: w.allowed, denials: w.denied, byRules: w.byRules, waited: w.waited,
                        comebacks: 0, handsOff: w.handsOff, nightSeconds: w.night, awakeSeconds: 0,
                        cost: w.spend?.hasData == true ? w.spend?.knownCost : nil)
        d.since = w.partial || range == "all" ? w.since : nil
        d.activeDays = w.activeDays
        d.partlyUntil = w.partlyUntil
        d.spend = w.spend.map { spend($0, year: w.start) }
        return d
    }

    /// The Mac's own sums, cut to what a phone shows, with the rest as one row.
    static func spend(_ s: CostSummary, year start: Double? = nil) -> LinkSpend {
        func part(_ name: String, _ cost: Double, _ tokens: Int, _ unpriced: Int) -> LinkSpend.Part {
            .init(name: name, tokens: tokens, cost: tokens > unpriced ? cost : nil, unpriced: unpriced > 0 ? unpriced : nil)
        }
        func total(_ name: String, _ r: [(cost: Double, tokens: Int, unpriced: Int)]) -> LinkSpend.Part {
            part(name, (r.reduce(0) { $0 + $1.cost } * 100).rounded() / 100, r.reduce(0) { $0 + $1.tokens }, r.reduce(0) { $0 + $1.unpriced })
        }
        func list(_ r: [CostSummary.Rank], _ most: Int, _ name: (String) -> String) -> [LinkSpend.Part] {
            // Two ids may be one model to a person ("claude-opus-4-5" with a date and without).
            let r = r.reduce(into: [CostSummary.Rank]()) { out, x in
                var x = x; x.name = name(x.name)
                guard let i = out.firstIndex(where: { $0.name == x.name }) else { out.append(x); return }
                out[i].cost = ((out[i].cost + x.cost) * 100).rounded() / 100; out[i].tokens += x.tokens; out[i].unpriced += x.unpriced
            }
            let shown = r.count > most ? most - 1 : r.count
            var out = r.prefix(shown).map { part($0.name, $0.cost, $0.tokens, $0.unpriced) }
            if r.count > shown { out.append(total("\(r.count - shown) others", r.dropFirst(shown).map { ($0.cost, $0.tokens, $0.unpriced) })) }
            return out
        }
        var out = LinkSpend(all: part("", s.cost, s.tokens, s.unpricedTokens), activeDays: s.activeDays)
        if start != nil {
            // "2026-03-…": by the month of the day's own name.
            let months = Dictionary(grouping: s.days) { String($0.day.prefix(7)) }
            out.bins = months.keys.sorted().map { m in total(m, months[m]!.map { ($0.cost, $0.tokens, $0.unpriced) }) }
        } else if s.days.count > 1 {
            out.bins = s.days.map { part($0.day, $0.cost, $0.tokens, $0.unpriced) }
        }
        out.models = list(s.models, 7, ModelPrices.displayName)
        out.projects = list(s.projects, 9) { $0 == "elsewhere" ? "No project" : cut($0, 60) }
        out.agents = list(s.providers, 6) { $0 }
        if let start, let first = s.days.first(where: { $0.tokens > 0 }).flatMap({ CostLedger.day($0.day) })?.timeIntervalSince1970, first >= start + 86_400 { out.since = first }
        return out
    }

    static func rewind(_ o: Rewind.Outcome) -> LinkRewind {
        LinkRewind(ok: o.ok, error: o.error, restored: Array(o.restored.prefix(60)), removed: Array(o.removed.prefix(60)),
                   refused: Array(o.refused.prefix(20)), shared: Array(o.shared.prefix(20)),
                   notUndone: o.notUndone.prefix(10).map { "\($0.cmd): \($0.hint)" }, working: o.working,
                   digest: rewindDigest(o))
    }

    static func rewindDigest(_ o: Rewind.Outcome) -> Data {
        Data(SHA256.hash(data: LinkProtocol.encode([o.restored.sorted(), o.removed.sorted(), o.refused.sorted(), o.shared.sorted()])))
    }

    /// What waits, what works, what ended last. Those that work stay where they are: by their
    /// last write they would change places all the time, under a thumb and at the price of
    /// drawing the whole list again.
    static func before(_ a: Session, _ b: Session) -> Bool {
        if a.priority != b.priority { return a.priority > b.priority }
        let x = a.state.isWorking ? a.startedAt : a.ts, y = b.state.isWorking ? b.startedAt : b.ts
        return x == y ? a.id < b.id : x > y
    }

    /// An agent's own words, without what a screen would hide or turn around.
    static func plain(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
        }))
    }

    static func live(sessions: [Session], requests: [ApprovalRequest], now: Date = Date()) -> LinkSnapshot {
        var s = LinkSnapshot()
        s.ts = now.timeIntervalSince1970
        s.macName = Host.current().localizedName ?? "Mac"
        s.version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        s.sessions = sessions.filter(\.started)
            .sorted(by: before)
            .prefix(40).map { session($0, promptBlock: PhonePrompts.block(for: $0)) }
        s.asks = requests.sorted { $0.ts < $1.ts }.prefix(20).map { r in
            ask(r, project: s.sessions.first { $0.id == r.sessionId }?.project
                ?? (r.cwd as NSString).lastPathComponent)
        }
        let lines = zip(requests.sorted { $0.ts < $1.ts }, s.asks).filter { !$0.0.editLines.isEmpty }
        if !lines.isEmpty { s.askLines = Dictionary(lines.map { ($0.1.id, $0.0.editLines) }, uniquingKeysWith: { a, _ in a }) }
        let p = PauseSwitch.shared.state
        s.paused = p.paused
        s.pausedDetail = p.paused ? PauseSwitch.detail(p, now: now) : ""
        let k = KeepAwake.shared, line = k.statusLine
        s.awake = LinkAwake(on: line.on, title: line.title, detail: line.detail, choice: k.currentChoice?.rawValue)
        if case .remaining(let end, let from) = line.clock {
            s.awake.endsAt = end.timeIntervalSince1970
            s.awake.from = from?.timeIntervalSince1970
        }
        s.usage = UsageCenter.shared.readings.map { r in
            LinkUsage(provider: r.provider, windows: r.windows.filter { !$0.expired(now: now) }.map {
                .init(name: $0.name, used: min(100, max(0, $0.usedPercent)), resetsAt: $0.resetsAt?.timeIntervalSince1970)
            }, note: r.note, stale: r.isStale(now: now), asOf: r.isStale(now: now) ? r.asOf?.timeIntervalSince1970 : nil)
        }
        let buckets = CostLedger.shared.snapshot
        if !buckets.isEmpty { s.spendToday = CostSummary.make(buckets, days: 1, now: now).knownCost }
        s.shows = ShowStore.shared.shows
        s.shares = PageShare.shared.shares
        s.promptsAllowed = PhoneHub.Prefs.prompts
        s.memoryAllowed = PhoneHub.Prefs.memory
        s.push = PhoneHub.shared.push.state
        if s.promptsAllowed { offer(PhoneStart.shared.offer, sessions: sessions, into: &s) }
        s.takesPhotos = s.promptsAllowed
        // Shown also with prompts off when some are left: taking one back needs no switch.
        if s.promptsAllowed || !TaskQueue.shared.tasks.isEmpty { s.tasks = TaskQueue.shared.link }
        s.givesYear = true
        s.years = Wrapped.years(buckets: buckets, now: now)
        Desks.shared.annotate(&s)
        AgentControls.annotate(&s, sessions)
        StopOne.annotate(&s, sessions)
        s.computers = Computers.shared.links
        s.away = PhoneRules.isAway(idle: InputIdle.seconds(), locked: ScreenLock.shared.isLocked)
        s.hosts = PhoneHub.reachableHosts()
        s.relay = PhoneHub.Prefs.relay.isEmpty ? nil : PhoneHub.Prefs.relay
        s.mail = PhoneHub.shared.mail.isUp ? true : nil
        s.oldTalks = PhoneHub.Prefs.oldTalks
        PullRequests.shared.annotate(&s, sessions: sessions)
        return s
    }

    /// Where a task can be started, and the folder of each session among them.
    static func offer(_ o: PhoneStart.Offer, sessions: [Session], into s: inout LinkSnapshot) {
        s.projects = o.folders.map { LinkProject(id: $0.id, name: $0.name, branch: $0.branch) }
        s.starters = o.agents.map { LinkStarter(id: $0.id, name: $0.name, takesPrompt: $0.takesPrompt, models: AgentModels.offered[$0.id]) }
        let ids = Dictionary(o.folders.map { ($0.cwd, $0.id) }, uniquingKeysWith: { a, _ in a })
        let cwds = Dictionary(sessions.map { ($0.id, $0.cwd) }, uniquingKeysWith: { a, _ in a })
        for i in s.sessions.indices where !s.sessions[i].cloud { s.sessions[i].projectID = cwds[s.sessions[i].id].flatMap { ids[$0] } }
    }

    static func cut(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
}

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
                    context: s.contextPercent, cost: s.costUsd, todoDone: s.todo?.done, todoTotal: s.todo?.total,
                    subagents: s.subagentCount, collision: s.collision != nil, cloud: s.entrypoint == "cloud",
                    scene: scene(s), promptBlock: promptBlock)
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

    /// Why Allow is not offered on the phone, or "" when it is. The rule of
    /// `PhoneRelay.verbs`, with one step more: an edit may be allowed too, because
    /// here the whole of it can be read — and only when the whole of it is there.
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
        case .bash(let c): return PhoneRelay.readable(c) ? "" : "Too long to read whole here"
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
        LinkDay(range: w.range.rawValue, start: w.start, end: w.end, persona: w.persona.title,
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
                cost: w.receipt.costMeasured > 0 ? w.receipt.cost : nil,
                costSessions: w.receipt.costMeasured > 0 ? w.receipt.costMeasured : nil)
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
        if !buckets.isEmpty { s.spendToday = CostSummary.make(buckets, days: 1, now: now).knownCost.map { ($0 * 100).rounded() / 100 } }
        s.shows = ShowStore.shared.shows
        s.shares = PageShare.shared.shares
        s.promptsAllowed = PhoneHub.Prefs.prompts
        s.memoryAllowed = PhoneHub.Prefs.memory
        s.push = PhoneHub.shared.push.state
        if s.promptsAllowed { offer(PhoneStart.shared.offer, sessions: sessions, into: &s) }
        s.takesPhotos = s.promptsAllowed
        Desks.shared.annotate(&s)
        AgentControls.annotate(&s, sessions)
        StopOne.annotate(&s, sessions)
        s.computers = Computers.shared.links
        s.away = PhoneRelay.shouldPush(when: .away, idle: InputIdle.seconds(), locked: ScreenLock.shared.isLocked)
        s.hosts = PhoneHub.reachableHosts()
        s.relay = PhoneHub.Prefs.relay.isEmpty ? nil : PhoneHub.Prefs.relay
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

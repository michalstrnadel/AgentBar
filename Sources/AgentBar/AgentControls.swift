import Foundation

/// How a running agent goes on, changed from the iPhone or from a row's right-click: its
/// effort, its model, its conversation made shorter. In that session only, never as a
/// default for the next, and never through a terminal. Each road is the agent's own:
/// AgentBar's mod inside Claude Code and its plugin inside OpenCode 2 (`prompts.d`), and the
/// server Codex runs in (`CodexControls`). An agent without one has no controls.
///
/// Behind the same switch as prompts from the iPhone, wherever the click is: it is that
/// switch that lets the mod take anything at all. No link, rule or agent can ask for one.
enum AgentControls {
    enum Why {
        static let cancelled = "Taken back"
        static let expired = "The turn did not end within an hour"
        static let refused = "The agent did not take it"
        static let failed = "The conversation could not be compacted"
        static let gone = "The session is no longer there"
    }

    /// Nil when nothing about it can be changed.
    static func controls(for s: Session) -> LinkControls? {
        guard PhoneHub.Prefs.prompts, s.entrypoint != "cloud", s.started else { return nil }
        guard var c = offered(s) else { return nil }
        let level = ContextGauge.level(s.contextPercent, forecast: ContextTrend.shared.forecast(for: s))
        c.tight = c.compacts && (level == .high || level == .critical)
        return c
    }

    private static func offered(_ s: Session) -> LinkControls? {
        switch s.agentID {
        case "codex": return CodexControls.shared.controls(for: s)
        case "opencode": return openCode(s)
        default: return claude(s)
        }
    }

    static func annotate(_ snap: inout LinkSnapshot, _ sessions: [Session]) {
        guard PhoneHub.Prefs.prompts else { return }
        CodexControls.shared.follow(sessions)
        let all = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in snap.sessions.indices { snap.sessions[i].controls = all[snap.sessions[i].id].flatMap(controls) }
    }

    /// Checked against what the session offers at this moment, then handed over. `done` says
    /// that the session took it; what came of it is in its controls.
    static func send(_ c: LinkControl, to id: String, among sessions: [Session], id command: String, via: String,
                     done: @escaping (Bool, String) -> Void) {
        guard PhoneHub.Prefs.prompts else { done(false, "Turn on prompts on the Mac: Settings ▸ iPhone App"); return }
        guard let s = sessions.first(where: { $0.id == id }) else { done(false, "That session has ended"); return }
        guard let now = controls(for: s), now.offers(c) else { done(false, "This session does not offer that now"); return }
        let busy = s.state.isWorking || s.state == .permission || s.state == .question
        func taken(_ ok: Bool) {
            if ok {
                PhoneHub.record(["kind": "control", "session": s.id, "agent": s.agent.name, "top": s.cwd, "change": change(c, now)], id: command, via: via)
            }
            done(ok, ok ? said(c, busy: busy, agent: s.agentID) : "The session did not pick it up. Try again")
        }
        if s.agentID == "codex" { CodexControls.shared.take(c, for: s, id: command); taken(true); return }
        guard !PhonePrompts.sending.contains(s.id) else { done(false, "One is still on its way"); return }
        PhonePrompts.hand(["control": body(c)], to: s.id, id: command, done: taken)
    }

    static func body(_ c: LinkControl) -> [String: String] {
        switch c {
        case .effort(let v): return ["kind": "effort", "value": v]
        case .model(let v): return ["kind": "model", "value": v]
        case .compact: return ["kind": "compact"]
        case .cancel(let k): return ["kind": "cancel", "value": k.rawValue]
        }
    }

    private static func said(_ c: LinkControl, busy: Bool, agent: String) -> String {
        if case .cancel = c { return "Taken back" }
        if case .effort = c, agent == "claude" { return "From your next message" }
        if busy { return "After this turn" }
        return c == .compact ? "Compacting" : "From your next message"
    }

    /// For the ledger: what was asked for. It may still be taken back, or not come about.
    static func change(_ c: LinkControl, _ now: LinkControls) -> String {
        switch c {
        case .effort(let v): return "Asked for \(LinkControls.name(effort: v).lowercased()) effort"
        case .model(let v): return "Asked for \(now.models.first { $0.id == v }?.name ?? v)"
        case .compact: return "Asked to compact the conversation"
        case .cancel(let k): return "Took back the \(k == .compact ? "compaction" : k.rawValue)"
        }
    }

    // MARK: - Claude Code

    static func claude(_ s: Session, ran: (Session, TimeInterval) -> (model: String, effort: String)? = AgentControls.ran) -> LinkControls? {
        guard s.agentID == "claude", s.takesPrompts, let r = s.control else { return nil }
        var c = LinkControls()
        c.compacts = true
        c.compacting = r.compacting
        let model = r.pickedModel ?? r.model, effort = r.pickedEffort ?? r.effort
        c.modelName = name(model: model)
        if r.tunes {
            c.models = (AgentModels.offered["claude"] ?? []).filter { r.models.contains($0.id) }
            c.model = c.models.first { family(model, $0.id) }?.id
            c.effort = effort.isEmpty ? nil : effort
            c.efforts = effort.isEmpty ? [] : levels(model)
            if effort.isEmpty, !model.isEmpty, !levels(model).isEmpty { c.note = "Its effort shows after the first answer" }
        } else {
            c.note = "Effort and model can be changed once this session is started again"
        }
        // Claude Code sends a new level with the next message, into a running turn too.
        if let e = r.pickedEffort, r.pickedSince == 0, let l = r.last, ran(s, l.ts)?.effort != e { c.soon = true }
        // What an answer really ran with, when that is something else than was set: an
        // organization or the settings may hold it lower.
        if r.pickedModel != nil || r.pickedEffort != nil, let since = r.pickedSince ?? r.last?.ts, since > 0, let real = ran(s, since) {
            if family(real.model, model) || r.pickedModel == nil { c.modelName = name(model: real.model) }
            if !real.effort.isEmpty, !effort.isEmpty, real.effort != effort, c.waits.isEmpty {
                c.effort = real.effort
                c.note = "Set to \(LinkControls.name(effort: effort).lowercased()), but Claude Code runs it at \(LinkControls.name(effort: real.effort).lowercased())"
            }
        }
        went(r, &c)
        return c
    }

    /// What waits, and how the last one ended.
    private static func went(_ r: ModReport.Control, _ c: inout LinkControls) {
        c.waits = r.waits.compactMap(control)
        if let l = r.last, let what = control(l.item) {
            c.last = .init(id: l.id, what: what, ok: l.ok, why: l.ok ? nil : why(l.why), ts: l.ts, before: l.before, after: l.after)
        }
    }

    private static func control(_ i: ModReport.Control.Item) -> LinkControl? {
        switch (i.kind, i.value) {
        case (.effort, let v?): return .effort(v)
        case (.model, let v?): return .model(v)
        case (.compact, _): return .compact
        default: return nil
        }
    }

    static func why(_ code: String) -> String {
        switch code {
        case "cancelled": return Why.cancelled
        case "expired": return Why.expired
        case "failed": return Why.failed
        case "refused": return Why.refused
        case "hook": return "A hook in this session stopped it"
        case "no-answer": return "That model did not answer, so the one before is back"
        default: return "This session does not offer that"
        }
    }

    /// The levels a Claude model takes (code.claude.com/docs/en/model-config, and tried): one
    /// it does not take would run as another without a word.
    static func levels(_ model: String) -> [String] {
        if model.contains("haiku-4") || model.contains("-3-") { return [] }
        let all = ["low", "medium", "high", "xhigh", "max"]
        return model.contains("-4-6") ? all.filter { $0 != "xhigh" } : all
    }

    /// Whether "claude-opus-5-6" is an "opus".
    static func family(_ model: String, _ id: String) -> Bool {
        let parts = model.lowercased().replacingOccurrences(of: "[1m]", with: "").split(separator: "-").map(String.init)
        return parts.contains(id)
    }

    /// "claude-opus-5-6" → "Opus 5.6", "sonnet" → "Sonnet".
    static func name(model: String) -> String {
        var parts = model.replacingOccurrences(of: "[1m]", with: "").split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        if let d = parts.last, d.count == 8, Int(d) != nil { parts.removeLast() }
        guard let family = parts.first, !family.isEmpty else { return model }
        let number = parts.dropFirst().prefix { Int($0) != nil }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (number.isEmpty ? "" : " " + number)
    }

    // MARK: - OpenCode

    /// From the row itself: OpenCode's server says what a session is set to, so what the
    /// plugin reports is so, not asked for.
    static func openCode(_ s: Session) -> LinkControls? {
        guard s.agentID == "opencode", let r = s.control, !r.model.isEmpty else { return nil }
        var c = LinkControls()
        c.models = r.models.map { LinkModel(id: $0, name: r.names[$0] ?? $0) }
        c.model = r.models.first { $0 == r.model }
        c.modelName = r.names[r.model] ?? r.model
        c.efforts = r.efforts
        c.effort = r.efforts.contains(r.effort) ? r.effort : nil
        c.compacts = true
        c.compacting = r.compacting
        went(r, &c)
        return c
    }

    // MARK: - What it really ran with

    private static var read: [String: (size: UInt64, rows: [(ts: TimeInterval, model: String, effort: String)])] = [:]

    /// The model and the effort of its newest answer after `since`, from Claude Code's own
    /// transcript, which writes down what the request carried.
    static func ran(_ s: Session, since: TimeInterval) -> (model: String, effort: String)? {
        guard let url = WeightReader.transcript(sessionId: s.id, cwd: s.cwd), let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if read[s.id]?.size != size {
            try? h.seek(toOffset: size > 131_072 ? size - 131_072 : 0)
            if read.count > 40 { read = [:] }
            read[s.id] = (size, rows(String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)))
        }
        return read[s.id]?.rows.last { $0.ts > since }.map { ($0.model, $0.effort) }
    }

    static func rows(_ text: String) -> [(ts: TimeInterval, model: String, effort: String)] {
        text.split(separator: "\n").compactMap { line in
            guard line.contains("\"effort\""), let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  o["type"] as? String == "assistant", o["isSidechain"] as? Bool != true,
                  let ts = (o["timestamp"] as? String).flatMap({ iso.date(from: $0) }),
                  let model = ModReport.word((o["message"] as? [String: Any])?["model"]) else { return nil }
            return (ts.timeIntervalSince1970, model, ModReport.word(o["effort"]) ?? "")
        }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

import Foundation

/// Effort, model and compaction of a running Codex session. Since 0.157 a plain `codex`
/// runs its session in one server on this Mac that several windows may look at, and AgentBar
/// is one more (`CodexLine`): what is set there holds for that session only, its own window
/// shows it, and `config.toml` is not written. A session started so that it keeps to itself
/// (`--no-daemon`, `--profile`, an older Codex) is not in the server's list and has no
/// controls here.
///
/// The server takes any word for a model or an effort, so only one it lists is ever sent; and
/// a compaction in the middle of a turn breaks the turn off, so all three wait here until the
/// session is idle.
final class CodexControls {
    static let shared = CodexControls(home: WeightReader.codexHome())

    struct Model: Equatable { var id: String; var name: String; var efforts: [String] }
    struct Thread: Equatable { var model = ""; var effort = ""; var busy = false; var path = "" }
    struct Wait { var id: String; var what: LinkControl; var since: Date }

    static let patience: TimeInterval = 3_600

    private(set) var threads: [String: Thread] = [:]
    private(set) var models: [Model] = []
    private(set) var waits: [String: [Wait]] = [:]
    private(set) var ends: [String: LinkControls.End] = [:]
    private(set) var compacting: Set<String> = []
    var onChange: () -> Void = { PhoneHub.shared.changed() }

    private let home: URL
    private let queue = DispatchQueue(label: "agentbar.codex-controls", qos: .userInitiated)
    private var looking = false
    private var lookedAt = Date.distantPast
    private var timer: Timer?

    init(home: URL) { self.home = home }

    static func takes(_ s: Session) -> Bool { s.agentID == "codex" && s.entrypoint != "cloud" }

    /// What the server says of these, read again when that is some seconds old.
    func follow(_ sessions: [Session], now: Date = Date()) {
        let ids = sessions.filter(Self.takes).map { CodexRolloutReader.thread($0.id) }
        guard !ids.isEmpty, !looking, now.timeIntervalSince(lookedAt) > 4, !(PhoneHub.Prefs.testing && self === Self.shared) else { return }
        look(ids)
    }

    /// The same at once, for a menu that is just opening.
    func glance(_ s: Session) {
        guard Self.takes(s), Date().timeIntervalSince(lookedAt) > 2 else { return }
        lookedAt = Date()
        if let r = Self.read([CodexRolloutReader.thread(s.id)], known: models, home: home, patience: 0.3) { settle(r, asked: [CodexRolloutReader.thread(s.id)]) }
    }

    func controls(for s: Session) -> LinkControls? {
        let id = CodexRolloutReader.thread(s.id)
        guard Self.takes(s), let t = threads[id] else { return nil }
        var c = LinkControls()
        let mine = models.first { $0.id == t.model }
        c.effort = t.effort.isEmpty ? nil : t.effort
        c.efforts = mine?.efforts ?? []
        c.model = mine?.id
        c.modelName = mine?.name ?? t.model
        c.models = models.map { LinkModel(id: $0.id, name: $0.name) }
        c.compacts = true
        c.compacting = compacting.contains(id)
        c.waits = (waits[id] ?? []).map(\.what)
        c.last = ends[id]
        return c
    }

    /// Takes one that `controls(for:)` offers.
    func take(_ what: LinkControl, for s: Session, id: String) {
        let t = CodexRolloutReader.thread(s.id)
        if case .cancel(let k) = what {
            for w in waits[t] ?? [] where w.what.kind == k { end(w, on: t, ok: false, why: AgentControls.Why.cancelled) }
            waits[t]?.removeAll { $0.what.kind == k }
        } else {
            waits[t, default: []].removeAll { $0.what.kind == what.kind }
            waits[t, default: []].append(Wait(id: id, what: what, since: Date()))
            step()
        }
        onChange()
    }

    // MARK: - Carrying out

    /// Does what waits for every session that is idle now, and comes back while any is not.
    private func step(now: Date = Date()) {
        for (t, all) in waits { for w in all where now.timeIntervalSince(w.since) > Self.patience {
            waits[t]?.removeAll { $0.id == w.id }
            end(w, on: t, ok: false, why: AgentControls.Why.expired)
        } }
        waits = waits.filter { !$0.value.isEmpty }
        guard !waits.isEmpty else { timer?.invalidate(); timer = nil; return }
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.step() } }
        // The compaction last: with the model and the effort that were asked for beside it.
        for (t, all) in waits where !compacting.contains(t) { if let w = all.first(where: { $0.what != .compact }) ?? all.first { carry(w, on: t) } }
    }

    private var carried: Set<String> = []

    private func carry(_ w: Wait, on t: String) {
        guard carried.insert(w.id).inserted else { return }
        queue.async { [weak self, home] in
            let r = Self.carryOut(w.what, on: t, home: home) {
                DispatchQueue.main.async {
                    // Under way: from here on it cannot be taken back.
                    self?.waits[t]?.removeAll { $0.id == w.id }
                    self?.compacting.insert(t); self?.onChange()
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.carried.remove(w.id)
                self.compacting.remove(t)
                if let r {
                    self.waits[t]?.removeAll { $0.id == w.id }
                    self.end(w, on: t, ok: r.isEmpty, why: r.isEmpty ? nil : r)
                    self.look([t] + self.threads.keys.filter { $0 != t })
                }
                self.step()
                self.onChange()
            }
        }
    }

    /// Nil while the session is busy; otherwise "" when it was done, or why not.
    private static func carryOut(_ c: LinkControl, on t: String, home: URL, began: () -> Void) -> String? {
        guard let line = CodexLine(home: home, patience: 5), let now = thread(t, line) else { return AgentControls.Why.gone }
        guard !now.busy else { return nil }
        switch c {
        case .effort(let e): return line.call("thread/settings/update", ["threadId": t, "effort": e]) != nil && thread(t, line)?.effort == e ? "" : AgentControls.Why.refused
        case .model(let m): return line.call("thread/settings/update", ["threadId": t, "model": m]) != nil && thread(t, line)?.model == m ? "" : AgentControls.Why.refused
        case .cancel: return ""
        case .compact:
            // The answer comes before the work: whether it was done is in the session's own file.
            let from = size(now.path)
            guard line.call("thread/compact/start", ["threadId": t]) != nil else { return AgentControls.Why.refused }
            began()
            for _ in 0..<600 {
                usleep(500_000)
                if compacted(now.path, since: from) { return "" }
                if thread(t, line)?.busy != true { usleep(500_000); return compacted(now.path, since: from) ? "" : AgentControls.Why.failed }
            }
            return AgentControls.Why.failed
        }
    }

    private static func size(_ path: String) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    static func compacted(_ path: String, since: UInt64) -> Bool {
        guard let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        try? h.seek(toOffset: since)
        let mark = Data(#""type":"compacted""#.utf8)
        return ((try? h.readToEnd()) ?? Data()).split(separator: UInt8(ascii: "\n")).contains { $0.prefix(200).range(of: mark) != nil }
    }

    private func end(_ w: Wait, on t: String, ok: Bool, why: String?) {
        ends[t] = .init(id: w.id, what: w.what, ok: ok, why: why, ts: Date().timeIntervalSince1970)
    }

    // MARK: - Reading

    private func look(_ ids: [String]) {
        guard !looking else { return }
        looking = true
        lookedAt = Date()
        let known = models
        queue.async { [weak self, home] in
            let r = Self.read(ids, known: known, home: home, patience: 3)
            DispatchQueue.main.async {
                guard let self else { return }
                self.looking = false
                let before = (self.threads, self.models)
                self.settle(r ?? ([:], []), asked: ids)
                if before.0 != self.threads || before.1 != self.models { self.onChange() }
            }
        }
    }

    private func settle(_ r: ([String: Thread], [Model]), asked: [String]) {
        for id in asked { threads[id] = r.0[id] }
        models = r.1
    }

    /// Those of `ids` the server has loaded, and the models it offers. Nil without a server.
    private static func read(_ ids: [String], known: [Model], home: URL, patience: TimeInterval) -> ([String: Thread], [Model])? {
        guard let line = CodexLine(home: home, patience: patience) else { return nil }
        let loaded = Set((line.call("thread/loaded/list", [:])?["data"] as? [String]) ?? [])
        var out: [String: Thread] = [:]
        for id in ids where loaded.contains(id) { out[id] = thread(id, line) }
        guard !out.isEmpty else { return ([:], known) }
        return (out, known.isEmpty ? models(line.call("model/list", [:]) ?? [:]) : known)
    }

    private static func thread(_ id: String, _ line: CodexLine) -> Thread? {
        line.call("thread/read", ["threadId": id, "includeTurns": false]).flatMap(thread)
    }

    static func thread(_ o: [String: Any]) -> Thread? {
        guard let t = o["thread"] as? [String: Any], let status = (t["status"] as? [String: Any])?["type"] as? String else { return nil }
        return Thread(model: ModReport.word(t["model"]) ?? "", effort: ModReport.word(t["reasoningEffort"]) ?? "",
                      busy: status != "idle", path: t["path"] as? String ?? "")
    }

    static func models(_ o: [String: Any]) -> [Model] {
        (o["data"] as? [[String: Any]] ?? []).filter { $0["hidden"] as? Bool != true }.prefix(12).compactMap { m in
            guard let id = ModReport.word(m["model"]) else { return nil }
            let levels = (m["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { ModReport.word($0["reasoningEffort"]) }
            return Model(id: id, name: ModReport.oneLine(m["displayName"] as? String ?? id, cap: 40), efforts: Array(levels.prefix(8)))
        }
    }
}

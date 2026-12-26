import Foundation

/// Notices when an agent goes round in circles, and says so on its row: "Same test failed
/// 6 times". It says and nothing more. It never stops an agent and never writes to one
/// (CLAUDE.md rule 3); from the line a person looks, writes, or stops that session.
///
/// Claude Code and Codex, from the transcripts they write already, on this Mac. Only what
/// was appended since the last look is read, on a queue of its own (docs/stuck-agents.md has
/// what that costs). `merge` is called on the store's pass, on the main queue, and owns
/// everything here but the reading itself.
final class StuckWatch {
    static let shared = StuckWatch()

    /// The first look at a long transcript: far more than one turn's tail as a rule. A turn
    /// that began before it is judged by what is in it, which can only be too kind.
    static let firstLook = 2 * 1_048_576
    /// Subagents have files of their own; the folder is listed this often.
    static let lookInside: TimeInterval = 10
    /// A subagent that has not written for this long is over, or waits.
    static let silent: TimeInterval = 120
    static let mostInside = 32

    struct File { var offset: UInt64 = 0; var mtime = Date.distantPast; var turn = StuckTurn(); var seen = false }
    struct Place { var url: URL?; var at: TimeInterval }
    private struct Money { var turn: TimeInterval; var cost: Double? }

    private var files: [String: File] = [:]
    private var reading: Set<String> = []
    private var places: [String: Place] = [:]
    private var inside: [String: (paths: [String], at: TimeInterval)] = [:]
    private var money: [String: Money] = [:]
    private var usual: (at: TimeInterval, value: Usual)?
    private let queue = DispatchQueue(label: "agentbar.stuck", qos: .utility)
    private let find: (Session) -> URL?
    private let history: () -> [HistoryStore.Record]
    /// Reads on the queue; at once in the tests.
    var inline = false

    init(find: @escaping (Session) -> URL? = StuckWatch.transcript, history: @escaping () -> [HistoryStore.Record] = { HistoryStore.cached() }) {
        self.find = find; self.history = history
    }

    static func transcript(_ s: Session) -> URL? {
        s.agentID == "codex" ? CodexFeed.rollout(CodexRolloutReader.thread(s.id)) : WeightReader.transcript(sessionId: s.id, cwd: s.cwd)
    }

    /// The rows with what they are stuck on, as of the last finished read.
    func merge(into sessions: [Session], now: TimeInterval = Date().timeIntervalSince1970) -> [Session] {
        var live = Set<String>(), ids = Set<String>()
        let out = sessions.map { s -> Session in
            // Waiting for a person, stopped or done, it is not going round in anything.
            guard s.state.isWorking, !s.stopping, !s.isCompacting, s.entrypoint != "cloud", ["claude", "codex"].contains(s.agentID),
                  let url = place(s, now) else { return s }
            ids.insert(s.id); live.insert(url.path)
            look(url.path, codex: s.agentID == "codex", subagent: false)
            guard let f = files[url.path], f.seen else { return s }
            var s = s
            s.stuck = f.turn.stuck
            if s.agentID == "claude" {
                let children = within(s, url, now)
                live.formUnion(children)
                for p in children {
                    look(p, codex: false, subagent: true)
                    guard s.stuck == nil, let c = files[p], now - c.mtime.timeIntervalSince1970 < Self.silent, var found = c.turn.stuck else { continue }
                    found.inside = true
                    s.stuck = found
                }
            }
            if s.stuck == nil { s.stuck = tooLong(s, f.turn, now) }
            return s
        }
        for p in files.keys where !live.contains(p) && !reading.contains(p) { files[p] = nil }
        for k in places.keys where !ids.contains(k) { places[k] = nil; inside[k] = nil; money[k] = nil }
        return out
    }

    // MARK: - Where

    private func place(_ s: Session, _ now: TimeInterval) -> URL? {
        // Looking for one walks folders, so a miss is not repeated at once.
        if let p = places[s.id], p.url != nil || now - p.at < 30 { return p.url }
        let url = find(s)
        places[s.id] = Place(url: url, at: now)
        return url
    }

    private func within(_ s: Session, _ url: URL, _ now: TimeInterval) -> [String] {
        if let hit = inside[s.id], now - hit.at < Self.lookInside { return hit.paths }
        let folder = url.deletingPathExtension().appendingPathComponent("subagents", isDirectory: true)
        let fresh = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { u in (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { (u.path, $0.timeIntervalSince1970) } }
            .filter { now - $0.1 < Self.silent }.sorted { $0.1 > $1.1 }.prefix(Self.mostInside).map(\.0).sorted()
        inside[s.id] = (fresh, now)
        return fresh
    }

    // MARK: - Reading

    private func look(_ path: String, codex: Bool, subagent: Bool) {
        guard !reading.contains(path), let mtime = Self.mtime(path), files[path]?.mtime != mtime else { return }
        let prior = files[path]
        if inline { files[path] = Self.advance(prior, path, mtime, codex: codex, subagent: subagent); return }
        reading.insert(path)
        queue.async { [weak self] in
            let next = Self.advance(prior, path, mtime, codex: codex, subagent: subagent)
            DispatchQueue.main.async {
                self?.reading.remove(path)
                if let next { self?.files[path] = next }
            }
        }
    }

    private static func mtime(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// `prior` with what was appended since; nil when the file is gone.
    static func advance(_ prior: File?, _ path: String, _ mtime: Date, codex: Bool, subagent: Bool) -> File? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var f = prior ?? File()
        if size < f.offset { f = File() }
        // Mid-line, unless it is the beginning: the first piece is dropped then.
        var broken = false
        if !f.seen, size > UInt64(firstLook) { f.offset = size - UInt64(firstLook); broken = true }
        f.seen = true; f.mtime = mtime
        try? h.seek(toOffset: f.offset)
        // As far as the size just asked for: what comes meanwhile comes with another time.
        let data = (try? h.read(upToCount: Int(size - f.offset))) ?? Data()
        guard let end = data.lastIndex(of: UInt8(ascii: "\n")) else { return f }
        var from = data.startIndex
        while from <= end, let to = data[from...end].firstIndex(of: UInt8(ascii: "\n")) {
            if broken { broken = false } else if to > from {
                autoreleasepool {
                    let line = data.subdata(in: from..<to)
                    if codex { f.turn.feedCodex(line) } else { f.turn.feedClaude(line, subagent: subagent) }
                }
            }
            from = to + 1
        }
        f.offset += UInt64(end - data.startIndex + 1)
        return f
    }

    // MARK: - Far more than usual

    /// What nineteen of twenty of this person's turns stay under. Nil where too few are known
    /// to call anything usual.
    struct Usual: Equatable {
        var seconds: TimeInterval?
        var dollars: Double?

        static func of(_ all: [HistoryStore.Record]) -> Usual {
            func high(_ v: [Double], atLeast n: Int) -> Double? { v.count < n ? nil : v.sorted()[Int(Double(v.count) * 0.95)] }
            return Usual(seconds: high(all.flatMap { ($0.spans ?? []).map(\.seconds) }, atLeast: 100),
                         // Over a session: what one stretch of its work came to.
                         dollars: high(all.compactMap { r in r.costUsd.flatMap { c in r.spans.map { c / Double(max(1, $0.count)) } } }, atLeast: 20))
        }
    }
    static let farMore = 3.0, longest: TimeInterval = 45 * 60, dearest = 10.0

    /// Only of a turn seen from its beginning, in which nothing was changed, handed on or
    /// waited for: work that takes long is mostly just that.
    static func tooLong(_ t: StuckTurn, spent: Double?, usual u: Usual) -> Stuck? {
        guard t.began > 0, !t.didSomething else { return nil }
        let turn = String(Int(t.began), radix: 36)
        if let d = u.dollars, let spent, spent >= max(dearest, d * farMore) { return Stuck(kind: .cost, count: Int(spent), id: "cost||\(turn)") }
        if let s = u.seconds, t.worked >= max(longest, s * farMore) { return Stuck(kind: .long, count: Int(t.worked / 60), id: "long||\(turn)") }
        return nil
    }

    private func tooLong(_ s: Session, _ t: StuckTurn, _ now: TimeInterval) -> Stuck? {
        // The session's cost runs on over its turns, so what this one cost is known only when
        // its beginning was seen.
        if money[s.id]?.turn != t.began { money[s.id] = Money(turn: t.began, cost: now - t.began < 90 ? s.costUsd : nil) }
        guard t.began > 0, !t.didSomething else { return nil }
        if usual.map({ now - $0.at > 3_600 }) ?? true { usual = (now, .of(history())) }
        let before = money[s.id]?.cost
        return Self.tooLong(t, spent: s.costUsd.flatMap { c in before.map { c - $0 } }, usual: usual?.value ?? Usual())
    }
}

import Foundation

/// What the agents on this Mac spent, day by day, read from the logs they already
/// write: Claude Code's transcripts and Codex's rollouts. Tokens by day, provider,
/// model and project; dollars at list API prices where `ModelPrices` knows the model.
///
/// It reads files on this disk and nothing else. The first pass reads every log
/// touched in the last `horizonDays` — on a busy machine that is gigabytes — so it
/// runs once, on a background queue, and remembers how far it got in
/// `~/.agentbar/cost.json`; after that each pass reads only what the logs gained.
/// Totals survive a restart because the buckets are kept, not recomputed.
final class CostLedger {
    static let shared = CostLedger()

    /// How far back a first scan reaches, by file modification time.
    static let horizonDays = 35
    /// Days older than this are dropped from the buckets: as long as `DayLog` keeps its
    /// lines, so that a year looked back on still says what it cost.
    static let keepDays = DayLog.maxDays

    struct Key: Hashable, Codable {
        var day: String        // yyyy-MM-dd, local time
        var provider: String   // "Claude" | "Codex"
        var model: String
        var project: String
    }

    struct Bucket: Codable, Equatable {
        var input = 0, output = 0, cacheWrite = 0, cacheRead = 0
        /// The part of `cacheWrite` kept for an hour, which costs more. Optional: a file from
        /// before it was counted, or a log that does not say, goes on without it.
        var cacheWriteHour: Int?
        var weight: Weight {
            Weight(input: input, output: output, cacheWrite: cacheWrite, cacheWriteHour: min(cacheWriteHour ?? 0, cacheWrite), cacheRead: cacheRead)
        }
        mutating func add(_ w: Weight) {
            input += w.input; output += w.output; cacheWrite += w.cacheWrite; cacheRead += w.cacheRead
            if w.cacheWriteHour > 0 { cacheWriteHour = (cacheWriteHour ?? 0) + w.cacheWriteHour }
        }
        /// For `mendCodex`: `sign` is 1 or -1.
        mutating func shift(_ w: Weight, _ sign: Int) {
            input += sign * w.input; output += sign * w.output; cacheWrite += sign * w.cacheWrite; cacheRead += sign * w.cacheRead
        }
        var notBelowNought: Bucket {
            var b = self
            b.input = max(0, input); b.output = max(0, output); b.cacheWrite = max(0, cacheWrite); b.cacheRead = max(0, cacheRead)
            return b
        }
    }

    /// Where a file was left. Codex reports running totals, so the last totals seen
    /// are kept to turn the next one into what was spent since.
    struct FileMark: Codable, Equatable {
        var offset: UInt64
        var model: String?
        var project: String?
        var codexTotals: [Int]?
        /// A forked Codex session carries the totals of the one it came from, and may hold a
        /// copy of its lines. Which one that was, until the first line of its own.
        var forkedFrom: String?
    }

    struct State: Codable {
        /// 2: worktrees count under their repo; a v1 file is read again from scratch.
        static let version = 2
        var v = State.version
        var files: [String: FileMark] = [:]
        var buckets: [String: Bucket] = [:]   // Key encoded as a "\u{1F}"-joined string
        /// Claude message ids already counted, hashed. A resumed conversation copies
        /// its history into a new transcript; without this every resume counts twice.
        var seen: [UInt64] = []
        /// The last days by the quarter hour and by session, for what used a limit that is
        /// shorter than a day (`PhoneUsage`). Optional: an older file goes on without them.
        var recent: [String: Bucket]?
        /// Since when they are whole: a log read before they were kept is not read again.
        var recentSince: Double?
        /// Whether names kept before `projectName` knew build folders were put right.
        var renamed: Bool?
        /// Whether what was counted before `cacheWriteHour` has it, as far as logs go back.
        var hours: Bool?
        /// Whether Codex's cache writes were taken out of its input, and what forked sessions
        /// had brought along was taken off again (`mendCodex`).
        var codexMended: Bool?
        /// Whether logs from before `horizonDays` were read too (`readOld`).
        var old: Bool?
    }

    /// A quarter of an hour of one session with one model.
    struct Slice: Equatable {
        var start: Double
        var provider: String
        var model: String
        var project: String
        var session: String
        var bucket: Bucket
    }
    static let sliceLength: Double = 900
    /// A week's limit, and one day more.
    static let recentDays: Double = 8

    private let queue = DispatchQueue(label: "agentbar.cost", qos: .utility)
    private var state = State()
    private var seen = Set<UInt64>()
    private var loaded = false
    private var timer: Timer?
    /// Read on the main thread only.
    private(set) var snapshot: [Key: Bucket] = [:]
    private(set) var scanning = false
    /// Handed over as they are kept; read out only when somebody asks (`slices`). Main
    /// thread only, like `snapshot`.
    private(set) var recent: [String: Bucket] = [:]
    private(set) var recentSince = Double.infinity
    var onChange: (() -> Void)?

    static var url: URL { AgentBarHome.url("cost.json") }

    func start() {
        guard timer == nil else { return }
        scan()
        timer = Timer.scheduledTimer(withTimeInterval: 90, repeats: true) { [weak self] _ in self?.scan() }
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        queue.async { [weak self] in
            guard let self else { return }
            let first = !self.loaded
            if first { self.load(); self.loaded = true }
            let changed = self.pass()
            if changed { self.save() }
            // The first one of a run too: an update may have brought a price.
            if changed || first || !FileManager.default.fileExists(atPath: Self.summaryURL.path) {
                Self.writeSummary(Self.decode(self.state.buckets))
            }
            let snap = Self.decode(self.state.buckets), recent = self.state.recent ?? [:], since = self.state.recentSince ?? .infinity
            DispatchQueue.main.async {
                self.scanning = false
                self.recent = recent; self.recentSince = since
                if changed || self.snapshot.isEmpty { self.snapshot = snap; self.onChange?() }
            }
        }
    }

    // MARK: - Reading

    private func pass(now: Date = Date()) -> Bool {
        let horizon = now.addingTimeInterval(-Double(Self.horizonDays) * 86400)
        var changed = false
        if state.recentSince == nil {
            // From nothing, the first pass fills them whole; otherwise from here on.
            state.recentSince = state.files.isEmpty ? 0 : now.timeIntervalSince1970
            state.recent = [:]
        }
        if state.files.isEmpty && state.buckets.isEmpty { state.renamed = true }
        let old = now.timeIntervalSince1970 - Self.recentDays * 86400
        state.recent = state.recent?.filter { (Double($0.key.prefix { $0 != "\u{1F}" }) ?? 0) >= old }
        var live = Set<String>()
        let logs = Self.logFiles(modifiedAfter: horizon)
        if state.hours == nil {
            if !seen.isEmpty { addHours(logs.filter { $0.1 == "Claude" }.map(\.0)); changed = true }
            state.hours = true
        }
        if state.codexMended == nil {
            if !state.buckets.isEmpty { mendCodex(logs.filter { $0.1 == "Codex" }.map(\.0)); changed = true }
            state.codexMended = true
        }
        for (file, provider) in logs {
            live.insert(file.path)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
            var mark = state.files[file.path] ?? FileMark(offset: 0)
            // A file that shrank was replaced. Claude's ids keep a re-read honest;
            // Codex's totals would not, so a replaced rollout starts from its end.
            if mark.offset > size {
                mark = FileMark(offset: provider == "Codex" ? size : 0)
            }
            guard mark.offset < size else { state.files[file.path] = mark; continue }
            if provider == "Claude" {
                changed = readClaude(file, mark: &mark) || changed
            } else {
                changed = readCodex(file, mark: &mark) || changed
            }
            state.files[file.path] = mark
        }
        if state.old == nil {
            let new = Set(logs.map(\.0.path))
            changed = readOld(Self.logFiles(modifiedAfter: .distantPast).filter { !new.contains($0.0.path) }) || changed
            state.old = true
        }
        // Forget files that left the horizon so the state does not grow forever;
        // what they spent stays in the buckets. Not Codex's: its totals say nothing of what
        // was counted, and a session taken up again would count from the start.
        let before = state.files.count
        state.files = state.files.filter { live.contains($0.key) || ($0.key as NSString).lastPathComponent.hasPrefix("rollout-") }
        if state.files.count != before { changed = true }
        let cutoff = Self.dayString(now.addingTimeInterval(-Double(Self.keepDays) * 86400))
        let kept = state.buckets.filter { ($0.key.split(separator: "\u{1F}").first.map(String.init) ?? "") >= cutoff }
        if kept.count != state.buckets.count { state.buckets = kept; changed = true }
        return changed
    }

    /// Complete lines from `offset` on, as bytes, read in chunks so a gigabyte
    /// transcript never sits in memory at once; returns how far it got, always to a
    /// line boundary. Each chunk drains its own autorelease pool: on a GCD queue
    /// nothing else would, and a first pass over weeks of logs grew past a gigabyte.
    static func lines(in file: URL, from offset: UInt64, upTo end: UInt64 = .max, _ body: (Data) -> Void) -> UInt64 {
        guard let h = try? FileHandle(forReadingFrom: file) else { return offset }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        var consumed = offset, read = offset
        var carry = Data()
        let newline = UInt8(ascii: "\n")
        while true {
            let more: Bool = autoreleasepool {
                guard read < end, let chunk = try? h.read(upToCount: Int(min(4 << 20, end - read))), !chunk.isEmpty else { return false }
                read += UInt64(chunk.count)
                carry.append(chunk)
                guard let last = carry.lastIndex(of: newline) else { return true }
                var start = carry.startIndex
                while start <= last, let end = carry[start...last].firstIndex(of: newline) {
                    if end > start { body(carry[start..<end]) }
                    start = carry.index(after: end)
                }
                consumed += UInt64(carry.distance(from: carry.startIndex, to: carry.index(after: last)))
                carry = Data(carry[carry.index(after: last)...])
                return true
            }
            if !more { break }
        }
        return consumed
    }

    private static let needleUsage = Data(#""usage":{"#.utf8)
    private static let needleAssistant = Data(#""type":"assistant""#.utf8)

    /// The string after `key` (`"model":"`), up to its closing quote; `last` takes the
    /// final occurrence. Only top-level fields are read this way, and an assistant
    /// line orders them predictably: the message's model and id before its content,
    /// the line's own timestamp, cwd and request id after it.
    static func field(_ line: Data, _ key: String, last: Bool = false, after anchor: String? = nil) -> String? {
        let k = Data(key.utf8)
        var scope = line.startIndex..<line.endIndex
        if let anchor {
            guard let a = line.range(of: Data(anchor.utf8)) else { return nil }
            scope = a.upperBound..<line.endIndex
        }
        guard let r = last ? line.range(of: k, options: .backwards, in: scope) : line.range(of: k, in: scope)
        else { return nil }
        var i = r.upperBound
        var out = Data()
        while i < line.endIndex {
            let b = line[i]
            if b == UInt8(ascii: "\"") { break }
            if b == UInt8(ascii: "\\") { i = line.index(after: i); if i < line.endIndex { out.append(line[i]) } }
            else { out.append(b) }
            i = line.index(after: i)
        }
        return String(data: out, encoding: .utf8)
    }

    /// The balanced `{…}` that starts at `"usage":{` — the last one, which is the
    /// message's own; a tool's input earlier in the line could carry the same key.
    static func usageObject(_ line: Data) -> [String: Any]? {
        guard let r = line.range(of: needleUsage, options: .backwards) else { return nil }
        var depth = 0
        var i = line.index(before: r.upperBound)   // the opening brace
        let start = i
        var inString = false
        while i < line.endIndex {
            let b = line[i]
            if inString {
                if b == UInt8(ascii: "\\") { i = line.index(after: i) }
                else if b == UInt8(ascii: "\"") { inString = false }
            } else if b == UInt8(ascii: "\"") { inString = true }
            else if b == UInt8(ascii: "{") { depth += 1 }
            else if b == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 {
                    return try? JSONSerialization.jsonObject(with: line[start...i]) as? [String: Any]
                }
            }
            i = line.index(after: i)
        }
        return nil
    }

    /// One answer in a transcript. Nil for any other line, and for one that used nothing.
    private static func message(_ line: Data) -> (id: UInt64?, at: Date, model: String, project: String?, weight: Weight)? {
        guard line.range(of: needleAssistant) != nil, let u = usageObject(line),
              let at = field(line, #""timestamp":""#, last: true).flatMap(WeightReader.parseISO)
        else { return nil }
        let write = u["cache_creation_input_tokens"] as? Int ?? 0
        let hour = (u["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"] as? Int ?? 0
        let w = Weight(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                       cacheWrite: write, cacheWriteHour: max(0, min(hour, write)),
                       cacheRead: u["cache_read_input_tokens"] as? Int ?? 0)
        let model = field(line, #""model":""#) ?? "unknown"
        guard model != "<synthetic>", !w.isEmpty else { return nil }
        let id = field(line, #""id":""#, after: #""message":{"#).map { hash($0 + "|" + (field(line, #""requestId":""#, last: true) ?? "")) }
        return (id, at, model, field(line, #""cwd":""#, last: true).map(projectName), w)
    }

    /// Once: what was spent before the ledger began, from logs that are still there. A day, model
    /// and project that has a figure already was counted then, and is left as it is.
    private func readOld(_ files: [(URL, String)]) -> Bool {
        let known = Set(state.buckets.keys)
        var changed = false
        func take(_ key: Key, _ w: Weight, _ at: Date, _ session: String) {
            guard !known.contains(Self.encode(key)) else { return }
            add(key, w, at: at, session: session); changed = true
        }
        for (file, provider) in files {
            let session = Self.sessionID(file)
            if provider == "Codex" {
                guard state.files[file.path] == nil else { continue }
                var mark = FileMark(offset: 0)
                Self.codex(file, mark: &mark) { take($0, $1, $2, session) }
                state.files[file.path] = mark
            } else {
                var last = ""
                _ = Self.lines(in: file, from: 0) { line in
                    guard let m = Self.message(line) else { return }
                    if let id = m.id { guard seen.insert(id).inserted else { return } }
                    last = m.project ?? last
                    take(Key(day: Self.dayString(m.at), provider: "Claude", model: m.model, project: last), m.weight, m.at, session)
                }
            }
        }
        return changed
    }

    private static let needleHour = Data(#""ephemeral_1h_input_tokens":"#.utf8)

    /// Once: says of the tokens already counted which were cached for an hour, from the
    /// transcripts still on disk. Only answers in `seen` were counted, each is taken once,
    /// and a bucket never gets more than it wrote: no token is added, only its price. Days
    /// whose logs are gone stay at the five-minute rate.
    private func addHours(_ files: [URL]) {
        var done = Set<UInt64>()
        for file in files {
            let session = Self.sessionID(file)
            _ = Self.lines(in: file, from: 0) { line in
                guard line.range(of: Self.needleHour) != nil, let m = Self.message(line), let id = m.id,
                      seen.contains(id), done.insert(id).inserted, m.weight.cacheWriteHour > 0 else { return }
                func fill(_ d: inout [String: Bucket], _ key: (String) -> String) {
                    var left = m.weight.cacheWriteHour
                    // Under no project is what `rename` could not place.
                    for k in Set([m.project ?? "", ""]).sorted(by: >).map(key) {
                        guard let b = d[k] else { continue }
                        let take = min(left, b.cacheWrite - (b.cacheWriteHour ?? 0))
                        if take > 0 { d[k]?.cacheWriteHour = (b.cacheWriteHour ?? 0) + take; left -= take }
                    }
                }
                let day = Self.dayString(m.at)
                fill(&state.buckets) { Self.encode(Key(day: day, provider: "Claude", model: m.model, project: $0)) }
                if state.recent != nil { fill(&state.recent!) { Self.sliceKey(m.at, "Claude", m.model, $0, session) } }
            }
        }
    }

    private func readClaude(_ file: URL, mark: inout FileMark) -> Bool {
        var changed = false
        let session = Self.sessionID(file)
        mark.offset = Self.lines(in: file, from: mark.offset) { line in
            guard let m = Self.message(line) else { return }
            if let id = m.id { guard seen.insert(id).inserted else { return } }
            let project = m.project ?? mark.project ?? ""
            mark.project = project
            add(Key(day: Self.dayString(m.at), provider: "Claude", model: m.model, project: project), m.weight, at: m.at, session: session)
            changed = true
        }
        return changed
    }

    private static let codexNeedles = ["turn_context", "session_meta", "token_count"].map { Data($0.utf8) }

    private func readCodex(_ file: URL, mark: inout FileMark, base: URL? = nil) -> Bool {
        var changed = false
        let session = Self.sessionID(file)
        Self.codex(file, mark: &mark, base: base) { key, w, at in
            add(key, w, at: at, session: session)
            changed = true
        }
        return changed
    }

    /// What a rollout spent from where it was left. Its totals only grow, so each count is
    /// what they gained since the last. `inherits` false counts what a fork brought along too,
    /// as was once done, for taking it off again.
    static func codex(_ file: URL, mark: inout FileMark, inherits: Bool = true, upTo end: UInt64 = .max, base: URL? = nil, _ body: (Key, Weight, Date) -> Void) {
        let session = sessionID(file)
        var brought: Set<[Int]>?
        mark.offset = lines(in: file, from: mark.offset, upTo: end) { line in
            guard codexNeedles.contains(where: { line.range(of: $0) != nil }),
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = o["payload"] as? [String: Any]
            else { return }
            if let cwd = payload["cwd"] as? String { mark.project = projectName(cwd) }
            if inherits, mark.codexTotals == nil, payload["id"] as? String == session, let from = payload["forked_from_id"] as? String { mark.forkedFrom = from }
            if let model = payload["model"] as? String { mark.model = model }
            guard payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let t = info["total_token_usage"] as? [String: Any],
                  let at = (o["timestamp"] as? String).flatMap(WeightReader.parseISO)
            else { return }
            let totals = counts(t)
            if let from = mark.forkedFrom {
                if brought == nil { brought = lineage(from, base: base) }
                if brought!.contains(totals) { mark.codexTotals = totals; return }
                mark.forkedFrom = nil
                // Its first own count, when the other's lines stayed in the other's file.
                if mark.codexTotals == nil, let last = info["last_token_usage"] as? [String: Any] {
                    mark.codexTotals = zip(totals, counts(last)).map { max(0, $0 - $1) }
                }
            }
            let prev = mark.codexTotals ?? [0, 0, 0, 0]
            mark.codexTotals = totals
            let d = zip(totals, prev).map { max(0, $0 - $1) }
            // Codex counts what was read from the cache and what was written to it inside
            // input, and reasoning inside output; split back out, as Weight does.
            let w = Weight(input: max(0, d[0] - d[1] - d[3]), output: d[2], cacheWrite: d[3], cacheRead: d[1])
            guard !w.isEmpty else { return }
            body(Key(day: dayString(at), provider: "Codex", model: mark.model ?? "unknown", project: mark.project ?? ""), w, at)
        }
    }

    private static func counts(_ t: [String: Any]) -> [Int] {
        ["input_tokens", "cached_input_tokens", "output_tokens", "cache_write_input_tokens"].map { t[$0] as? Int ?? 0 }
    }

    /// Every total a session has written, and those it was forked from.
    private static func lineage(_ id: String, base: URL?, depth: Int = 0) -> Set<[Int]> {
        guard depth < 8, let f = WeightReader.rollout(id: id, base: base) else { return [] }
        var out = Set<[Int]>(), from: String?
        _ = lines(in: f, from: 0) { line in
            guard codexNeedles.dropFirst().contains(where: { line.range(of: $0) != nil }),
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let p = o["payload"] as? [String: Any] else { return }
            if from == nil, p["id"] as? String == id { from = p["forked_from_id"] as? String }
            if p["type"] as? String == "token_count", let t = (p["info"] as? [String: Any])?["total_token_usage"] as? [String: Any] { out.insert(counts(t)) }
        }
        return from.map { out.union(lineage($0, base: base, depth: depth + 1)) } ?? out
    }

    /// Once, for what was counted before: cache writes stood in the input as well, and a fork
    /// counted all that the session before it had spent once more. Reading everything again
    /// would lose the days whose logs are gone, so what was too much is taken off.
    private func mendCodex(_ files: [URL], base: URL? = nil) {
        let sep = "\u{1F}"
        func dry(_ b: inout Bucket) { b.input = max(0, b.input - b.cacheWrite) }
        // The agent stands second in both kinds of key.
        func codex(_ d: [String: Bucket]) -> [String] { d.keys.filter { $0.components(separatedBy: sep).dropFirst().first == "Codex" } }
        for k in codex(state.buckets) { dry(&state.buckets[k]!) }
        for k in codex(state.recent ?? [:]) { dry(&state.recent![k]!) }
        for f in files {
            guard let old = state.files[f.path], old.offset > 0, Self.isFork(f) else { continue }
            for (inherits, sign) in [(false, -1), (true, 1)] {
                var m = FileMark(offset: 0)
                Self.codex(f, mark: &m, inherits: inherits, upTo: old.offset, base: base) { key, w, at in
                    let k = Self.encode(key), slice = Self.sliceKey(at, key.provider, key.model, key.project, Self.sessionID(f))
                    state.buckets[k]?.shift(w, sign)
                    state.recent?[slice]?.shift(w, sign)
                }
                if inherits { state.files[f.path] = m }
            }
        }
        state.buckets = state.buckets.mapValues(\.notBelowNought)
        state.recent = state.recent?.mapValues(\.notBelowNought)
    }

    /// By its first line.
    private static func isFork(_ f: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: f) else { return false }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 1 << 16) else { return false }
        return head.prefix { $0 != UInt8(ascii: "\n") }.range(of: Data(#""forked_from_id":""#.utf8)) != nil
    }

    private func add(_ key: Key, _ w: Weight, at: Date, session: String) {
        state.buckets[Self.encode(key), default: Bucket()].add(w)
        let t = at.timeIntervalSince1970
        guard Date().timeIntervalSince1970 - t < Self.recentDays * 86400 else { return }
        state.recent?[Self.sliceKey(at, key.provider, key.model, key.project, session), default: Bucket()].add(w)
    }

    private static func sliceKey(_ at: Date, _ provider: String, _ model: String, _ project: String, _ session: String) -> String {
        let slot = String(Int(at.timeIntervalSince1970 / sliceLength) * Int(sliceLength))
        return [slot, provider, model, project, session].joined(separator: "\u{1F}")
    }

    /// The session a log belongs to: Claude names the file by it, or for a subagent the
    /// folder two above (`<session>/subagents/agent-….jsonl`); Codex ends the name with it.
    static func sessionID(_ file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        if name.hasPrefix("rollout-") { return String(name.suffix(36)) }
        let parts = file.pathComponents
        if let i = parts.lastIndex(of: "subagents"), i > 0 { return parts[i - 1] }
        return name
    }

    static func slices(_ recent: [String: Bucket]) -> [Slice] {
        recent.compactMap { k, b in
            let p = k.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 5, let t = Double(p[0]) else { return nil }
            return Slice(start: t, provider: p[1], model: p[2], project: p[3], session: p[4], bucket: b)
        }
    }

    /// Every Claude transcript and Codex rollout touched after `date`.
    static func logFiles(modifiedAfter date: Date) -> [(URL, String)] {
        var out: [(URL, String)] = []
        var seen = Set<String>()
        let fm = FileManager.default
        func walk(_ root: URL, provider: String, match: (URL) -> Bool) {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                        options: [.skipsHiddenFiles]) else { return }
            for case let f as URL in e where match(f) {
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                guard let m, m > date else { continue }
                let r = f.resolvingSymlinksInPath()
                if seen.insert(r.path).inserted { out.append((r, provider)) }
            }
        }
        for root in WeightReader.claudeRoots() {
            walk(root, provider: "Claude") { $0.pathExtension == "jsonl" }
        }
        walk(WeightReader.codexHome().appendingPathComponent("sessions"), provider: "Codex") {
            $0.pathExtension == "jsonl" && $0.lastPathComponent.hasPrefix("rollout-")
        }
        return out
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: Self.url),
              let s = try? JSONDecoder().decode(State.self, from: data), s.v == State.version else { return }
        state = s
        if state.renamed == nil { Self.rename(&state) }
        seen = Set(s.seen)
    }

    /// Names kept from before `projectName` saw through build folders. The path is gone,
    /// and reading the logs again would lose the days whose logs are. What the last days
    /// hold by session goes to the project that session worked in otherwise; the rest to
    /// no project, which is true and not a made-up name.
    static func rename(_ state: inout State) {
        let sep = "\u{1F}"
        func parts(_ k: String) -> [String] { k.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init) }
        func wrong(_ p: String) -> Bool { [".worktrees", ".open-next", ".next", ".build"].contains(p) || buildFolders.contains(p) }
        var homes: [String: [String: Int]] = [:]
        for (k, b) in state.recent ?? [:] {
            let p = parts(k)
            if p.count == 5, !p[3].isEmpty, !wrong(p[3]) { homes[p[4], default: [:]][p[3], default: 0] += b.weight.total }
        }
        for (k, b) in state.recent ?? [:] {
            var p = parts(k)
            guard p.count == 5, wrong(p[3]), let t = Double(p[0]) else { continue }
            let old = encode(Key(day: dayString(Date(timeIntervalSince1970: t)), provider: p[1], model: p[2], project: p[3]))
            let home = homes[p[4]]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
            p[3] = home
            state.recent?[k] = nil
            state.recent?[p.joined(separator: sep), default: Bucket()].add(b.weight)
            guard var day = state.buckets[old], !home.isEmpty else { continue }
            // Never more than the day has: the quarter hours may have been counted apart.
            let w = Weight(input: min(b.input, day.input), output: min(b.output, day.output),
                           cacheWrite: min(b.cacheWrite, day.cacheWrite), cacheRead: min(b.cacheRead, day.cacheRead))
            day.input -= w.input; day.output -= w.output; day.cacheWrite -= w.cacheWrite; day.cacheRead -= w.cacheRead
            state.buckets[old] = day == Bucket() ? nil : day
            var q = parts(old); q[3] = home
            state.buckets[q.joined(separator: sep), default: Bucket()].add(w)
        }
        for (k, b) in state.buckets {
            var p = parts(k)
            guard p.count == 4, wrong(p[3]) else { continue }
            p[3] = ""
            state.buckets[k] = nil
            state.buckets[p.joined(separator: sep), default: Bucket()].add(b.weight)
        }
        for (f, m) in state.files where m.project.map(wrong) == true { state.files[f]?.project = nil }
        state.renamed = true
    }

    private func save() {
        state.seen = Array(seen)
        guard let data = try? JSONEncoder().encode(state) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = Self.url.appendingPathExtension("tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? fm.replaceItemAt(Self.url, withItemAt: tmp)
        if !fm.fileExists(atPath: Self.url.path) { try? fm.moveItem(at: tmp, to: Self.url) }
    }

    /// Folders a build makes. Only as the end of a path: in the middle, "build" may be
    /// where somebody keeps projects.
    private static let buildFolders: Set<String> = ["build", "dist", "node_modules", "DerivedData"]

    /// The project a working directory belongs to. A worktree an agent made
    /// (`<repo>/.claude/worktrees/agent-…`, `<repo>/.worktrees/…`), a hidden folder
    /// (`<repo>/.open-next`) and a build folder are still that repo's work, so they
    /// are counted under the repo, not under a name nobody chose. One right in the
    /// home folder (`~/.claude`) belongs to no project and keeps its own name.
    static func projectName(_ cwd: String) -> String {
        var parts = cwd.split(separator: "/").map(String.init)
        let home = ["Users", "home", "Volumes"].contains(parts.first ?? "") ? 2 : 1
        if let i = parts.indices.first(where: { $0 > home && parts[$0].hasPrefix(".") }) { parts.removeSubrange(i...) }
        while parts.count > home + 1, let last = parts.last, buildFolders.contains(last) { parts.removeLast() }
        return parts.last ?? cwd
    }

    // MARK: - For the CLI

    static var summaryURL: URL { AgentBarHome.url("cost-summary.json") }

    /// The last five weeks of buckets with their dollars already worked out, for
    /// `agentbar usage`: one price table, here, rather than a second copy in the CLI
    /// that would drift the first time a price changes.
    static func writeSummary(_ buckets: [Key: Bucket], now: Date = Date()) {
        let cutoff = dayString(now.addingTimeInterval(-Double(horizonDays) * 86400))
        let rows: [[String: Any]] = buckets.filter { $0.key.day >= cutoff }
            .sorted { ($0.key.day, $0.key.provider, $0.key.model) < ($1.key.day, $1.key.provider, $1.key.model) }
            .map { k, b in
                let w = b.weight
                var row: [String: Any] = ["day": k.day, "provider": k.provider, "model": k.model, "project": k.project,
                                          "tokens": w.total, "cacheRead": w.cacheRead, "cost": NSNull()]
                if let c = ModelPrices.cost(model: k.model, w) { row["cost"] = (c * 10000).rounded() / 10000 }
                return row
            }
        let body: [String: Any] = ["v": 1, "ts": Int(now.timeIntervalSince1970 * 1000), "today": dayString(now), "rows": rows]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: summaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = summaryURL.appendingPathExtension("tmp")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? fm.replaceItemAt(summaryURL, withItemAt: tmp)
        if !fm.fileExists(atPath: summaryURL.path) { try? fm.moveItem(at: tmp, to: summaryURL) }
    }

    // MARK: - Helpers

    static func encode(_ k: Key) -> String { [k.day, k.provider, k.model, k.project].joined(separator: "\u{1F}") }

    static func decode(_ buckets: [String: Bucket]) -> [Key: Bucket] {
        var out: [Key: Bucket] = [:]
        for (s, b) in buckets {
            let p = s.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 4 else { continue }
            out[Key(day: p[0], provider: p[1], model: p[2], project: p[3])] = b
        }
        return out
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func dayString(_ d: Date) -> String { dayFormatter.string(from: d) }
    static func day(_ s: String) -> Date? { dayFormatter.date(from: s) }

    /// FNV-1a, stable across launches (Swift's `Hasher` is seeded per process).
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return h
    }

    // MARK: - Test seam

    /// Runs a pass over explicit files into a fresh state; tests only.
    static func scanForTest(claude: [URL] = [], codex: [URL] = [], base: URL? = nil) -> [Key: Bucket] {
        let l = CostLedger()
        for f in claude { var m = FileMark(offset: 0); _ = l.readClaude(f, mark: &m) }
        for f in codex { var m = FileMark(offset: 0); _ = l.readCodex(f, mark: &m, base: base) }
        return decode(l.state.buckets)
    }

    /// What a state kept from before, its ids seen, becomes with these logs on disk.
    static func hoursForTest(_ s: State, claude: [URL]) -> State {
        let l = CostLedger()
        l.state = s; l.seen = Set(s.seen)
        l.addHours(claude)
        return l.state
    }

    /// A state from before `mendCodex`, as it is after it.
    static func mendForTest(_ s: State, codex: [URL], base: URL) -> State {
        let l = CostLedger()
        l.state = s
        l.mendCodex(codex, base: base)
        return l.state
    }

    static func slicesForTest(claude: [URL]) -> [Slice] {
        let l = CostLedger()
        l.state.recent = [:]
        for f in claude { var m = FileMark(offset: 0); _ = l.readClaude(f, mark: &m) }
        return slices(l.state.recent ?? [:])
    }
}

/// Questions the report asks of the buckets. Pure, so it can be tested without logs.
struct CostSummary: Equatable {
    /// `unpriced`: those of its tokens that no known price covers, so not in `cost`.
    struct Day: Equatable { var day: String; var cost: Double; var tokens: Int; var unpriced = 0; var spent: String { CostSummary.spent(cost, tokens, unpriced: unpriced) } }
    struct Rank: Equatable { var name: String; var cost: Double; var tokens: Int; var unpriced = 0; var spent: String { CostSummary.spent(cost, tokens, unpriced: unpriced) } }

    var cost: Double = 0
    var tokens = 0
    /// Tokens from models `ModelPrices` does not know: counted, never priced.
    var unpricedTokens = 0
    var days: [Day] = []
    var models: [Rank] = []
    var projects: [Rank] = []
    var providers: [Rank] = []

    var hasData: Bool { tokens > 0 }
    var spent: String { Self.spent(cost, tokens, unpriced: unpricedTokens) }
    /// Dollars, or nil when no token of it has a known price.
    var knownCost: Double? { tokens > 0 && unpricedTokens >= tokens ? nil : cost }

    /// A sum that leaves nothing out in silence: "$12.40", "over $12.40" where some
    /// tokens have no known price, "3.4M tokens" where none has.
    static func spent(_ cost: Double, _ tokens: Int, unpriced: Int) -> String {
        guard unpriced > 0 else { return dollars(cost) }
        return unpriced >= tokens || cost < 0.005 ? "\(UsageCenter.compact(tokens)) tokens" : "over \(dollars(cost))"
    }

    /// Days something was used on.
    var activeDays: Int { days.filter { $0.tokens > 0 }.count }

    /// Dollars for a list whose rows add up to `total`: whole cents, the odd ones going to
    /// the rows that rounding took most from.
    static func settled(_ v: [Double], to total: Double) -> [Double] {
        let raw = v.reduce(0, +), cents = Int((total * 100).rounded())
        guard raw > 0 else { return v.map { _ in 0 } }
        let exact = v.map { $0 / raw * Double(cents) }
        var whole = exact.map { Int($0) }
        let order = exact.indices.sorted { (exact[$0] - Double(whole[$0]), $1) > (exact[$1] - Double(whole[$1]), $0) }
        for i in order.prefix(max(0, cents - whole.reduce(0, +))) { whole[i] += 1 }
        return whole.map { Double($0) / 100 }
    }

    /// Everything since 1 January, for the year in Your Day.
    static func year(_ buckets: [CostLedger.Key: CostLedger.Bucket], now: Date = Date(), calendar: Calendar = .current) -> CostSummary {
        make(buckets, days: calendar.ordinality(of: .day, in: .year, for: now) ?? 1, now: now, calendar: calendar)
    }

    /// Every day from the one holding `from` to the one holding `to`.
    static func make(_ buckets: [CostLedger.Key: CostLedger.Bucket], from: Date, to: Date, calendar: Calendar = .current) -> CostSummary {
        let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to)).day ?? 0
        return make(buckets, days: max(0, n) + 1, now: to, calendar: calendar)
    }

    /// `provider` nil is every provider. `days` counts today, so 30 is today and the 29 before.
    ///
    /// Dollars are whole cents from here on, so every surface shows the same ones: a day has
    /// one figure in every span, a span is the sum of its days, a list adds up to its span.
    static func make(_ buckets: [CostLedger.Key: CostLedger.Bucket], provider: String? = nil,
                     days: Int, now: Date = Date(), calendar: Calendar = .current) -> CostSummary {
        let start = calendar.startOfDay(for: now)
        let dayKeys: [String] = (0..<days).reversed().compactMap {
            calendar.date(byAdding: .day, value: -$0, to: start).map(CostLedger.dayString)
        }
        let wanted = Set(dayKeys)
        var s = CostSummary()
        typealias Sum = (cost: Double, tokens: Int, unpriced: Int)
        var perDay: [String: Sum] = [:]
        var models: [String: Sum] = [:]
        var projects: [String: Sum] = [:]
        var providers: [String: Sum] = [:]
        for (k, b) in buckets where wanted.contains(k.day) && (provider == nil || k.provider == provider) {
            let w = b.weight
            let tokens = w.total
            let cost = ModelPrices.cost(model: k.model, w)
            let c = cost ?? 0, unpriced = cost == nil ? tokens : 0
            func add(_ d: inout [String: Sum], _ key: String) {
                let old = d[key] ?? (0, 0, 0)
                d[key] = (old.cost + c, old.tokens + tokens, old.unpriced + unpriced)
            }
            s.tokens += tokens
            s.unpricedTokens += unpriced
            add(&perDay, k.day)
            add(&models, k.model)
            add(&projects, k.project.isEmpty ? "elsewhere" : k.project)
            add(&providers, k.provider)
        }
        s.days = dayKeys.map { Day(day: $0, cost: ((perDay[$0]?.cost ?? 0) * 100).rounded() / 100, tokens: perDay[$0]?.tokens ?? 0, unpriced: perDay[$0]?.unpriced ?? 0) }
        s.cost = (s.days.reduce(0) { $0 + $1.cost } * 100).rounded() / 100
        // By dollars only where every token has them, or the unpriced would come last
        // however much they were.
        let priced = s.unpricedTokens == 0
        func ranked(_ d: [String: Sum]) -> [Rank] {
            var r = d.map { Rank(name: $0.key, cost: $0.value.cost, tokens: $0.value.tokens, unpriced: $0.value.unpriced) }
                .sorted { priced ? ($0.cost, $0.tokens, $1.name) > ($1.cost, $1.tokens, $0.name) : ($0.tokens, $0.cost, $1.name) > ($1.tokens, $1.cost, $0.name) }
            for (i, c) in settled(r.map(\.cost), to: s.cost).enumerated() { r[i].cost = c }
            return r
        }
        s.models = ranked(models)
        s.projects = ranked(projects)
        s.providers = ranked(providers)
        return s
    }

    static func dollars(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.maximumFractionDigits = v >= 100 ? 0 : 2
        f.minimumFractionDigits = v >= 100 ? 0 : 2
        return "$" + (f.string(from: NSNumber(value: v)) ?? String(format: "%.2f", v))
    }
}

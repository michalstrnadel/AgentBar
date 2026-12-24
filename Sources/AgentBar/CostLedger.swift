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
    /// Days older than this are dropped from the buckets.
    static let keepDays = 400

    struct Key: Hashable, Codable {
        var day: String        // yyyy-MM-dd, local time
        var provider: String   // "Claude" | "Codex"
        var model: String
        var project: String
    }

    struct Bucket: Codable, Equatable {
        var input = 0, output = 0, cacheWrite = 0, cacheRead = 0
        var weight: Weight { Weight(input: input, output: output, cacheWrite: cacheWrite, cacheRead: cacheRead) }
        mutating func add(_ w: Weight) {
            input += w.input; output += w.output; cacheWrite += w.cacheWrite; cacheRead += w.cacheRead
        }
    }

    /// Where a file was left. Codex reports running totals, so the last totals seen
    /// are kept to turn the next one into what was spent since.
    struct FileMark: Codable, Equatable {
        var offset: UInt64
        var model: String?
        var project: String?
        var codexTotals: [Int]?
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
            if !self.loaded { self.load(); self.loaded = true }
            let changed = self.pass()
            if changed { self.save() }
            if changed || !FileManager.default.fileExists(atPath: Self.summaryURL.path) {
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
        let old = now.timeIntervalSince1970 - Self.recentDays * 86400
        state.recent = state.recent?.filter { (Double($0.key.prefix { $0 != "\u{1F}" }) ?? 0) >= old }
        var live = Set<String>()
        for (file, provider) in Self.logFiles(modifiedAfter: horizon) {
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
        // Forget files that left the horizon so the state does not grow forever;
        // what they spent stays in the buckets.
        let before = state.files.count
        state.files = state.files.filter { live.contains($0.key) }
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
    static func lines(in file: URL, from offset: UInt64, _ body: (Data) -> Void) -> UInt64 {
        guard let h = try? FileHandle(forReadingFrom: file) else { return offset }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        var consumed = offset
        var carry = Data()
        let newline = UInt8(ascii: "\n")
        while true {
            let more: Bool = autoreleasepool {
                guard let chunk = try? h.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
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

    private func readClaude(_ file: URL, mark: inout FileMark) -> Bool {
        var changed = false
        let session = Self.sessionID(file)
        mark.offset = Self.lines(in: file, from: mark.offset) { line in
            guard line.range(of: Self.needleAssistant) != nil, let u = Self.usageObject(line),
                  let at = Self.field(line, #""timestamp":""#, last: true).flatMap(WeightReader.parseISO)
            else { return }
            let w = Weight(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                           cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0,
                           cacheRead: u["cache_read_input_tokens"] as? Int ?? 0)
            let model = Self.field(line, #""model":""#) ?? "unknown"
            guard model != "<synthetic>", !w.isEmpty else { return }
            if let id = Self.field(line, #""id":""#, after: #""message":{"#) {
                let h = Self.hash(id + "|" + (Self.field(line, #""requestId":""#, last: true) ?? ""))
                guard seen.insert(h).inserted else { return }
            }
            let project = Self.field(line, #""cwd":""#, last: true).map(Self.projectName) ?? mark.project ?? ""
            mark.project = project
            add(Key(day: Self.dayString(at), provider: "Claude", model: model, project: project), w, at: at, session: session)
            changed = true
        }
        return changed
    }

    private static let codexNeedles = ["turn_context", "session_meta", "token_count"].map { Data($0.utf8) }

    private func readCodex(_ file: URL, mark: inout FileMark) -> Bool {
        var changed = false
        let session = Self.sessionID(file)
        mark.offset = Self.lines(in: file, from: mark.offset) { line in
            guard Self.codexNeedles.contains(where: { line.range(of: $0) != nil }),
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = o["payload"] as? [String: Any]
            else { return }
            if let cwd = payload["cwd"] as? String { mark.project = Self.projectName(cwd) }
            if let model = payload["model"] as? String { mark.model = model }
            guard payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let t = info["total_token_usage"] as? [String: Any],
                  let at = (o["timestamp"] as? String).flatMap(WeightReader.parseISO)
            else { return }
            let totals = [t["input_tokens"] as? Int ?? 0, t["cached_input_tokens"] as? Int ?? 0,
                          t["output_tokens"] as? Int ?? 0, t["cache_write_input_tokens"] as? Int ?? 0]
            let prev = mark.codexTotals ?? [0, 0, 0, 0]
            mark.codexTotals = totals
            let d = zip(totals, prev).map { max(0, $0 - $1) }
            // Codex counts cached input inside input; split it back out, as Weight does.
            let w = Weight(input: max(0, d[0] - d[1]), output: d[2], cacheWrite: d[3], cacheRead: d[1])
            guard !w.isEmpty else { return }
            add(Key(day: Self.dayString(at), provider: "Codex", model: mark.model ?? "unknown",
                    project: mark.project ?? ""), w, at: at, session: session)
            changed = true
        }
        return changed
    }

    private func add(_ key: Key, _ w: Weight, at: Date, session: String) {
        state.buckets[Self.encode(key), default: Bucket()].add(w)
        let t = at.timeIntervalSince1970
        guard Date().timeIntervalSince1970 - t < Self.recentDays * 86400 else { return }
        let slot = String(Int(t / Self.sliceLength) * Int(Self.sliceLength))
        state.recent?[[slot, key.provider, key.model, key.project, session].joined(separator: "\u{1F}"), default: Bucket()].add(w)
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
        seen = Set(s.seen)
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

    /// The project a working directory belongs to. A worktree an agent made for a
    /// subagent (`<repo>/.claude/worktrees/agent-…`) is still that repo's work, so it
    /// is counted under the repo, not under a name nobody chose.
    static func projectName(_ cwd: String) -> String {
        for marker in ["/.claude/worktrees/", "/.worktrees/", "/.git/worktrees/"] {
            if let r = cwd.range(of: marker) {
                return URL(fileURLWithPath: String(cwd[..<r.lowerBound])).lastPathComponent
            }
        }
        return URL(fileURLWithPath: cwd).lastPathComponent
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
    static func scanForTest(claude: [URL] = [], codex: [URL] = []) -> [Key: Bucket] {
        let l = CostLedger()
        for f in claude { var m = FileMark(offset: 0); _ = l.readClaude(f, mark: &m) }
        for f in codex { var m = FileMark(offset: 0); _ = l.readCodex(f, mark: &m) }
        return decode(l.state.buckets)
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
    struct Day: Equatable { var day: String; var cost: Double; var tokens: Int }
    struct Rank: Equatable { var name: String; var cost: Double; var tokens: Int }

    var cost: Double = 0
    var tokens = 0
    /// Tokens from models `ModelPrices` does not know: counted, never priced.
    var unpricedTokens = 0
    var days: [Day] = []
    var models: [Rank] = []
    var projects: [Rank] = []

    var hasData: Bool { tokens > 0 }

    /// `provider` nil is every provider. `days` counts today, so 30 is today and the 29 before.
    static func make(_ buckets: [CostLedger.Key: CostLedger.Bucket], provider: String? = nil,
                     days: Int, now: Date = Date(), calendar: Calendar = .current) -> CostSummary {
        let start = calendar.startOfDay(for: now)
        let dayKeys: [String] = (0..<days).reversed().compactMap {
            calendar.date(byAdding: .day, value: -$0, to: start).map(CostLedger.dayString)
        }
        let wanted = Set(dayKeys)
        var s = CostSummary()
        var perDay: [String: (Double, Int)] = [:]
        var models: [String: (Double, Int)] = [:]
        var projects: [String: (Double, Int)] = [:]
        for (k, b) in buckets where wanted.contains(k.day) && (provider == nil || k.provider == provider) {
            let w = b.weight
            let tokens = w.total
            let cost = ModelPrices.cost(model: k.model, w)
            if cost == nil { s.unpricedTokens += tokens }
            let c = cost ?? 0
            s.cost += c
            s.tokens += tokens
            perDay[k.day, default: (0, 0)].0 += c; perDay[k.day, default: (0, 0)].1 += tokens
            models[k.model, default: (0, 0)].0 += c; models[k.model, default: (0, 0)].1 += tokens
            let p = k.project.isEmpty ? "elsewhere" : k.project
            projects[p, default: (0, 0)].0 += c; projects[p, default: (0, 0)].1 += tokens
        }
        s.days = dayKeys.map { Day(day: $0, cost: perDay[$0]?.0 ?? 0, tokens: perDay[$0]?.1 ?? 0) }
        func ranked(_ d: [String: (Double, Int)]) -> [Rank] {
            d.map { Rank(name: $0.key, cost: $0.value.0, tokens: $0.value.1) }
                .sorted { ($0.cost, $0.tokens) > ($1.cost, $1.tokens) }
        }
        s.models = ranked(models)
        s.projects = ranked(projects)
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

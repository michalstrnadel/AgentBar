import Foundation

/// The quota windows over time: one sample whenever a window's percentage moved,
/// or every ten minutes while it holds, five weeks of them in
/// `~/.agentbar/usage-history.jsonl` and the older ones in the archive (`Archive`). It is what lets the report draw how a window
/// burned down against an even pace, and what the menu's meters cannot show: the
/// windows that already reset.
///
/// Percentages and reset times only — the same facts `usage.json` holds, nothing
/// about what was asked.
final class UsageHistory {
    static let shared = UsageHistory()

    struct Sample: Codable, Equatable {
        var t: Double          // seconds since 1970
        var p: String          // provider
        var w: String          // window name
        var u: Double          // used percent
        var r: Double?         // resets at
    }

    static let keepDays = 35
    static let heartbeat: TimeInterval = 600

    /// `record` runs on the usage queue and the report reads on the main thread.
    private let lock = NSLock()
    private var last: [String: Sample] = [:]
    private var cache: [Sample]?
    var url: URL { AgentBarHome.url("usage-history.jsonl") }

    /// Called after every usage refresh; writes only what changed.
    func record(_ readings: [UsageCenter.Reading], now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        _ = loadLocked(now: now)
        var fresh: [Sample] = []
        for r in readings where !r.isStale(now: now) {
            for w in r.windows where !w.expired(now: now) {
                let s = Sample(t: now.timeIntervalSince1970, p: r.provider, w: w.name,
                               u: (w.usedPercent * 10).rounded() / 10, r: w.resetsAt?.timeIntervalSince1970)
                if Self.worthKeeping(s, after: last[s.p + "|" + s.w]) {
                    fresh.append(s)
                    last[s.p + "|" + s.w] = s
                }
            }
        }
        guard !fresh.isEmpty else { return }
        append(fresh)
        cache?.append(contentsOf: fresh)
    }

    static func worthKeeping(_ s: Sample, after prev: Sample?) -> Bool {
        guard let prev else { return true }
        return prev.u != s.u || prev.r != s.r || s.t - prev.t >= heartbeat
    }

    /// Samples for one window, oldest first.
    func samples(provider: String, window: String, since: Date) -> [Sample] {
        all().filter { $0.p == provider && $0.w == window && $0.t >= since.timeIntervalSince1970 }
    }

    func all(now: Date = Date()) -> [Sample] {
        lock.lock(); defer { lock.unlock() }
        return loadLocked(now: now)
    }

    private func loadLocked(now: Date) -> [Sample] {
        if let cache { return cache }
        let cutoff = now.addingTimeInterval(-Double(Self.keepDays) * 86400).timeIntervalSince1970
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let decoder = JSONDecoder()
        let lines = text.split(separator: "\n")
        let all = lines.compactMap { l in (try? decoder.decode(Sample.self, from: Data(l.utf8))).map { (line: l, sample: $0) } }
        let kept = all.map(\.sample).filter { $0.t >= cutoff }
        // Shortened once per launch so the file never outgrows its five weeks.
        if kept.count < lines.count, Archive.add(all.filter { $0.sample.t < cutoff }.map { .init(ts: $0.sample.t, bytes: Data($0.line.utf8)) }, of: url, now: now.timeIntervalSince1970) {
            rewrite(kept)
        }
        cache = kept
        for s in kept { last[s.p + "|" + s.w] = s }
        return kept
    }

    private func append(_ samples: [Sample]) {
        let enc = JSONEncoder()
        let lines = samples.compactMap { try? enc.encode($0) }.map { String(decoding: $0, as: UTF8.self) + "\n" }
        let data = Data(lines.joined().utf8)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
            return
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data)
    }

    private func rewrite(_ samples: [Sample]) {
        let enc = JSONEncoder()
        let body = samples.compactMap { try? enc.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            .joined(separator: "\n")
        let fm = FileManager.default
        let tmp = url.appendingPathExtension("tmp")
        guard fm.createFile(atPath: tmp.path, contents: Data((body.isEmpty ? "" : body + "\n").utf8),
                            attributes: [.posixPermissions: 0o600]) else { return }
        _ = try? fm.replaceItemAt(url, withItemAt: tmp)
    }
}

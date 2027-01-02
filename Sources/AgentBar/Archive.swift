import Foundation

/// What the journals no longer hold, kept: `archive/history-2026.jsonl` and its like.
///
/// `history.jsonl`, `decisions.jsonl`, `usage-history.jsonl` and `awake.jsonl` are read whole
/// again and again, so each stays short. What falls off one is not deleted but moved here
/// first, line for line, by the year it happened in. Nothing on screen waits for these files:
/// an export, a search and a person read them.
///
/// Everything stays unless the person asks for less (`Keep`). What is added up by day
/// (`days.jsonl`, `cost.json`, `commits.json`) is no part of that and always stays.
enum Archive {
    struct Line: Equatable { var ts: TimeInterval; var bytes: Data }

    static let journals = ["history", "decisions", "usage-history", "awake"]
    private static let lock = NSLock()

    /// Beside the journal, so a test's or a second copy's stays with it.
    static func folder(of journal: URL) -> URL { journal.deletingLastPathComponent().appendingPathComponent("archive", isDirectory: true) }
    private static func stem(_ journal: URL) -> String { journal.deletingPathExtension().lastPathComponent }

    static func files(of journal: URL) -> [URL] {
        let n = stem(journal)
        return ((try? FileManager.default.contentsOfDirectory(at: folder(of: journal), includingPropertiesForKeys: nil)) ?? [])
            .filter { f in
                let s = f.deletingPathExtension().lastPathComponent
                return f.pathExtension == "jsonl" && s.hasPrefix(n + "-") && s.dropFirst(n.count + 1).allSatisfy(\.isNumber)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Adds the lines. False when one could not be written: then the journal has to keep them.
    /// A line older than what the person keeps is not written, and that is no failure.
    static func add(_ lines: [Line], of journal: URL, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        let edge = Keep.edge(in: journal.deletingLastPathComponent(), now: now)
        let lines = lines.filter { $0.ts >= edge }
        guard !lines.isEmpty else { return true }
        lock.lock(); defer { lock.unlock() }
        let dir = folder(of: journal), fm = FileManager.default
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return false }
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let years = Dictionary(grouping: lines) { utc.component(.year, from: Date(timeIntervalSince1970: $0.ts)) }
        for (year, l) in years.sorted(by: { $0.key < $1.key }) {
            let f = dir.appendingPathComponent(String(format: "%@-%04d.jsonl", stem(journal), year))
            let fd = Darwin.open(f.path, O_RDWR | O_APPEND | O_CREAT, 0o600)
            guard fd >= 0 else { return false }
            let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                var out = Data()
                // A line torn by a crash must not swallow the one after it.
                let end = try h.seekToEnd()
                if end > 0 { try h.seek(toOffset: end - 1); if try h.read(upToCount: 1) != Data([0x0A]) { out.append(0x0A) } }
                for x in l { out.append(x.bytes); out.append(0x0A) }
                try h.write(contentsOf: out)
                try h.synchronize()
            } catch { return false }
        }
        return true
    }

    /// Every line, by year and then as written, each once: moved twice, after a crash between
    /// the writing here and the shortening there, it is still one.
    static func lines(of journal: URL) -> [Data] {
        var seen = Set<Data>(), out: [Data] = []
        for f in files(of: journal) {
            guard let d = try? Data(contentsOf: f) else { continue }
            for l in d.split(separator: 0x0A) where seen.insert(Data(l)).inserted { out.append(Data(l)) }
        }
        return out
    }

    static func forget(_ journal: URL) {
        lock.lock(); defer { lock.unlock() }
        for f in files(of: journal) { try? FileManager.default.removeItem(at: f) }
    }

    /// Takes out what is older than the person wants to keep. Does nothing while that is everything.
    static func trim(in base: URL = AgentBarHome.root(), now: TimeInterval = Date().timeIntervalSince1970) {
        let edge = Keep.edge(in: base, now: now)
        guard edge > -.infinity else { return }
        lock.lock(); defer { lock.unlock() }
        for j in journals {
            for f in files(of: base.appendingPathComponent(j + ".jsonl")) {
                guard let d = try? Data(contentsOf: f) else { continue }
                let all = d.split(separator: 0x0A)
                // A line that says no time cannot be too old.
                let kept = all.filter { (when(Data($0), of: j) ?? .infinity) >= edge }
                guard kept.count != all.count else { continue }
                if kept.isEmpty { try? FileManager.default.removeItem(at: f); continue }
                try? Data(kept.joined(separator: [0x0A]) + [0x0A]).write(to: f, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
            }
        }
    }

    /// When the line of a journal happened.
    static func when(_ line: Data, of journal: String) -> TimeInterval? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        let key = ["history": "endedAt", "decisions": "ts", "usage-history": "t", "awake": "end"][journal] ?? "ts"
        return (o[key] as? NSNumber)?.doubleValue
    }
}

/// How long the archive goes back: `keep.json`, `{"days":365}`. No file, and no number in
/// it, is everything. A file and not a default, so that the command line keeps to it too.
enum Keep {
    static let choices: [(name: String, days: Int?)] = [("Everything", nil), ("One year", 365), ("90 days", 90), ("30 days", 30)]

    static func days(in base: URL = AgentBarHome.root()) -> Int? {
        guard let d = try? Data(contentsOf: base.appendingPathComponent("keep.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = (o["days"] as? NSNumber)?.intValue, n > 0 else { return nil }
        // The journals hold thirty days themselves; less than that is not on offer.
        return max(30, n)
    }
    static func set(_ days: Int?, in base: URL = AgentBarHome.root()) {
        let f = base.appendingPathComponent("keep.json")
        guard let days else { try? FileManager.default.removeItem(at: f); return }
        try? Data("{\"days\":\(days)}\n".utf8).write(to: f, options: .atomic)
    }
    static func edge(in base: URL, now: TimeInterval) -> TimeInterval { days(in: base).map { now - Double($0) * 86_400 } ?? -.infinity }
}

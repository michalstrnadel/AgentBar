import Foundation

/// The app's side of rewind. It owns no snapshot logic: every question goes to the
/// engine the hooks use (`hooks/snapshot.js`, `docs/protocol.md` "snapshots/"), so
/// what the island says, what `agentbar rewind` does and what the hooks recorded
/// cannot drift apart. Calls run a short-lived `node`, off the main queue.
enum Rewind {
    /// What a session's row shows: whether the project has points at all, when the
    /// last one was taken, and what changed since this session's turn began.
    struct Status: Equatable {
        var isProtected: Bool
        var lastPoint: Date?
        var files = 0, added = 0, removed = 0
    }

    /// Which session's project a Rewind page is about: a live row's, or one that
    /// has ended (its Session page).
    struct Target: Equatable {
        var id: String
        var cwd: String
        var project: String
    }

    struct Point: Equatable {
        var id: String
        var date: Date
        var reason: String
        var session: String
        var agent: String
        var cmd: String
        var files: Int, added: Int, removed: Int

        /// A short id people can type: `agentbar rewind 3f2a1b9c`.
        var short: String { String(id.prefix(8)) }
        /// The plain name of why the point exists.
        var why: String {
            switch reason {
            case "turn": return "Turn started"
            case "pre-shell": return "Before a command"
            case "before-rewind": return "Before a rewind"
            default: return reason.isEmpty ? "Point" : reason
            }
        }
    }

    struct Outcome {
        var ok: Bool
        var error: String?
        var restored: [String] = [], removed: [String] = [], refused: [String] = [], shared: [String] = []
        var sessions: [(id: String, agent: String, files: Int)] = []
        var notUndone: [(cmd: String, hint: String)] = []
        var before: String?
        var working: Int = 0
        var notCovered = ""
        var files: Int { restored.count + removed.count }
    }

    // MARK: - The engine

    static var engine: URL { HookInstaller.installedHooks.appendingPathComponent("snapshot.js") }

    /// The engine's one line of JSON for `args`, or nil when node or the engine is
    /// missing, or the call ran past `timeout`.
    /// `quietly` runs it at the system's background priority, disk included.
    static func call(_ args: [String], timeout: TimeInterval, quietly: Bool = false) -> [String: Any]? {
        guard let node = HookInstaller.resolvedNode,
              FileManager.default.fileExists(atPath: engine.path),
              let out = WorkDiff.run(quietly ? "/usr/sbin/taskpolicy" : node,
                                     (quietly ? ["-b", node] : []) + [engine.path] + args, in: NSHomeDirectory(),
                                     timeout: timeout, anyExit: true),
              let line = out.split(separator: "\n").last,
              let data = line.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return o
    }

    static func status(cwd: String, session: String) -> Status? {
        guard !cwd.isEmpty, let o = call(["changes", cwd, session], timeout: 6) else { return nil }
        guard o["protected"] as? Bool == true else { return Status(isProtected: false) }
        let last = (o["lastTs"] as? NSNumber)?.doubleValue ?? 0
        return Status(isProtected: true, lastPoint: last > 0 ? Date(timeIntervalSince1970: last / 1000) : nil,
                      files: int(o["files"]), added: int(o["added"]), removed: int(o["removed"]))
    }

    static func points(cwd: String) -> [Point] {
        guard let o = call(["points", cwd], timeout: 10), let list = o["points"] as? [[String: Any]] else { return [] }
        return list.compactMap(point)
    }

    static func restore(cwd: String, to: String, dryRun: Bool, onlySession: String? = nil,
                        force: Bool = false, via: String = "app") -> Outcome {
        var opts: [String: Any] = ["to": to, "dryRun": dryRun, "force": force, "via": via]
        if let onlySession { opts["onlySession"] = onlySession }
        guard let json = try? JSONSerialization.data(withJSONObject: opts),
              let o = call(["restore", cwd, String(decoding: json, as: UTF8.self)], timeout: 120)
        else { return Outcome(ok: false, error: "The rewind engine did not answer (is node installed?).") }
        return outcome(o)
    }

    /// Cleans the backups of every project (`docs/protocol.md`, "Retention"). True
    /// when it got through; false when it ran out of time or did not answer.
    static func clean() -> Bool {
        let o = call(["clean"], timeout: 45 * 60, quietly: true)
        return o?["ok"] as? Bool == true && o?["done"] as? Bool == true
    }

    /// " Backups take 3.2 GB.", as the last cleaning measured it; "" before the first.
    static func takes(base: URL = AgentBarHome.root()) -> String {
        counted(base: base).map { " Backups take \(size($0.bytes))." } ?? ""
    }

    /// What the backups took of the disk at the last cleaning, and when (seconds) that was.
    static func counted(base: URL = AgentBarHome.root()) -> (bytes: Double, at: Double?)? {
        guard let d = try? Data(contentsOf: base.appendingPathComponent("snapshots/.clean.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let bytes = (o["bytes"] as? NSNumber)?.doubleValue, bytes > 0 else { return nil }
        return (bytes, (o["ts"] as? NSNumber).map { $0.doubleValue / 1000 })
    }

    /// The CLI's `gigabytes`, so the two say the same.
    static func size(_ bytes: Double) -> String {
        bytes >= 1e9 ? String(format: "%.1f GB", bytes / 1e9) : "\(Int((bytes / 1e6).rounded())) MB"
    }

    // MARK: - Parsing (pure)

    static func point(_ p: [String: Any]) -> Point? {
        guard let id = p["id"] as? String, !id.isEmpty else { return nil }
        let ts = (p["ts"] as? NSNumber)?.doubleValue ?? 0
        return Point(id: id, date: Date(timeIntervalSince1970: ts / 1000), reason: p["reason"] as? String ?? "",
                     session: p["session"] as? String ?? "", agent: p["agent"] as? String ?? "",
                     cmd: p["cmd"] as? String ?? "", files: int(p["files"]), added: int(p["added"]),
                     removed: int(p["removed"]))
    }

    static func outcome(_ o: [String: Any]) -> Outcome {
        var r = Outcome(ok: o["ok"] as? Bool == true, error: o["error"] as? String)
        r.restored = o["restored"] as? [String] ?? []
        r.removed = o["removed"] as? [String] ?? []
        r.refused = o["refused"] as? [String] ?? []
        r.shared = o["shared"] as? [String] ?? []
        r.sessions = (o["sessions"] as? [[String: Any]] ?? []).map {
            ($0["id"] as? String ?? "", $0["agent"] as? String ?? "", int($0["files"]))
        }
        r.notUndone = (o["notUndone"] as? [[String: Any]] ?? []).map {
            ($0["cmd"] as? String ?? "", $0["hint"] as? String ?? "")
        }
        r.before = o["before"] as? String
        r.working = (o["working"] as? [Any])?.count ?? 0
        r.notCovered = o["notCovered"] as? String ?? ""
        return r
    }

    private static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    // MARK: - Words

    /// "2 min" — how long ago the last point was taken, for the hero row's `↺`.
    static func age(_ d: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(d)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h" }
        return "\(s / 86400) d"
    }

    /// "2 min ago" / "just now", for sentences.
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let a = age(d, now: now)
        return a == "just now" ? a : a + " ago"
    }

    /// "+320 −80" — what changed this turn, or nil when nothing did.
    static func delta(_ s: Status) -> String? {
        guard s.files > 0 else { return nil }
        return "+\(s.added) −\(s.removed)"
    }
}

/// The hero row's rewind line, kept fresh without a `node` per redraw: a status is
/// fetched at most every few seconds per session, off the main queue, and a change
/// posts `didChange` so the island rebuilds once.
final class RewindStatusCache {
    static let shared = RewindStatusCache()
    static let didChange = Notification.Name("AgentBarRewindStatusDidChange")

    private var entries: [String: (status: Rewind.Status, at: Date)] = [:]
    private var inFlight = Set<String>()
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "agentbar.rewind-status", qos: .utility)
    /// While the session works, every 5 s; once it rests, every minute.
    private static let busyEvery: TimeInterval = 5, restEvery: TimeInterval = 60

    /// The last status known for `s`, asking for a newer one when it is due.
    func status(for s: Session) -> Rewind.Status? {
        guard s.entrypoint != "cloud", !s.cwd.isEmpty, !s.id.isEmpty else { return nil }
        lock.lock()
        let entry = entries[s.id]
        let due = entry.map { Date().timeIntervalSince($0.at) > (s.state.isWorking ? Self.busyEvery : Self.restEvery) } ?? true
        let go = due && !inFlight.contains(s.id)
        if go { inFlight.insert(s.id) }
        lock.unlock()
        if go {
            let id = s.id, cwd = s.cwd
            queue.async { [weak self] in
                let fresh = Rewind.status(cwd: cwd, session: id)
                guard let self else { return }
                self.lock.lock()
                self.inFlight.remove(id)
                let changed = fresh != nil && fresh != self.entries[id]?.status
                if let fresh { self.entries[id] = (fresh, Date()) }
                self.lock.unlock()
                if changed { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) } }
            }
        }
        return entry?.status
    }

    /// A status known without asking the engine: the render harness
    /// (`Scripts/dev/render-rewind.swift`) draws a row before any fetch could land.
    func prime(_ sessionID: String, _ status: Rewind.Status) {
        lock.lock(); entries[sessionID] = (status, Date()); lock.unlock()
    }

    /// After a rewind the numbers are stale at once.
    func invalidate() {
        lock.lock(); entries.removeAll(); lock.unlock()
    }
}

/// Once a day the engine cleans the backups (`snapshot.js clean`), at background
/// priority. Never in a hook. A run that did not get through goes on an hour later.
enum RewindHousekeeping {
    private static var timer: Timer?
    private static var running = false
    private static let lastKey = "rewindLastClean"

    static func start() {
        excludeFromBackups()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in cleanIfDue() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { cleanIfDue() }
    }

    private static func cleanIfDue() {
        let last = UserDefaults.standard.double(forKey: lastKey)
        guard !running, Date().timeIntervalSince1970 - last > 86400 else { return }
        running = true
        DispatchQueue.global(qos: .background).async {
            let done = Rewind.clean()
            DispatchQueue.main.async {
                running = false
                if done { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastKey) }
            }
        }
    }

    /// Copies of the person's code do not belong in their backups twice. The engine
    /// asks `tmutil` when it creates the folder; this covers a folder made before.
    static func excludeFromBackups() {
        var url = AgentBarHome.url("snapshots", isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

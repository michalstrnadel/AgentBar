import Foundation

/// Seals what hooks and the CLI saw into the ledger. They hold no key, so they drop a
/// fact into `events.d/` (`docs/protocol.md`, "events.d") and this turns each file
/// into one `decisions.jsonl` **event row** — sealed like any row the app writes —
/// and then deletes the file.
///
/// One file, one row, ever: the row's `toolUseId` is `event:<file name>`, checked
/// against the ledger before writing, so a file whose delete failed is not written
/// twice. Written whatever *Remember what I decided* says, the way a rule's firing
/// is: these are things AgentBar did (a rewind, a stop), and it answers for them.
final class EventsIngest {
    static let shared = EventsIngest()

    private let dir: URL
    private let ledgerURL: URL
    private let queue = DispatchQueue(label: "agentbar.events-ingest", qos: .utility)
    private var timer: Timer?

    init(dir: URL = AgentBarHome.url("events.d", isDirectory: true), ledgerURL: URL = DecisionLedger.fileURL) {
        self.dir = dir
        self.ledgerURL = ledgerURL
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.sweep() }
        sweep()
    }

    /// One pass over the folder, off the main queue.
    func sweep() { queue.async { [self] in ingestNow() } }

    /// Synchronous, for tests and for the pass itself.
    @discardableResult
    func ingestNow() -> Int {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return 0 }
        let files = names.filter { $0.hasSuffix(".json") }.sorted()
        guard !files.isEmpty else { return 0 }
        let known = Set(DecisionLedger.events(url: ledgerURL).map(\.toolUseId))
        var rows: [DecisionLedger.Record] = []
        var done: [URL] = []
        for name in files {
            let url = dir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  let fact = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                // Unreadable is not ours to guess at; a write in flight has a .tmp name.
                continue
            }
            let id = "event:" + name
            if !known.contains(id), let row = Self.row(fact, id: id) { rows.append(row) }
            done.append(url)
        }
        if !rows.isEmpty, !DecisionLedger.append(rows, to: ledgerURL) { return 0 }
        if !rows.isEmpty { Self.announce(rows) }
        for url in done { try? fm.removeItem(at: url) }
        return rows.count
    }

    /// Posted on the main queue with the kinds of the facts just written down
    /// (`"kinds"`: rewind, stop, resume, trip, tamper) — the character reacts to them —
    /// and the checkouts the trips happened in (`"tripTops"`), for the open island's
    /// header to look at the row they came from. `"trips"` are those facts whole, for a
    /// notification on the paired iPhone.
    static let ingested = Notification.Name("AgentBarEventsIngested")

    private static func announce(_ rows: [DecisionLedger.Record]) {
        let kinds = rows.map(\.event)
        let tops = rows.filter { $0.event == "trip" && !$0.cwd.isEmpty }.map(\.cwd)
        let trips = rows.filter { $0.event == "trip" }.compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.detail.utf8))) as? [String: Any]
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: ingested, object: nil,
                                            userInfo: ["kinds": kinds, "tripTops": tops, "trips": trips])
        }
    }

    // MARK: - Pure

    /// The ledger row for one fact, or nil when it names no kind this version knows
    /// how to say (it is still removed: the file was read, and a newer AgentBar will
    /// have written its own row).
    static func row(_ fact: [String: Any], id: String) -> DecisionLedger.Record? {
        guard let kind = fact["kind"] as? String, ["rewind", "stop", "resume", "trip", "tamper", "prompt", "awake", "memory", "share", "desk", "computer", "clean", "control", "fix", "merge", "line"].contains(kind)
        else { return nil }
        var r = DecisionLedger.Record()
        let ms = (fact["ts"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970 * 1000
        r.ts = ms / 1000
        r.event = kind
        r.tool = kind
        r.shape = kind
        r.decision = kind
        r.via = fact["via"] as? String ?? ""
        r.toolUseId = id
        let top = fact["top"] as? String ?? ""
        r.cwd = top
        r.project = top.isEmpty ? "" : (top as NSString).lastPathComponent
        r.display = summary(kind, fact)
        if let d = try? JSONSerialization.data(withJSONObject: fact, options: [.sortedKeys]) {
            r.detail = String(decoding: d, as: UTF8.self)
        }
        return r
    }

    static func summary(_ kind: String, _ f: [String: Any]) -> String {
        switch kind {
        case "stop" where f["session"] != nil: return "Stopped one session"
        case "desk":
            return "Background session \(f["change"] as? String ?? "changed") from the iPhone"
        case "rewind":
            let to = String((f["to"] as? String ?? "").prefix(8))
            let files = (f["files"] as? NSNumber)?.intValue ?? 0
            let ext = (f["external"] as? NSNumber)?.intValue ?? 0
            return "Rewound to \(to) · \(files) file\(files == 1 ? "" : "s")" + (ext > 0 ? " · \(ext) not undone" : "")
        case "tamper":
            let file = f["file"] as? String ?? "a config"
            return (f["change"] as? String == "removed" ? "AgentBar's hooks removed from " : "AgentBar's hooks changed in ")
                + file
        case "trip":
            let wire = f["wire"] as? String ?? "tripwire"
            return "Tripwire \(wire)" + ((f["action"] as? String).map { " · \($0)" } ?? "")
        case "prompt" where f["queued"] != nil:
            return (f["started"] == nil ? "Lined-up prompt sent" : "Lined-up task started") + (f["via"] as? String == "phone" ? " from the iPhone: " : ": ")
                + String(ApprovalRequest.oneLine(f["text"] as? String ?? "").prefix(80))
        case "prompt":
            return (f["started"] == nil ? "Prompt" : "Task started") + " from the iPhone: " + String(ApprovalRequest.oneLine(f["text"] as? String ?? "").prefix(80))
        case "control":
            return (f["change"] as? String ?? "Changed") + " in " + (f["agent"] as? String ?? "an agent") + (f["via"] as? String == "phone" ? " from the iPhone" : "")
        case "fix":
            let who = f["agent"] as? String ?? "an agent", number = (f["number"] as? NSNumber)?.stringValue ?? "?"
            switch f["change"] as? String {
            case "on": return "\(who) may be asked to fix failing checks by itself"
            case "off": return "\(who) is no longer asked to fix failing checks by itself"
            default: return "Asked \(who) to fix the checks of PR #\(number)" + (f["itself"] as? Bool == true ? " by your switch" : " from the iPhone")
            }
        case "merge":
            return (f["outcome"] as? String == "merged" ? "Merged" : "Asked GitHub to merge") + " PR #\((f["number"] as? NSNumber)?.stringValue ?? "?") into "
                + (f["base"] as? String ?? "its branch") + " from the iPhone"
        case "awake":
            return "Keep Mac Awake from the iPhone: " + (f["change"] as? String ?? "")
        case "memory":
            return "Memory changed from the iPhone: " + (f["file"] as? String ?? "")
        case "line":
            return "Fast line for the iPhone " + (f["change"] as? String ?? "")
        case "share":
            let page = "localhost:" + ((f["port"] as? NSNumber)?.stringValue ?? "?")
            guard f["change"] as? String == "started" else {
                return "No longer shared: \(page)" + ((f["why"] as? String).map { " · \($0)" } ?? "")
            }
            return "Shared \(page)" + ((f["minutes"] as? NSNumber).map { " for \(PageShare.span($0.intValue))" } ?? "")
                + (f["limited"] as? Bool == true ? " with chosen addresses" : " with anyone who has the link")
        case "computer":
            return "One-use computer " + (f["change"] as? String ?? "") + ((f["why"] as? String).map { ": " + $0 } ?? "")
        case "clean":
            func n(_ k: String) -> Int { (f[k] as? NSNumber)?.intValue ?? 0 }
            return "Old rewind points cleaned: \(n("points")) point\(n("points") == 1 ? "" : "s"), "
                + "\(Rewind.size(Double(n("bytes")))) freed"
        default:
            return kind.capitalized
        }
    }
}

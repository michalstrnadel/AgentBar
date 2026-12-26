import CryptoKit
import Foundation

/// What each session has finished: artifacts on claude.ai and documents on this Mac, for its
/// menu here and for a paired iPhone. Worked out when somebody looks, from the transcripts of
/// Claude Code and Codex (`WorkReader`), and kept in memory only. Main queue, but for the reading.
final class Works {
    static let shared = Works()
    /// The newest of each that are listed.
    static let most = 60

    /// A listed document, as only the Mac knows it.
    struct Place: Equatable { var path: String; var kind: LinkWorks.Kind; var work: String }

    private final class Book {
        let reader: WorkReader
        /// The documents that were listed, and where they were.
        var shown: [String: (file: LinkWorks.File, path: String)] = [:]
        init(home: String) { reader = WorkReader(home: home) }
    }
    private let home: String
    private let temporary: [String]?
    private let transcripts: (Session) -> [URL]
    private var books: [String: Book] = [:]
    private var lists: [String: LinkWorks] = [:]
    private var places: [String: [String: Place]] = [:]
    private var lookedAt: [String: Date] = [:]
    private var waiting: [String: [(LinkWorks) -> Void]] = [:]
    /// A first look may be at gigabytes, so one session does not wait for another. A book is
    /// only ever with one of them (`waiting`).
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3; q.qualityOfService = .userInitiated
        return q
    }()
    /// Beside each other: macOS may hold one up until the person has answered whether
    /// AgentBar may read that folder.
    private let disk = DispatchQueue(label: "agentbar.works.files", qos: .userInitiated, attributes: .concurrent)

    init(home: String = NSHomeDirectory(), temporary: [String]? = nil, transcripts: @escaping (Session) -> [URL] = Works.transcripts) {
        self.home = Self.real(home); self.temporary = temporary; self.transcripts = transcripts
    }

    private static func real(_ folder: String) -> String {
        guard let r = realpath(folder, nil) else { return folder }
        defer { free(r) }
        return String(cString: r)
    }
    private static func ground(_ work: String, _ home: String, _ temporary: [String]?) -> WorkRules.Ground {
        var g = WorkRules.Ground(home: home, work: work.isEmpty ? "" : real(work))
        if let temporary { g.temporary = temporary }
        return g
    }

    /// Only where a transcript can be read: Claude Code's and Codex's, of a session on this Mac.
    static func reads(_ s: Session) -> Bool { s.entrypoint != "cloud" && !s.cwd.isEmpty && ["claude", "codex"].contains(s.agentID) }

    /// The session's own, and those of the agents it sent out, the newest sixty.
    static func transcripts(_ s: Session) -> [URL] {
        guard let main = PhoneTalkFollow.transcript(s) else { return [] }
        guard s.agentID == "claude" else { return [main] }
        let folder = main.deletingPathExtension().appendingPathComponent("subagents", isDirectory: true)
        let sent = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }.prefix(60)
        return [main] + sent.map(\.0)
    }

    // MARK: - The list

    /// As it was when last looked; nil when nobody has yet.
    func known(_ session: String) -> LinkWorks? { lists[session] }

    /// Looks again, unless it was looked at just now.
    func refresh(_ s: Session, atMostEvery: TimeInterval = 0, now: Date = Date(), done: @escaping (LinkWorks) -> Void = { _ in }) {
        guard Self.reads(s) else { done(LinkWorks(session: s.id)); return }
        if let l = lists[s.id], let at = lookedAt[s.id], now.timeIntervalSince(at) < atMostEvery { done(l); return }
        if waiting[s.id] != nil { waiting[s.id]?.append(done); return }
        waiting[s.id] = [done]
        let book = books[s.id] ?? Book(home: home)
        books[s.id] = book
        let id = s.id, cwd = s.cwd, codex = s.agentID == "codex", ground = (home, temporary)
        queue.addOperation { [transcripts] in
            for u in transcripts(s) { book.reader.read(u, codex: codex, cwd: cwd) }
            let (list, places) = Self.list(id, book.reader, &book.shown, on: Self.ground(cwd, ground.0, ground.1))
            DispatchQueue.main.async { [self] in
                lists[id] = list; self.places[id] = places; lookedAt[id] = now
                forget(but: 24)
                (waiting.removeValue(forKey: id) ?? []).forEach { $0(list) }
            }
        }
    }

    /// The ones not looked at for longest go; they are read again when somebody asks.
    private func forget(but n: Int) {
        guard lookedAt.count > n else { return }
        for (id, _) in lookedAt.sorted(by: { $0.value < $1.value }).prefix(lookedAt.count - n) where waiting[id] == nil {
            lookedAt[id] = nil; books[id] = nil; lists[id] = nil; places[id] = nil
        }
    }

    static func id(_ session: String, _ path: String) -> String {
        SHA256.hash(data: Data((session + "\n" + path).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// What the reader found, held against the disk as it is now.
    private static func list(_ session: String, _ r: WorkReader, _ shown: inout [String: (file: LinkWorks.File, path: String)], on g: WorkRules.Ground) -> (LinkWorks, [String: Place]) {
        var out = LinkWorks(session: session), places: [String: Place] = [:]
        out.artifacts = r.artifacts.map { .init(url: $0.key, title: $0.value.title.isEmpty ? "Untitled" : $0.value.title, ts: $0.value.ts) }
            .sorted { ($0.ts, $0.url) > ($1.ts, $1.url) }.prefix(most).map { $0 }
        let published = Set(r.published.compactMap(WorkRules.real))
        var files: [LinkWorks.File] = []
        for raw in r.made.keys {
            guard let path = WorkRules.real(raw), let kind = WorkRules.kind(path), places[id(session, path)] == nil, !published.contains(path) else { continue }
            var s = stat()
            guard lstat(path, &s) == 0, WorkFile.isPlain(s), WorkRules.isDocument(path, top: WorkRules.top(of: path), on: g) else { continue }
            let id = id(session, path)
            places[id] = Place(path: path, kind: kind, work: g.work)
            files.append(.init(id: id, name: PhoneSnapshot.plain((path as NSString).lastPathComponent),
                               folder: PhoneSnapshot.plain(((path as NSString).deletingLastPathComponent as NSString).lastPathComponent),
                               kind: kind.rawValue, bytes: Int(s.st_size), ts: Double(s.st_mtimespec.tv_sec)))
        }
        // One that was on the list and went away says so, rather than vanish.
        files += shown.values.filter { places[$0.file.id] == nil && access($0.path, F_OK) != 0 }.map { var f = $0.file; f.gone = true; return f }
        files.sort { ($0.ts, $0.id) > ($1.ts, $1.id) }
        out.files = Array(files.prefix(most))
        let old = shown
        shown = [:]
        for f in out.files { if let path = places[f.id]?.path ?? old[f.id]?.path { shown[f.id] = (f, path) } }
        places = places.filter { shown[$0.key] != nil }
        return (out, places)
    }

    // MARK: - One document

    /// The one with this id, as it stands on the list; nothing else can be named.
    func place(_ id: String) -> Place? { places.values.lazy.compactMap { $0[id] }.first }

    /// Its bytes for the phone, in pieces and in order. What stands after the id is the phone's
    /// own, and comes back with every piece.
    func pieces(of wanted: String, done: @escaping ([LinkPicture]) -> Void) {
        func no(_ why: String) -> [LinkPicture] { [LinkPicture(id: String(wanted.prefix(64)), chunk: nil, done: true, error: why)] }
        guard wanted.hasPrefix(LinkWorks.prefix), let id = wanted.dropFirst(LinkWorks.prefix.count).split(separator: "/").first, let p = place(String(id)) else { done(no("Your Mac does not have it on its list. Go back and look again.")); return }
        let g = Self.ground(p.work, home, temporary)
        disk.async {
            let out: [LinkPicture]
            switch WorkFile.read(p.path, kind: p.kind, on: g) {
            case .success(let d): out = ShowStore.pieces(wanted, d)
            case .failure(let why): out = no(why.text)
            }
            DispatchQueue.main.async { done(out) }
        }
    }
}

import CryptoKit
import Foundation

/// Old conversations on this Mac, found by the words said in them or by their project, and
/// read page by page. It reads the transcripts Claude Code and Codex already keep, when
/// somebody asks and at no other time: there is no index and nothing is written. Of agents
/// whose transcripts AgentBar cannot read there is what it noted itself, for a month: the
/// project and the last prompt (`HistoryStore`).
///
/// Everything that leaves here has its secrets covered (`SecretMask`), and a search is
/// answered from the covered text, so it cannot be used to guess at a secret either.
final class OldTalks {
    static let shared = OldTalks()

    static let most = 30
    /// A search that has found little by then says so and stops.
    static let patience: TimeInterval = 8
    static let excerpt = 180

    /// Where transcripts are. A copy under test has a home of its own, so that it never
    /// shows anybody's conversations.
    struct Places {
        var claude: [URL]
        var codex: URL?
        var history: () -> [HistoryStore.Record]

        static func usual() -> Places {
            let own = AgentBarHome.isSandbox || PhoneHub.Prefs.testing
            let home = own ? AgentBarHome.url("home", isDirectory: true) : FileManager.default.homeDirectoryForCurrentUser
            return Places(claude: WeightReader.claudeRoots(home: home),
                          codex: own ? home.appendingPathComponent(".codex") : WeightReader.codexHome(), history: { HistoryStore.read() })
        }
    }

    struct File: Equatable {
        var url: URL
        var agent: String
        var changed: Double
        /// A name for it that says nothing about where it is.
        var id: String { OldTalks.id(url.path) }
        /// As AgentBar's own records name the session.
        var session: String {
            let n = url.deletingPathExtension().lastPathComponent
            return agent == "codex" ? "codex-" + n.suffix(36) : n
        }
    }

    static func id(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// Every conversation there is, the latest first. Subagents' own files are left out.
    static func files(_ p: Places) -> [File] {
        let fm = FileManager.default, keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        var out: [File] = []
        func add(_ u: URL, _ agent: String) {
            guard u.pathExtension == "jsonl", let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return }
            out.append(File(url: u, agent: agent, changed: v.contentModificationDate?.timeIntervalSince1970 ?? 0))
        }
        for root in p.claude {
            for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
                where !f.lastPathComponent.hasPrefix("agent-") { add(f, "claude") }
            }
        }
        for name in p.codex == nil ? [] : ["sessions", "archived_sessions"] {
            let walk = fm.enumerator(at: p.codex!.appendingPathComponent(name), includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
            while let f = walk?.nextObject() as? URL { if f.lastPathComponent.hasPrefix("rollout-") { add(f, "codex") } }
        }
        return out.sorted { $0.changed == $1.changed ? $0.url.path < $1.url.path : $0.changed > $1.changed }
    }

    // MARK: - Searching

    /// One search under way. `cancel` ends its reading within a megabyte.
    final class Search {
        private let lock = NSLock()
        private var over = false
        /// Counted for the tests.
        fileprivate(set) var files = 0
        var isOver: Bool { lock.lock(); defer { lock.unlock() }; return over }
        func cancel() { lock.lock(); over = true; lock.unlock() }
    }

    private let queue = DispatchQueue(label: "agentbar.old-talks", qos: .userInitiated, attributes: .concurrent)
    var places: () -> Places = Places.usual
    /// Half the cores at most: agents are at work on this Mac.
    var workers = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
    var patience = OldTalks.patience

    /// Looks for the words, the latest conversations first. `tell` is called on the main
    /// queue with everything so far, a few times a second at most, and with `done` at the end.
    @discardableResult
    func search(_ words: String, most: Int = OldTalks.most, tell: @escaping (LinkFound) -> Void) -> Search {
        let s = Search()
        queue.async { [self] in
            run(words, most: most, s) { f in DispatchQueue.main.async { if !s.isOver { tell(f) } } }
        }
        return s
    }

    /// Blocking.
    func run(_ words: String, most: Int = OldTalks.most, _ s: Search = Search(), tell: @escaping (LinkFound) -> Void = { _ in }) {
        let folded = OldTalkBytes.words(words)
        guard LinkWords.enough(words), !folded.isEmpty else { tell(LinkFound(words: words, done: true)); return }
        let p = places(), files = Self.files(p), began = Date()
        let notes = Self.noted(folded, p.history())
        let lock = NSLock()
        var next = 0, hits: [(when: Double, hit: LinkOldHit)] = notes, said = Date.distantPast, short = false
        // Newest first; the ones noted by AgentBar itself are few and already here.
        func found() -> LinkFound {
            LinkFound(words: words, hits: hits.sorted { $0.when > $1.when }.prefix(most).map(\.hit), short: short || hits.count > most)
        }
        DispatchQueue.concurrentPerform(iterations: min(workers, max(1, files.count))) { _ in
            let reader = OldTalkReader()
            while !s.isOver {
                lock.lock()
                // The notes do not count: they may be older than what is still to be read.
                if hits.count - notes.count >= most, next < files.count { short = true; next = files.count }
                if Date().timeIntervalSince(began) > patience, next < files.count { short = true; next = files.count }
                guard next < files.count else { lock.unlock(); return }
                let f = files[next]
                next += 1; s.files += 1
                lock.unlock()
                let hit = autoreleasepool { reader.find(folded, in: f, stop: { s.isOver || Date().timeIntervalSince(began) > self.patience * 1.5 }) }
                guard let hit else { continue }
                lock.lock()
                hits.append((f.changed, hit))
                let due = Date().timeIntervalSince(said) > 0.25, now = due ? found() : nil
                if due { said = Date() }
                lock.unlock()
                if let now { tell(now) }
            }
        }
        guard !s.isOver else { return }
        var all = found()
        all.done = true
        tell(all)
    }

    // MARK: - What AgentBar noted itself

    private static let read: Set = ["claude", "codex"]
    static func noteID(_ r: HistoryStore.Record) -> String { "n" + id(r.agent + "\n" + r.sessionId) }

    private static func noted(_ words: [[UInt8]], _ all: [HistoryStore.Record]) -> [(when: Double, hit: LinkOldHit)] {
        all.filter { !read.contains($0.agent) }.sorted { $0.endedAt > $1.endedAt }.compactMap { r in
            let line = PhoneTalk.text(r.prompt, limit: excerpt, covered: true)
            guard OldTalkBytes.hasAll(words, projectName(r.project, r.cwd) + "\n" + line) else { return nil }
            return (r.endedAt, LinkOldHit(id: noteID(r), agent: r.agent, agentName: r.resolvedAgent.name, project: projectName(r.project, r.cwd),
                                          ts: r.endedAt, line: line, mine: true, at: 0))
        }.prefix(most).map { $0 }
    }

    static func projectName(_ project: String, _ cwd: String) -> String {
        PhoneSnapshot.cut(PhoneSnapshot.plain(project.isEmpty ? (cwd as NSString).lastPathComponent : project), 80)
    }

    // MARK: - Reading one

    /// A page of one conversation. Blocking. The id is looked up among what is there now, so
    /// it can never name anything else, and stays good when AgentBar was started again.
    func page(_ ask: LinkOldAsk) -> LinkOldTalk {
        let p = places()
        if ask.id.hasPrefix("n") {
            guard let r = p.history().last(where: { Self.noteID($0) == ask.id }) else { return LinkOldTalk(ask: ask, missing: Self.gone) }
            var t = LinkOldTalk(ask: ask, missing: "AgentBar can show only what it noted of \(r.resolvedAgent.name)")
            for (i, w) in [r.prompt, r.label].enumerated() where !w.isEmpty {
                t.lines.append(.init(id: "\(i)", kind: i == 0 ? .you : .said, text: PhoneTalk.text(w, covered: true), ts: r.endedAt))
            }
            return t
        }
        // Or named by its session, which the phone knows from a notification.
        guard let f = Self.files(p).first(where: { $0.id == ask.id || LinkOldHit.id(session: $0.session) == ask.id }) else { return LinkOldTalk(ask: ask, missing: Self.gone) }
        return OldTalkPage.read(f, ask)
    }
    static let gone = "That conversation is no longer on your Mac"
}

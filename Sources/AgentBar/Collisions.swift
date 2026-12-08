import Foundation

/// Collision Radar: two live sessions working on top of each other.
///
/// Parallel agents are how people work now — Claude Code in one terminal, Codex in
/// the next — and the way it goes wrong is quiet: both edit `auth.ts`, or both
/// pile uncommitted changes into one checkout, and whichever writes last wins.
/// Neither agent can see the other. AgentBar is the one thing that sees every
/// vendor's sessions at once, so it says so — and only says so. A row gets a
/// marker and a line; a click on the line brings the *other* session's terminal
/// forward. Nothing is paused, nothing is answered (CLAUDE.md rule 3).
///
/// Two strengths, and the difference matters:
///
/// - **File collision.** Two sessions edited the same file within `window` of each
///   other, and the later edit is fresh. The edits come from the `edits` ring the
///   Claude Code hook writes (`docs/protocol.md`) and, for Codex, from its rollout's
///   `apply_patch` calls (`CodexRollout`) — no hook of its own.
/// - **Tree overlap.** Two sessions are both at work in one git working tree. A
///   linked worktree has its own toplevel, so agents run in separate worktrees —
///   the right way to run them side by side — never overlap. Weaker, and drawn
///   quieter: same tree is not yet same file.
///
/// What "at work in a tree" means depends on what the agent tells us: a session
/// whose writer reports edits counts in the trees its recent edits landed in; one
/// whose writer cannot (Gemini, Cursor, OpenCode, …) counts in its `cwd`'s tree
/// while it is working. The detection is pure over the sessions it is given and a
/// `Paths` that answers the two file-system questions, so a test can hand it real
/// temp directories and a demo can hand it none.
///
/// This supersedes `Flyby.live` (the 1.64 "also edited by" chip, island only, no
/// symlinks, no trees); `Flyby.pairs` still finds the crossings, here and in Your Day.
enum Collisions {
    enum Kind: String, Equatable { case file, tree }

    /// The other side of a collision, as a row names it.
    struct Other: Equatable {
        let id: String
        /// "Codex", or "another Claude" when it is the same kind of agent as the row.
        let who: String
        let project: String
        /// Its newest edit (or, for a tree overlap by an agent that reports none, now).
        let at: TimeInterval

        /// "Codex · AgentBar".
        var label: String { project.isEmpty ? who : "\(who) · \(project)" }
    }

    /// What a row carries: the strongest collision it is in.
    struct Mark: Equatable {
        let kind: Kind
        /// The file both edited, or the working tree's toplevel.
        let path: String
        /// Everyone else in it, newest first. Never empty.
        let others: [Other]

        var name: String { (path as NSString).lastPathComponent }
        /// The session a click brings forward: the newest of the others.
        var target: String { others[0].id }
        var more: String { others.count > 1 ? " +\(others.count - 1)" : "" }

        /// "also editing auth.ts: Codex · AgentBar" / "same working tree: Codex · AgentBar".
        var note: String {
            switch kind {
            case .file: return "also editing \(name): \(others[0].label)\(more)"
            case .tree: return "same working tree: \(others[0].label)\(more)"
            }
        }

        func tooltip(now: TimeInterval) -> String {
            let first = others[0]
            let who = first.who.prefix(1).uppercased() + first.who.dropFirst()
            let tail = "\n\nClick to bring \(first.who)'s terminal forward. Nothing is paused or answered."
            switch kind {
            case .file:
                return "\(who)\(first.project.isEmpty ? "" : " in \(first.project)") edited \(path) "
                    + "\(Flyby.ago(now - first.at)) ago, within \(Int(window / 60)) minutes of this "
                    + "session — whichever writes last wins." + tail
            case .tree:
                return "\(who) is working in the same checkout (\(path)), not a worktree of its own — "
                    + "uncommitted changes from both land in one tree." + tail
            }
        }

        /// What VoiceOver says for the line.
        var spoken: String {
            switch kind {
            case .file: return "Also editing \(name): \(others.map(\.label).joined(separator: ", "))"
            case .tree: return "Same working tree as \(others.map(\.label).joined(separator: ", "))"
            }
        }
    }

    /// Two edits this close count as one collision: a turn or two, close enough
    /// that neither agent read the other's change before making its own.
    static let window: TimeInterval = Flyby.window
    /// How long a collision stays on the rows: the later edit is this recent.
    static let fresh: TimeInterval = Flyby.fresh

    /// Settings ▸ General. On by default: it only marks rows.
    static let prefKey = "collisionRadar"
    static var enabled: Bool { UserDefaults.standard.object(forKey: prefKey) as? Bool ?? true }

    /// Agents whose rows tell us what they edit even before they have edited
    /// anything: Claude Code (and what shares its hook scripts) through `edits`,
    /// Codex through its rollout. Any row that carries an edit counts too.
    static let editReporters: Set<String> = ["claude", "codex"]

    static func reportsEdits(_ s: Session) -> Bool {
        !s.edits.isEmpty || editReporters.contains(s.agentID)
    }

    // MARK: - Paths

    /// The two questions detection asks the file system, behind one seam.
    struct Paths {
        /// The same file however it was spelled: `.`/`..`, symbolic links, `/var`
        /// against `/private/var`.
        var canonical: (String) -> String
        /// The git working tree a directory belongs to: the nearest ancestor with a
        /// `.git` entry, directory or file — a linked worktree's `.git` is a file, so
        /// each worktree is its own tree. Nil outside any repository.
        var toplevel: (String) -> String?

        /// Spelling only, no disk: for fixtures whose paths do not exist.
        static let literal = Paths(canonical: { ($0 as NSString).standardizingPath },
                                   toplevel: { _ in nil })
    }

    /// The live answers, cached: a pass runs every two seconds over every row's
    /// twenty edits. Forgotten each minute, so a `git init` or a new worktree is
    /// seen without a relaunch. Locked: the app's store runs on the main queue,
    /// but tests drive stores on threads of their own.
    final class Resolver {
        static let shared = Resolver()
        private var canon: [String: String] = [:]
        private var tops: [String: String] = [:]   // "" = none
        private var since = Date().timeIntervalSince1970
        private let lock = NSLock()

        var paths: Paths {
            Paths(canonical: { [unowned self] in self.canonical($0) },
                  toplevel: { [unowned self] in self.toplevel($0) })
        }

        private func expire() {
            let now = Date().timeIntervalSince1970
            guard now - since > 60 || canon.count + tops.count > 4_000 else { return }
            canon.removeAll(); tops.removeAll(); since = now
        }

        func canonical(_ path: String) -> String {
            lock.lock(); defer { lock.unlock() }
            expire()
            if let hit = canon[path] { return hit }
            let out = Collisions.canonical(path)
            canon[path] = out
            return out
        }

        func toplevel(_ dir: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            expire()
            if let hit = tops[dir] { return hit.isEmpty ? nil : hit }
            let out = Collisions.toplevel(dir)
            tops[dir] = out ?? ""
            return out
        }
    }

    /// `realpath(3)` of the path, or of its nearest existing ancestor with the rest
    /// put back: a file an agent deleted still names the same place.
    static func canonical(_ path: String) -> String {
        let std = (path as NSString).standardizingPath
        guard std.hasPrefix("/") else { return std }
        if let real = realpath(std, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        let parent = (std as NSString).deletingLastPathComponent
        guard parent != std, !parent.isEmpty else { return std }
        return (canonical(parent) as NSString).appendingPathComponent((std as NSString).lastPathComponent)
    }

    /// The nearest ancestor of `dir` (itself included) holding a `.git` entry.
    static func toplevel(_ dir: String) -> String? {
        var d = dir
        var st = stat()
        while d.hasPrefix("/") {
            if lstat(d + (d == "/" ? ".git" : "/.git"), &st) == 0 { return d }
            let up = (d as NSString).deletingLastPathComponent
            if up == d || up.isEmpty { return nil }
            d = up
        }
        return nil
    }

    // MARK: - Detection

    /// Every live session's strongest collision, by session id. Sessions in none
    /// are absent. `isLive` is the store's own test; a row it drops is ignored
    /// even if it is still on the list, and so are cloud rows (no checkout here)
    /// and the demo request's row.
    static func detect(_ sessions: [Session], now: TimeInterval, paths: Paths,
                       isLive: (Session) -> Bool = SessionStore.isLive) -> [String: Mark] {
        let live = sessions.filter {
            $0.started && $0.entrypoint != "cloud" && !DemoApproval.isDemo($0) && isLive($0)
        }
        guard live.count > 1 else { return [:] }
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // Canonical paths once per edit; both halves below read them.
        var edits: [String: [WorkSpans.Edit]] = [:]
        for s in live {
            edits[s.id] = s.edits.filter { now - $0.ts <= fresh + window && $0.ts <= now + 60 }
                .map { WorkSpans.Edit(ts: $0.ts, path: paths.canonical($0.path)) }
        }

        func other(_ id: String, for me: Session, at: TimeInterval) -> Other? {
            guard let them = byID[id] else { return nil }
            let same = them.agentID == me.agentID && them.agentName == me.agentName
            return Other(id: id, who: same ? "another \(them.agent.name)" : them.agent.name,
                         project: them.project, at: at)
        }

        // Files: the crossings `Flyby` finds, the later edit still fresh.
        var files: [String: [String: [String: TimeInterval]]] = [:]   // me → path → other → its ts
        let events = live.flatMap { s in
            (edits[s.id] ?? []).map { Flyby.EditEvent(ts: $0.ts, path: $0.path, session: s.id, agent: s.agentID) }
        }
        for c in Flyby.pairs(events: events, window: window) where now - c.second.ts <= fresh {
            let key = Flyby.normalised(c.path)
            for (mine, theirs) in [(c.first, c.second), (c.second, c.first)] {
                let old = files[mine.session]?[key]?[theirs.session] ?? 0
                files[mine.session, default: [:]][key, default: [:]][theirs.session] = max(old, theirs.ts)
            }
        }
        var asSpelled: [String: String] = [:]   // normalised → as the newest edit spelled it
        for e in events.sorted(by: { $0.ts < $1.ts }) { asSpelled[Flyby.normalised(e.path)] = e.path }

        var out: [String: Mark] = [:]
        for (id, byPath) in files {
            guard let me = byID[id] else { continue }
            let marks = byPath.compactMap { key, others -> Mark? in
                let list = others.compactMap { other($0.key, for: me, at: $0.value) }
                    .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
                return list.isEmpty ? nil : Mark(kind: .file, path: asSpelled[key] ?? key, others: list)
            }
            // The freshest file wins the row; the tooltip of a busy pair names one.
            out[id] = marks.max { ($0.others[0].at, $1.path) < ($1.others[0].at, $0.path) }
        }

        // Trees: who is at work in which checkout, and since when.
        var trees: [String: [String: TimeInterval]] = [:]   // toplevel → session → latest activity
        var spelled: [String: String] = [:]
        for s in live {
            var mine: [String: TimeInterval] = [:]
            for e in edits[s.id] ?? [] where now - e.ts <= window {
                let dir = (e.path as NSString).deletingLastPathComponent
                guard let top = paths.toplevel(dir) else { continue }
                mine[top] = max(mine[top] ?? 0, e.ts)
            }
            if !reportsEdits(s), s.state.isWorking, !s.cwd.isEmpty,
               let top = paths.toplevel(paths.canonical(s.cwd)) {
                mine[top] = now
            }
            for (top, at) in mine {
                let key = Flyby.normalised(top)
                spelled[key] = top
                trees[key, default: [:]][s.id] = max(trees[key]?[s.id] ?? 0, at)
            }
        }
        // A file mark outranks any tree. Among trees, a session in two shared ones keeps
        // the busier, then the newer, then the first by path — so the answer never
        // depends on dictionary order. (Until 1.68.2 the loop skipped every session that
        // already had a mark, tree marks included, so the second tree was never weighed
        // and which one won was down to hashing.)
        let fileMarked = Set(out.keys)
        for key in trees.keys.sorted() {
            guard let members = trees[key], members.count > 1 else { continue }
            for id in members.keys.sorted() where !fileMarked.contains(id) {
                guard let me = byID[id] else { continue }
                let list = members.filter { $0.key != id }.compactMap { other($0.key, for: me, at: $0.value) }
                    .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
                guard let newest = list.first else { continue }
                if let old = out[id], let oldNewest = old.others.first,
                   (old.others.count, oldNewest.at) >= (list.count, newest.at) { continue }
                out[id] = Mark(kind: .tree, path: spelled[key] ?? key, others: list)
            }
        }
        return out
    }

    /// The rows with their collisions on them — none when the radar is off.
    static func mark(_ sessions: [Session], now: TimeInterval, enabled: Bool = Collisions.enabled,
                     paths: Paths = Resolver.shared.paths,
                     isLive: (Session) -> Bool = SessionStore.isLive) -> [Session] {
        let found = enabled ? detect(sessions, now: now, paths: paths, isLive: isLive) : [:]
        guard !found.isEmpty || sessions.contains(where: { $0.collision != nil }) else { return sessions }
        return sessions.map { s in
            var out = s
            out.collision = found[s.id]
            return out
        }
    }

    // MARK: - Announcing (Notifier)

    /// One file collision between two sessions, the unit a banner is about.
    struct Pair {
        /// `file|<path>|<id>|<id>`, ids sorted: the same pair seen from either row.
        let key: String
        let path: String
        /// The session whose edit came second — the one that may have written over
        /// the other — and the one before it.
        let later: Session
        let earlier: Session
    }

    /// The file collisions on the rows, each pair once.
    static func pairs(_ sessions: [Session]) -> [Pair] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        var out: [Pair] = []
        for s in sessions {
            guard let m = s.collision, m.kind == .file else { continue }
            for o in m.others {
                guard let them = byID[o.id] else { continue }
                let ids = [s.id, o.id].sorted()
                let key = "file|\(Flyby.normalised(m.path))|\(ids[0])|\(ids[1])"
                guard seen.insert(key).inserted else { continue }
                // `o.at` is their edit; ours is on their row, when they carry it.
                let mine = them.collision?.others.first { $0.id == s.id }?.at ?? 0
                out.append(o.at >= mine ? Pair(key: key, path: m.path, later: them, earlier: s)
                                        : Pair(key: key, path: m.path, later: s, earlier: them))
            }
        }
        return out
    }
}

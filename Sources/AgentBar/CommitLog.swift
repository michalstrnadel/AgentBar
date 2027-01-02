import Foundation

/// When you committed, in the projects agents have worked in: `commits.json`.
///
/// For the calendar in the phone's Stats and nothing else. It asks `git log` in the folders
/// `history.jsonl` and older logs (`PastWork`) name, for commits whose author is that repository's own `user.email`,
/// and keeps the second each was written. That second survives an amend, a rebase and a
/// second clone, so one commit counts once, and there is no message, hash, file or branch in
/// here. What was seen once stays: a repository may go, and the year must not change.
enum CommitLog {
    static let fileURL = AgentBarHome.url("commits.json")

    struct Book: Codable, Equatable {
        var v = 1
        /// Roots of the repositories known, since the journal that named them holds thirty days.
        var repos: [String] = []
        /// Unix seconds, oldest first, each once.
        var at: [Int] = []
    }

    private static let lock = NSLock()
    private static var asked = Date.distantPast

    static func read(url: URL = fileURL) -> Book {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Book.self, from: $0) } ?? Book()
    }

    /// The repository a folder is in; for a worktree the one it belongs to. Reads `.git`, runs nothing.
    static func root(of cwd: String) -> String? {
        var dir = URL(fileURLWithPath: cwd).standardizedFileURL
        while dir.path != "/" {
            let git = dir.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isFolder) {
                if isFolder.boolValue { return dir.path }
                // "gitdir: /x/.git/worktrees/name". A submodule's points elsewhere and is its own.
                guard let line = try? String(contentsOf: git, encoding: .utf8), let at = line.range(of: "/.git/worktrees/") else { return dir.path }
                return String(line[..<at.lowerBound].dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces)
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    /// The seconds of your commits in one repository since `since`, or nil when git said nothing.
    static func commits(in repo: String, since: Int) -> [Int]? {
        guard let mail = WorkDiff.git(["config", "user.email"], in: repo)?.trimmingCharacters(in: .whitespacesAndNewlines), !mail.isEmpty,
              // Branches only: stashes and AgentBar's own snapshots are refs too.
              let out = WorkDiff.git(["-c", "core.fsmonitor=false", "log", "--no-show-signature", "--no-merges", "--fixed-strings", "--author=<\(mail)>",
                                      "--since=\(since)", "--format=%at", "--branches", "--remotes", "HEAD"], in: repo)
        else { return nil }
        return out.split(separator: "\n").compactMap { Int($0) }.filter { $0 >= since }
    }

    /// Brings the book up to date. Off the main queue. `within`: no repository is begun after so
    /// many seconds, for when somebody waits; the next time goes on from a full list again.
    static func refresh(url: URL = fileURL, since: Int, cwds: [String], atMostEvery: TimeInterval = 0, within: TimeInterval = .infinity) {
        lock.lock(); defer { lock.unlock() }
        guard Date().timeIntervalSince(asked) >= atMostEvery else { return }
        let began = Date(), old = read(url: url)
        var book = old, at = Set(old.at)
        book.repos = Set(old.repos + Set(cwds).compactMap(root)).sorted()
        for r in book.repos {
            guard Date().timeIntervalSince(began) < within else { break }
            commits(in: r, since: since).map { at.formUnion($0) }
        }
        asked = Date()
        book.at = at.sorted()
        // A file that is there and cannot be read is not written over.
        guard book != old, old != Book() || !FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? JSONEncoder().encode(book) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// This Mac's: since 1 January of the first year there is a day line of.
    static func refresh(days: [DayLog.Day], atMostEvery: TimeInterval = 0, within: TimeInterval = .infinity) {
        let first = days.first?.start ?? Date().timeIntervalSince1970
        refresh(since: Int(Wrapped.yearStart(first).start), cwds: HistoryStore.read().map(\.cwd) + PastWork.folders(), atMostEvery: atMostEvery, within: within)
    }

    /// How many on each local day.
    static func perDay(_ b: Book, calendar: Calendar = .current) -> [String: Int] {
        b.at.reduce(into: [:]) { $0[DayLog.key(TimeInterval($1), calendar), default: 0] += 1 }
    }
}

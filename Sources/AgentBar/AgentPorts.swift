import Foundation

/// Which session started which dev server: listening TCP ports matched to the
/// sessions that own them.
///
/// Pure on purpose. The live socket table (`ListeningSockets`) and the parent
/// relation come in as values and a function, so the rules below are tested with a
/// process tree that exists only in the test.
///
/// A port belongs to a session when the process listening on it was started under
/// the session's agent — the agent's pid is in its ancestry. A server that was
/// detached (`nohup`, `&` from a shell that then exited) has lost that ancestry to
/// launchd, so the fallback is where it runs: a process whose working directory is
/// in the session's project. Ancestry always wins over a directory, and a directory
/// claims a port only for the session whose project is the deepest match.
enum AgentPorts {
    /// One listening socket, as the kernel reports it.
    struct Listener: Equatable {
        let pid: Int32
        let port: Int
        /// The listening process's working directory; nil when unreadable.
        let cwd: String?
        /// The program, as the kernel names it.
        var name = ""
    }

    /// Servers a test run opens for itself: nobody is to look at them, and they are gone
    /// before anybody could.
    static func isTestRunner(_ name: String) -> Bool {
        name == "xctest" || name.hasPrefix("swiftpm-testing") || name.hasSuffix("PackageTests")
    }

    /// What a session contributes to the match, without the rest of `Session`.
    struct Owner: Equatable {
        let id: String
        let pid: Int32
        let cwd: String
        let ts: TimeInterval

        init(id: String, pid: Int32, cwd: String, ts: TimeInterval) {
            self.id = id; self.pid = pid; self.cwd = cwd; self.ts = ts
        }

        /// Nil for a row with nothing local to match: a cloud session, or one with
        /// neither a pid nor a directory.
        init?(_ s: Session) {
            guard s.entrypoint != "cloud", !DemoApproval.isDemo(s), s.pid > 0 || !s.cwd.isEmpty
            else { return nil }
            self.init(id: s.id, pid: s.pid, cwd: s.cwd, ts: s.ts)
        }
    }

    /// The ports a dev server plausibly listens on. Below 1024 needs root, which no
    /// agent's dev server has; 49152 and up is the range macOS hands out for port 0,
    /// where helpers, language servers and debuggers listen — not something a person
    /// opens in a browser.
    static let plausible = 1024..<49152
    /// Where browsers and Node take orders from a debugger. Never a page to look at, so
    /// never one that is shown, and never one a phone or a visitor reaches.
    static let debuggers: Set<Int> = [9222, 9229]

    /// Ports by session id, each list ascending and without repeats. Sessions with
    /// no port are absent.
    ///
    /// - `parent`: the parent pid of a pid, nil when unknown.
    /// - `byFolder`: whether running in the project is enough.
    /// - `exclude`: pids whose own sockets never count — AgentBar itself.
    static func match(listeners: [Listener], owners: [Owner],
                      parent: (Int32) -> Int32?, exclude: Set<Int32> = [],
                      byFolder: Bool = true) -> [String: [Int]] {
        let byPid = Dictionary(owners.filter { $0.pid > 0 }.map { ($0.pid, $0) },
                               uniquingKeysWith: { a, b in a.ts >= b.ts ? a : b })
        var out: [String: Set<Int>] = [:]
        for l in listeners where plausible.contains(l.port) && !debuggers.contains(l.port) && !exclude.contains(l.pid) && !isTestRunner(l.name) {
            // The agent's own socket is not a dev server it started: OpenCode and
            // others serve their own UI or an IDE bridge on a port.
            if byPid[l.pid] != nil { continue }
            if let owner = ancestor(of: l.pid, among: byPid, parent: parent)
                ?? (byFolder ? byDirectory(l.cwd, owners: owners) : nil) {
                out[owner.id, default: []].insert(l.port)
            }
        }
        return out.mapValues { $0.sorted() }
    }

    /// The nearest session agent above `pid`, skipping `pid` itself.
    static func ancestor(of pid: Int32, among byPid: [Int32: Owner],
                                 parent: (Int32) -> Int32?) -> Owner? {
        for p in ProcessAncestry.chain(from: pid, parent: parent).dropFirst() {
            if let o = byPid[p] { return o }
        }
        return nil
    }

    /// The session whose project holds `cwd` most closely; on a tie, the one heard
    /// from last. A project at the home folder or the root holds everything and so
    /// claims nothing.
    static func byDirectory(_ cwd: String?, owners: [Owner]) -> Owner? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let home = NSHomeDirectory()
        return owners
            .filter { o in
                let root = o.cwd.hasSuffix("/") ? String(o.cwd.dropLast()) : o.cwd
                return !root.isEmpty && root != home && o.cwd != "/"
                    && (cwd == root || cwd.hasPrefix(root + "/"))
            }
            .max { a, b in a.cwd.count != b.cwd.count ? a.cwd.count < b.cwd.count : a.ts < b.ts }
    }

    // MARK: - Words

    /// `localhost:5173`, and `localhost:5173 +1` when it started more than one.
    static func label(_ ports: [Int]) -> String? {
        guard let first = ports.first else { return nil }
        return "localhost:\(first)" + (ports.count > 1 ? " +\(ports.count - 1)" : "")
    }

    /// Where a click goes: the loopback name, plain http — a dev server's own
    /// certificate is the exception, and the browser says so if it is one.
    static func url(_ port: Int) -> URL? {
        plausible.contains(port) ? URL(string: "http://localhost:\(port)") : nil
    }
}

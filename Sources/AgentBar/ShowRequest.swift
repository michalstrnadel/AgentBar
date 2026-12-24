import Darwin
import Foundation

/// One `agentbar show`, as the CLI dropped it into `shows/in/` (docs/show.md). An agent
/// wrote it, so nothing in it is believed: every field is checked here, a path on disk is
/// never taken from it (the CLI hands over the bytes), and a page is a port and a path on
/// this Mac's own loopback. There is no host to name.
struct ShowRequest: Equatable {
    enum What: Equatable {
        case picture
        case page(port: Int, path: String, width: Int, height: Int, full: Bool)
    }
    struct Refusal: Error, Equatable { let text: String; init(_ text: String) { self.text = text } }

    var id: String
    var what: What
    var title: String
    var note: String
    /// Who asked: the CLI's own process, what its environment called the session, and
    /// where it ran. Hints for the match below, in that order of trust.
    var pid: Int32
    var session: String
    var cwd: String

    static let titleLimit = 80, noteLimit = 280
    /// A request nobody answered in time is not drawn an hour later.
    static let maxAge: TimeInterval = 90
    static let sides = 200...2_000

    /// `<ms>-<pid>`: it is a file name here.
    static func validID(_ s: String) -> Bool {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        return p.count == 2 && p.allSatisfy { (1...16).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    static func parse(_ data: Data, id: String, now: Date = Date()) -> Result<ShowRequest, Refusal> {
        guard validID(id), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["id"] as? String == id else { return .failure(.init("The request could not be read")) }
        guard let ts = (o["ts"] as? NSNumber)?.doubleValue, abs(now.timeIntervalSince1970 - ts) < maxAge
        else { return .failure(.init("The request is too old")) }
        let what: What
        switch o["kind"] as? String {
        case "picture": what = .picture
        case "page":
            guard let port = whole(o["port"]), AgentPorts.plausible.contains(port)
            else { return .failure(.init("Give a port between 1024 and 49151")) }
            let path = o["path"] as? String ?? "/"
            guard pageURL(port: port, path: path) != nil else { return .failure(.init("That is not a path on this Mac")) }
            guard let w = whole(o["width"]), let h = whole(o["height"]), sides.contains(w), sides.contains(h)
            else { return .failure(.init("Each side is 200 to 2000 points")) }
            what = .page(port: port, path: path, width: w, height: h, full: o["full"] as? Bool ?? false)
        default: return .failure(.init("This AgentBar does not know how to show that"))
        }
        return .success(ShowRequest(id: id, what: what, title: text(o["title"], titleLimit), note: text(o["note"], noteLimit),
                                    pid: whole(o["pid"]).flatMap { Int32(exactly: $0) } ?? 0,
                                    session: o["session"] as? String ?? "", cwd: o["cwd"] as? String ?? ""))
    }

    private static func whole(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == n.doubleValue.rounded(),
              abs(n.doubleValue) < 1e9 else { return nil }
        return n.intValue
    }

    /// The agent's own words as plain text on one line, without what a screen hides.
    static func text(_ v: Any?, _ limit: Int) -> String {
        let line = (v as? String ?? "").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return PhoneSnapshot.cut(PhoneSnapshot.plain(line), limit)
    }

    /// The page's address, built from the port. Nil when the path could carry it anywhere else.
    static func pageURL(port: Int, path: String) -> URL? {
        guard path.hasPrefix("/"), path.utf8.count <= 2_000,
              path.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F && $0 != "\\" }),
              let u = URL(string: "http://localhost:\(port)" + path), isPage(u, port: port) else { return nil }
        return u
    }

    /// This Mac's loopback at that port, by any of its names, and nothing else.
    static func isPage(_ u: URL?, port: Int) -> Bool {
        guard let u, u.scheme?.lowercased() == "http", u.user == nil, u.password == nil, u.port == port else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(u.host?.lowercased() ?? "")
    }

    // MARK: - Whose it is

    /// The session that asked. The process tree is not a guess, so the nearest agent above
    /// the CLI wins; one agent started from another inherits the outer one's environment.
    /// Then the id in that environment, then the deepest project the command ran in.
    static func owner(_ r: ShowRequest, sessions: [Session], parent: (Int32) -> Int32?) -> Session? {
        let local = sessions.filter { $0.entrypoint != "cloud" }
        let named = r.session.isEmpty ? nil : local.first { $0.id == r.session }
        for p in ProcessAncestry.chain(from: r.pid, parent: parent) {
            let here = local.filter { $0.pid == p }
            if !here.isEmpty { return here.first { $0.id == named?.id } ?? here.max { $0.ts < $1.ts } }
        }
        if let named { return named }
        let home = NSHomeDirectory()
        return local.filter { s in
            let root = s.cwd.hasSuffix("/") ? String(s.cwd.dropLast()) : s.cwd
            return !root.isEmpty && root != home && (r.cwd == root || r.cwd.hasPrefix(root + "/"))
        }.max { ($0.cwd.count, $0.ts) < ($1.cwd.count, $1.ts) }
    }
}

/// A file somebody else put where AgentBar reads: only a regular one, the person's own,
/// with one name, up to a size. Opened without following a link, and looked at through the
/// open file, so nothing can be swapped in between.
enum OwnFile {
    static func read(_ url: URL, limit: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == getuid(), s.st_nlink == 1,
              s.st_size > 0, s.st_size <= limit, let d = try? file.read(upToCount: limit + 1), d.count <= limit else { return nil }
        return d
    }

    /// A folder only the person can open, made when it is missing. False when something
    /// else sits in its place.
    @discardableResult
    static func folder(_ url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_uid == getuid() else { return false }
        return s.st_mode & 0o077 == 0 || chmod(url.path, 0o700) == 0
    }

    /// Whole or not at all, and for the person only.
    @discardableResult
    static func write(_ data: Data, to url: URL) -> Bool {
        let tmp = url.appendingPathExtension("\(getpid()).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        if rename(tmp.path, url.path) == 0 { return true }
        try? FileManager.default.removeItem(at: tmp)
        return false
    }
}

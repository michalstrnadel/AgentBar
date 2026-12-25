import Foundation

/// Which repository a session's branch belongs to, read from the files git keeps in the
/// project. No git is run, and nothing an agent said is looked at.
struct PullRemote: Equatable, Hashable {
    var host: String
    var owner: String
    var name: String
    /// As `gh --repo` takes it.
    var full: String { "\(host)/\(owner)/\(name)" }

    /// Where a branch was pushed to, and where its pull request may be: a fork's is in the
    /// repository it came from.
    struct Branch: Equatable, Hashable {
        var name: String
        var owner: String
        var places: [PullRemote]
    }

    // MARK: - An address

    /// `https://host/owner/name(.git)`, `ssh://git@host/owner/name` or `git@host:owner/name`.
    /// Anything else (a folder, another protocol, a host that is only an alias, a path of
    /// another shape) is no repository we can name.
    init?(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.utf8.count <= 300, s.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 }) else { return nil }
        var host = "", path = ""
        if s.contains("://") {
            guard let u = URLComponents(string: s), ["https", "http", "ssh", "git"].contains(u.scheme ?? ""), let h = u.host, u.query == nil, u.fragment == nil else { return nil }
            (host, path) = (h, u.path)
        } else {
            guard let colon = s.firstIndex(of: ":"), !s[..<colon].contains("/") else { return nil }
            host = String(s[..<colon].split(separator: "@").last ?? "")
            path = String(s[s.index(after: colon)...])
        }
        host = host.lowercased()
        // GitHub's other names for itself.
        if host == "ssh.github.com" || host == "www.github.com" { host = "github.com" }
        var parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, Self.isHost(host) else { return nil }
        if parts[1].hasSuffix(".git") { parts[1].removeLast(4) }
        guard parts.allSatisfy(Self.isName) else { return nil }
        (self.host, owner, name) = (host, parts[0], parts[1])
    }

    static func isHost(_ h: String) -> Bool {
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        return h.count <= 200 && labels.count >= 2 && labels.allSatisfy { l in
            !l.isEmpty && !l.hasPrefix("-") && !l.hasSuffix("-") && l.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        } && !labels.last!.allSatisfy(\.isNumber)
    }
    private static func isName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 100 && !s.hasPrefix("-") && s != "." && s != ".." && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    // MARK: - A folder

    /// Nil for the main branch, a commit without a branch, and a project that is nowhere else.
    static func branch(in cwd: String) -> Branch? {
        guard let git = folder(cwd), let head = read(git.own + "/HEAD"), head.hasPrefix("ref: refs/heads/") else { return nil }
        let name = String(head.dropFirst(16)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !["main", "master", ""].contains(name), name.count <= 200, name.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 }),
              let config = read(git.common + "/config") else { return nil }
        let c = parse(config), urls = c.remotes
        let own = [c.push[name], c.defaultPush, c.remote[name], "origin", urls.count == 1 ? urls.first?.key : nil].compactMap { $0 }.first { urls[$0] != nil }
        guard let own, let mine = PullRemote(urls[own]!) else { return nil }
        if let d = read(git.common + "/refs/remotes/\(own)/HEAD"), d.trimmingCharacters(in: .whitespacesAndNewlines) == "ref: refs/remotes/\(own)/\(name)" { return nil }
        let up = urls["upstream"].flatMap { PullRemote($0) }.flatMap { $0 == mine ? nil : $0 }
        return Branch(name: name, owner: mine.owner, places: [up, mine].compactMap { $0 })
    }

    /// The project's git folder, from any folder in it; a worktree's own and the shared one.
    private static func folder(_ cwd: String) -> (own: String, common: String)? {
        guard cwd.hasPrefix("/") else { return nil }
        var at = URL(fileURLWithPath: cwd).standardizedFileURL.path
        for _ in 0 ..< 40 {
            let git = at == "/" ? "/.git" : at + "/.git"
            var dir: ObjCBool = false
            if FileManager.default.fileExists(atPath: git, isDirectory: &dir) {
                if dir.boolValue { return (git, git) }
                guard let line = read(git), line.hasPrefix("gitdir:") else { return nil }
                let to = line.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines), own = to.hasPrefix("/") ? to : at + "/" + to
                guard let c = read(own + "/commondir")?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty else { return (own, own) }
                return (own, c.hasPrefix("/") ? c : own + "/" + c)
            }
            if at == "/" { return nil }
            at = (at as NSString).deletingLastPathComponent
        }
        return nil
    }

    private static func read(_ path: String) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), a[.type] as? FileAttributeType == .typeRegular,
              (a[.size] as? Int ?? 0) <= 1 << 18 else { return nil }
        return (try? Data(contentsOf: URL(fileURLWithPath: path))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The few lines of git's config that matter here.
    static func parse(_ config: String) -> (remotes: [String: String], remote: [String: String], push: [String: String], defaultPush: String?) {
        var remotes: [String: String] = [:], remote: [String: String] = [:], push: [String: String] = [:], all: String?
        var kind = "", name = ""
        for raw in config.split(whereSeparator: \.isNewline) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("[") {
                kind = l.dropFirst().prefix { !$0.isWhitespace && $0 != "\"" && $0 != "]" }.lowercased()
                name = l.firstIndex(of: "\"").flatMap { a in l.lastIndex(of: "\"").flatMap { b in a < b ? String(l[l.index(after: a) ..< b]) : nil } } ?? ""
                continue
            }
            guard let eq = l.firstIndex(of: "=") else { continue }
            let key = l[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = l[l.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
            switch (kind, key) {
            case ("remote", "url") where remotes[name] == nil: remotes[name] = value
            case ("remote", "pushdefault"): all = value
            case ("branch", "remote"): remote[name] = value
            case ("branch", "pushremote"): push[name] = value
            default: break
            }
        }
        return (remotes, remote, push, all)
    }
}

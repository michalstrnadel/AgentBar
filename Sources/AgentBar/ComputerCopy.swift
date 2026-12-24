import Foundation

/// What of a project goes into a one-use computer, and what may come out.
/// In: a copy of the files git tracks or would, never one that names a secret.
/// Out: one regular file at a time, asked for by name, under a name made here.
enum ComputerCopy {
    static let inside = "/home/computer/project"
    static let most: Int64 = 400 << 20
    static let largest: Int64 = 50 << 20
    static let mostFiles = 30_000

    struct Plan: Equatable {
        var top: String
        var files: [String] = []
        var bytes: Int64 = 0
        /// Left out for their name; the agent is told, so that it does not wonder.
        var secrets: [String] = []
        var large: [String] = []
    }

    /// Nil when there is no project here to copy: not a git checkout, or one that is
    /// the home folder itself.
    static func plan(_ folder: String, home: String = NSHomeDirectory()) throws -> Plan? {
        guard let raw = WorkDiff.git(["-c", "core.fsmonitor=false", "rev-parse", "--show-toplevel"], in: folder) else { return nil }
        let top = raw.trimmingCharacters(in: .newlines)
        let real = URL(fileURLWithPath: top).resolvingSymlinksInPath().path
        guard top.hasPrefix("/"), top != "/", real != URL(fileURLWithPath: home).resolvingSymlinksInPath().path else { return nil }
        // A repository's own settings may name another folder as its top (`core.worktree`).
        let from = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        guard from == real || from.hasPrefix(real + "/") else { return nil }
        guard let list = WorkDiff.git(["-c", "core.fsmonitor=false", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: top, timeout: 30)
        else { throw ComputerTrouble("Git did not list the project's files") }
        return try sift(list.split(separator: "\0").map(String.init), top: top)
    }

    static func sift(_ names: [String], top: String) throws -> Plan {
        var p = Plan(top: top)
        for n in Set(names).sorted() {
            guard !n.hasPrefix("/"), !n.split(separator: "/").contains("..") else { continue }
            guard !isSecret(n) else { p.secrets.append(n); continue }
            var s = stat()
            guard lstat(top + "/" + n, &s) == 0, [S_IFREG, S_IFLNK].contains(s.st_mode & S_IFMT) else { continue }
            guard s.st_size <= largest else { p.large.append(n); continue }
            p.files.append(n)
            p.bytes += s.st_size
            guard p.bytes <= most, p.files.count <= mostFiles else {
                throw ComputerTrouble("The project is too large to copy. Put in what is needed with `agentbar computer put`")
            }
        }
        return p
    }

    private static let keys = [".key", ".pfx", ".p8", ".jks", ".keystore", ".kdbx", ".mobileprovision", ".ppk"]

    /// The rules the approval card goes by (`BlastRadius`), and key files by their ending.
    static func isSecret(_ path: String) -> Bool {
        let p = "/" + path.lowercased()
        return BlastRadius.secretPaths.contains { p.contains($0) } || keys.contains { p.hasSuffix($0) }
            || ["/id_dsa", "/id_ecdsa", "/.git-credentials", "/.docker/config.json"].contains { p.hasSuffix($0) }
    }

    /// The tar program and its list, fed straight into the computer: links go as links.
    static func feed(_ files: [String], from top: String) -> ComputerShell.Feed {
        .program("/usr/bin/tar", ["-c", "-f", "-", "--format", "pax", "--no-mac-metadata", "--no-xattrs", "--no-acls", "--no-fflags",
                                  "--uid", "1000", "--gid", "1000", "--uname", "", "--gname", "", "-n", "--null", "-C", top, "-T", "-"],
                 list: Data((files.map { "./" + $0 }.joined(separator: "\0") + "\0").utf8))
    }

    static func unpack(at folder: String) -> [String] { ["tar", "-x", "-f", "-", "--no-same-owner", "-C", folder] }

    /// What an agent asked to put in, or why not: only from its own project or a
    /// temporary folder, whatever a link along the way says.
    static func offered(_ path: String, cwd: String, top: String?) throws -> (folder: String, files: [String]) {
        let real = URL(fileURLWithPath: path.hasPrefix("/") ? path : cwd + "/" + path).standardizedFileURL.resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let places = [top, "/private/tmp", "/tmp", NSTemporaryDirectory(), "/private/var/folders"].compactMap { $0 }
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }.filter { $0 != home && $0 != "/" && !$0.isEmpty }
        guard places.contains(where: { real.hasPrefix($0 + "/") }) else {
            throw ComputerTrouble("Only files of this project or a temporary folder can go in")
        }
        guard !isSecret(real) else { throw ComputerTrouble("That names a secret, and those never go in") }
        var s = stat()
        guard lstat(real, &s) == 0 else { throw ComputerTrouble("There is no such file") }
        let folder = (real as NSString).deletingLastPathComponent, name = (real as NSString).lastPathComponent
        if s.st_mode & S_IFMT == S_IFREG {
            guard s.st_size <= most else { throw ComputerTrouble("That file is too large") }
            return (folder, [name])
        }
        guard s.st_mode & S_IFMT == S_IFDIR else { throw ComputerTrouble("That is not a file") }
        var found: [String] = []
        for case let u as String in FileManager.default.enumerator(atPath: real) ?? .init() {
            if u.split(separator: "/").contains(where: { $0 == ".git" || $0 == "node_modules" }) { continue }
            found.append(name + "/" + u)
            guard found.count <= mostFiles * 2 else { throw ComputerTrouble("That folder has too many files") }
        }
        return (folder, try sift(found, top: folder).files)
    }

    /// The name a file from inside gets here: its last part, without anything that hides
    /// or turns text around, never one that is there already.
    static func landing(_ path: String, in folder: URL) -> URL {
        let last = PhoneSnapshot.plain((path as NSString).lastPathComponent).replacingOccurrences(of: ":", with: "-")
        var name = String(last.drop { $0 == "." || $0 == "/" }.prefix(120))
        if name.isEmpty { name = "file" }
        var u = folder.appendingPathComponent(name), i = 2
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        while FileManager.default.fileExists(atPath: u.path) {
            u = folder.appendingPathComponent("\(base)-\(i)" + (ext.isEmpty ? "" : "." + ext))
            i += 1
        }
        return u
    }

    /// An open, empty file only we can read, marked as come from elsewhere like a
    /// download, so macOS asks before it runs.
    static func create(_ u: URL) throws -> FileHandle {
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(u.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ComputerTrouble("It could not be written on the Mac") }
        let mark = "0083;\(String(Int(Date().timeIntervalSince1970), radix: 16));AgentBar;"
        _ = mark.withCString { setxattr(u.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

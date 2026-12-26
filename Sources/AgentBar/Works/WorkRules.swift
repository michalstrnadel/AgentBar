import Foundation

/// Which of the files an agent wrote are documents it made for the person, rather than a
/// part of the work itself. Pure: a path and how it was made go in.
///
/// - **Finished documents** (PDF, Word, Excel, PowerPoint and their like) always are. Nobody
///   writes a program in one.
/// - **Loose ones** (Markdown, web pages, text, tables, pictures) are when the session made
///   them new, outside a temporary folder. In a project they also must not have a name the
///   project itself needs (README, CLAUDE.md, index.html), nor stand among its code.
/// - Never anything hidden, in the system or in a Library folder, or that names a secret.
enum WorkRules {
    typealias Kind = LinkWorks.Kind

    /// Where a session works, on whose Mac.
    struct Ground {
        /// Both as the disk has them, without a link.
        var home: String
        var work: String
        /// Where files are put to be forgotten.
        var temporary = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
        func forgets(_ path: String) -> Bool { temporary.contains { path.hasPrefix($0) } }
    }

    /// Keynote's `.key` is not here: by its name it could be a private key.
    static let kinds: [String: Kind] = [
        "pdf": .pdf, "docx": .word, "doc": .word, "rtf": .word, "odt": .word, "pages": .word,
        "xlsx": .sheet, "xls": .sheet, "ods": .sheet, "numbers": .sheet,
        "pptx": .slides, "ppt": .slides, "odp": .slides,
        "html": .page, "htm": .page, "md": .markdown, "markdown": .markdown, "csv": .table, "tsv": .table, "txt": .text,
        "png": .picture, "jpg": .picture, "jpeg": .picture, "gif": .picture, "webp": .picture, "heic": .picture,
    ]
    static func kind(_ path: String) -> Kind? { kinds[(path as NSString).pathExtension.lowercased()] }
    static func isFinished(_ k: Kind) -> Bool { [.pdf, .word, .sheet, .slides].contains(k) }

    /// Names a project keeps for itself, without their ending.
    private static let ownNames: Set<String> = [
        "readme", "changelog", "changes", "history", "contributing", "license", "licence", "notice", "third_party_notices", "security", "code_of_conduct",
        "support", "authors", "codeowners", "claude", "claude.local", "agents", "gemini", "copilot-instructions", "skill", "memory", "index", "404", "robots", "humans",
        "requirements", "requirements-dev", "constraints", "cmakelists", "pull_request_template", "issue_template",
    ]
    /// Folders of a project that hold its code, its tests or what it is built from.
    private static let ownFolders: Set<String> = [
        "src", "source", "sources", "lib", "app", "apps", "packages", "components", "pages", "views", "templates", "layouts", "partials", "routes",
        "test", "tests", "spec", "specs", "fixtures", "mocks", "snapshots", "__tests__", "__snapshots__", "testdata", "e2e",
        "public", "static", "assets", "resources", "images", "img", "icons", "web", "www", "site", "content", "i18n", "locales", "l10n",
        "log", "logs", "tmp", "temp", "cache", "node_modules", "vendor", "third_party", "build", "dist", "target", "coverage", "venv", "site-packages", "migrations", "skills", "agents", "commands", "prompts",
    ]

    /// `path` is absolute and has no link in it. `top` is the project it is in, if any.
    static func isDocument(_ path: String, top: String?, on g: Ground) -> Bool {
        guard let kind = kind(path), isAllowed(path, on: g) else { return false }
        guard !isFinished(kind) else { return true }
        guard !g.forgets(path) else { return false }
        guard let top, path.hasPrefix(top + "/") else { return true }
        let parts = path.dropFirst(top.count + 1).lowercased().split(separator: "/").map(String.init)
        guard let last = parts.last, !ownNames.contains((last as NSString).deletingPathExtension) else { return false }
        return !parts.dropLast().contains { ownFolders.contains($0) }
    }

    /// Whether such a file may ever leave the Mac. Asked for the list, and again when it is read.
    static func isAllowed(_ path: String, on g: Ground) -> Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0), !path.contains("/../"), !path.contains("/./"), !ComputerCopy.isSecret(path) else { return false }
        let home = g.home, work = g.work
        let inHome = path.hasPrefix(home + "/"), inWork = work.count > 1 && work != home && path.hasPrefix(work + "/")
        guard inHome || inWork || g.forgets(path) else { return false }
        var rest = inHome ? String(path.dropFirst(home.count)) : path
        // Two hidden folders are where agents get a copy of the project to work in.
        for copies in [#"^(.*)/\.claude/worktrees/[^/.][^/]*/"#, #"^(.*)/\.worktrees/[^/.][^/]*/"#] {
            rest = rest.replacingOccurrences(of: copies, with: "$1/", options: .regularExpression)
        }
        guard !rest.contains("/.") else { return false }
        // Settings and caches, but not iCloud Drive and its like, which also live in there.
        guard inHome, rest.hasPrefix("/Library/") else { return !rest.hasPrefix("/Library/") && !rest.hasPrefix("/System/") }
        return rest.hasPrefix("/Library/Mobile Documents/") || rest.hasPrefix("/Library/CloudStorage/")
    }

    /// The project a file is in: the nearest folder above it with a `.git`.
    static func top(of path: String) -> String? {
        var d = (path as NSString).deletingLastPathComponent
        while d.count > 1 {
            if access(d + "/.git", F_OK) == 0 { return d }
            d = (d as NSString).deletingLastPathComponent
        }
        return nil
    }

    // MARK: - Out of a command

    private static let endings = kinds.keys.sorted { $0.count > $1.count }.joined(separator: "|")
    /// A file's name in quotes, or a word with its blanks escaped.
    private static let named = try! NSRegularExpression(
        pattern: #""([^"\n]{1,400}?\.(?:E))"|'([^'\n]{1,400}?\.(?:E))'|((?:\\ |[^\s"'`<>|;&()=,\[\]\\]){1,400}\.(?:E))(?![A-Za-z0-9_/-]|\.[A-Za-z0-9])"#.replacingOccurrences(of: "E", with: endings), options: .caseInsensitive)
    /// What stands before the name of a file a command writes.
    private static let writes = try! NSRegularExpression(pattern: #"(?:>|\btee(?: -a)?|\s-o|\s--out(?:put|file)?)[ =]?\s*$"#)

    /// The documents a text names. From a command's own text also loose ones, but only where
    /// it says that it writes them; from what it printed the finished kinds only.
    static func names(in text: String, printed: Bool) -> [String] {
        let t = text as NSString
        var out: [String] = []
        for m in named.matches(in: text, range: NSRange(location: 0, length: t.length)) {
            let r = (1 ... 3).map { m.range(at: $0) }.first { $0.location != NSNotFound }!
            let name = t.substring(with: r).replacingOccurrences(of: "\\ ", with: " ")
            guard let k = kind(name), !out.contains(name) else { continue }
            if !isFinished(k) {
                // Text a command puts aside is nearly always a log.
                guard k != .text else { continue }
                let from = max(0, m.range.location - 16)
                let before = t.substring(with: NSRange(location: from, length: m.range.location - from))
                guard !printed, writes.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil else { continue }
            }
            out.append(name)
            if out.count == 40 { break }
        }
        return out
    }

    private static let moves = try! NSRegularExpression(pattern: #"(?:^|&&|;|\n|\()\s*cd\s+(?:"([^"\n]+)"|'([^'\n]+)'|((?:\\ |[^\s;&|)])+))"#)
    /// Where a command may have been when it named a file: where it began, and wherever it went.
    static func places(_ command: String, cwd: String, home: String) -> [String] {
        let t = command as NSString
        var out = [cwd]
        for m in moves.matches(in: command, range: NSRange(location: 0, length: t.length)).prefix(8) {
            let r = (1 ... 3).map { m.range(at: $0) }.first { $0.location != NSNotFound }!
            out.append(absolute(t.substring(with: r).replacingOccurrences(of: "\\ ", with: " "), in: out.last!, home: home))
        }
        return out.filter { $0.hasPrefix("/") }
    }

    static func absolute(_ path: String, in cwd: String, home: String) -> String {
        var p = path
        for h in ["~/", "$HOME/", "${HOME}/"] where p.hasPrefix(h) { p = home + "/" + p.dropFirst(h.count) }
        return p.hasPrefix("/") ? p : cwd + "/" + p
    }

    /// Without a link, `..` or a double slash in it: the folder as the disk has it, and the
    /// file's own name. Nil when there is no such folder.
    static func real(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let name = (path as NSString).lastPathComponent
        guard ![".", "..", "/", ""].contains(name), let r = realpath((path as NSString).deletingLastPathComponent, nil) else { return nil }
        defer { free(r) }
        let folder = String(cString: r)
        return folder == "/" ? "/" + name : folder + "/" + name
    }
}

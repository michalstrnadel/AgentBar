import Foundation

/// Where the agents on this Mac look for what they should know: their own documented
/// places (`docs/memory.md` has the list and where each is documented), everywhere and
/// per project. Only names places; what is really there, and whose, is
/// `AgentMemoryStore`'s to find out.
struct AgentMemoryPlaces {
    struct Project: Equatable {
        var name: String
        var cwd: String
    }

    struct Found {
        var url: URL
        var agents: [String]
        var kind: LinkMemory.Kind
        /// Nil for what holds everywhere.
        var project: String?
        /// The folder the file has to be in once every link is followed, or nil where
        /// the person's own setup decides: a repository, and a folder agents write to,
        /// may hold a link somebody else made.
        var fence: URL?
        /// The project's folder, "" for what holds everywhere.
        var top = ""
        /// Why it is not to be changed from the phone, whatever is in it.
        var lock: String?
    }

    static let order = ["claude", "codex", "cursor", "gemini", "copilot", "antigravity", "qwen", "opencode"]
    static let generated = "Codex writes this one itself"
    static let managed = "Set by your organization"

    var home: URL
    var environment: [String: String]
    var claudeDirs: [URL]
    /// The agents this Mac has. A file read only by others still names who it is for.
    var present: Set<String>
    /// Replaced in tests.
    var policy = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode/CLAUDE.md")

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment, seen: Set<String> = []) {
        self.home = home
        self.environment = environment
        claudeDirs = PluginInventory.liveConfigDirs(home: home, environment: environment)
        present = seen
        for (agent, dir) in [("codex", codex), ("cursor", at(".cursor")), ("gemini", at(".gemini")), ("copilot", copilot),
                             ("antigravity", at(".gemini/antigravity")), ("antigravity", at(".gemini/antigravity-cli")),
                             ("qwen", at(".qwen")), ("opencode", at(".config/opencode"))] where Self.isFolder(dir) {
            present.insert(agent)
        }
        if !claudeDirs.isEmpty { present.insert("claude") }
    }

    private func at(_ path: String) -> URL { home.appendingPathComponent(path) }
    private func dir(_ variable: String, _ path: String) -> URL {
        guard let v = environment[variable], v.hasPrefix("/") else { return at(path) }
        return URL(fileURLWithPath: v)
    }
    private var codex: URL { dir("CODEX_HOME", ".codex") }
    private var copilot: URL { dir("COPILOT_HOME", ".copilot") }

    /// Of all who read a file, the ones this Mac has.
    func here(_ agents: [String]) -> [String] {
        let some = agents.filter(present.contains)
        return some.isEmpty ? agents : some
    }

    // MARK: - Everywhere

    func everywhere() -> [Found] {
        var out: [Found] = []
        func add(_ url: URL, _ agents: [String], _ kind: LinkMemory.Kind = .instructions, fence: URL? = nil, lock: String? = nil) {
            guard Self.exists(url) else { return }
            out.append(Found(url: url, agents: agents, kind: kind, project: nil, fence: fence, lock: lock))
        }
        add(policy, ["claude"], lock: Self.managed)
        // OpenCode takes Claude's file only while it has none of its own.
        let openCode = at(".config/opencode/AGENTS.md")
        for d in claudeDirs {
            let main = d.standardizedFileURL == at(".claude").standardizedFileURL
            add(d.appendingPathComponent("CLAUDE.md"), main && present.contains("opencode") && !Self.exists(openCode) ? ["claude", "opencode"] : ["claude"])
            for f in Self.files(in: d.appendingPathComponent("rules"), [".md"], deep: 3) { add(f, ["claude"]) }
        }
        let override = codex.appendingPathComponent("AGENTS.override.md")
        add((try? Data(contentsOf: override).isEmpty) == false ? override : codex.appendingPathComponent("AGENTS.md"), ["codex"])
        for name in ["memories", "memories_v2"] {
            let folder = codex.appendingPathComponent(name)
            for f in Self.files(in: folder, [".md"], deep: 1) {
                add(f, ["codex"], f.lastPathComponent == "MEMORY.md" ? .index : .memory, fence: folder, lock: Self.generated)
            }
        }
        for f in Self.files(in: codex, [".sqlite"], deep: 1) where f.lastPathComponent.hasPrefix("memories") {
            add(f, ["codex"], .memory, fence: codex, lock: "A database only Codex can read")
        }
        for name in Set(geminiNames + ["GEMINI.md"]).sorted() {
            add(at(".gemini/" + name), (geminiNames.contains(name) ? ["gemini"] : []) + (name == "GEMINI.md" ? ["antigravity"] : []))
        }
        for p in ["AGENTS.md", "config/AGENTS.md", "config/GEMINI.md"] { add(at(".gemini/" + p), ["antigravity"]) }
        for f in Self.files(in: at(".gemini/config/rules"), [".md"], deep: 1) { add(f, ["antigravity"]) }
        add(copilot.appendingPathComponent("copilot-instructions.md"), ["copilot"])
        for f in Self.files(in: copilot.appendingPathComponent("instructions"), [".instructions.md"], deep: 3) { add(f, ["copilot"]) }
        add(at(".qwen/QWEN.md"), ["qwen"])
        add(openCode, ["opencode"])
        return out
    }

    /// `context.fileName` in Gemini's settings, or its default.
    private var geminiNames: [String] {
        guard let d = try? Data(contentsOf: at(".gemini/settings.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let v = (o["context"] as? [String: Any])?["fileName"] else { return ["GEMINI.md"] }
        let names = (v as? [String] ?? [v as? String].compactMap { $0 }).filter { !$0.isEmpty && !$0.contains("/") && $0 != ".." }
        return names.isEmpty ? ["GEMINI.md"] : names
    }

    // MARK: - One project

    func project(_ p: Project) -> [Found] {
        let cwd = URL(fileURLWithPath: p.cwd).standardizedFileURL
        guard p.cwd.hasPrefix("/"), cwd.path != "/", Self.isFolder(cwd) else { return [] }
        let (top, main) = Self.root(of: cwd, below: home)
        let root = main ?? top ?? cwd
        let rest = top.map { String(cwd.path.dropFirst($0.path.count)) } ?? ""
        // From the project down to where the agent stands…
        var dirs = [root]
        for part in rest.split(separator: "/") { dirs.append(dirs.last!.appendingPathComponent(String(part))) }
        // …and above it, where several agents look too, up to the home folder.
        var above: [URL] = []
        let homePath = home.standardizedFileURL.path
        if root.path.hasPrefix(homePath + "/") {
            var d = root.deletingLastPathComponent()
            while d.path.hasPrefix(homePath) { above.append(d); if d.path == homePath { break }; d = d.deletingLastPathComponent() }
        }
        let isHome = root.path == homePath
        let name = p.name.isEmpty || cwd != root ? root.lastPathComponent : p.name
        let claudeHasOwn = (dirs + above).contains { d in
            ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md"].contains {
                Self.exists(d.appendingPathComponent($0)) && !(d.path == homePath && $0 == ".claude/CLAUDE.md")
            }
        }
        var out: [Found] = []
        for d in dirs { out += level(d, name: isHome ? nil : name, top: root, claudeReadsAgents: !claudeHasOwn, above: isHome) }
        for d in above {
            out += level(d, name: d.path == homePath ? nil : d.lastPathComponent, top: d, claudeReadsAgents: !claudeHasOwn, above: true)
        }
        if !isHome { out += notes(root: root, cwd: cwd, name: name) }
        return out
    }

    private func level(_ d: URL, name: String?, top: URL, claudeReadsAgents: Bool, above: Bool) -> [Found] {
        var out: [Found] = []
        // What lies in the home folder itself is the person's own, links included.
        let fence = name == nil ? nil : top
        func add(_ url: URL, _ agents: [String]) {
            guard Self.exists(url) else { return }
            out.append(Found(url: url, agents: agents, kind: .instructions, project: name, fence: fence,
                             top: name == nil ? "" : top.path, lock: nil))
        }
        func file(_ path: String, _ agents: [String]) { add(d.appendingPathComponent(path), agents) }
        let agentsMD = Self.exists(d.appendingPathComponent("AGENTS.md"))
        file("CLAUDE.md", ["claude"] + (above ? [] : ["copilot"]) + (agentsMD ? [] : ["opencode"]))
        file("CLAUDE.local.md", ["claude"])
        if name != nil { file(".claude/CLAUDE.md", above ? ["claude"] : ["claude", "copilot"]) }
        let shared = (claudeReadsAgents ? ["claude"] : []) + ["opencode"]
        guard !above else {
            file("AGENTS.md", shared)
            for n in geminiNames { file(n, ["gemini"]) }
            return out
        }
        let override = Self.exists(d.appendingPathComponent("AGENTS.override.md"))
        file("AGENTS.override.md", ["codex"])
        file("AGENTS.md", shared + (override ? [] : ["codex"]) + ["cursor", "copilot", "qwen", "antigravity"])
        for n in Set(geminiNames + ["GEMINI.md"]).sorted() {
            file(n, (geminiNames.contains(n) ? ["gemini"] : []) + (n == "GEMINI.md" ? ["antigravity", "copilot"] : []))
        }
        file("QWEN.md", ["qwen"])
        file(".qwen/QWEN.local.md", ["qwen"])
        file(".github/copilot-instructions.md", ["copilot"])
        file(".agents/AGENTS.md", ["antigravity"])
        file(".agents/GEMINI.md", ["antigravity"])
        for (path, ends, deep, agent) in [(".claude/rules", ".md", 3, "claude"), (".cursor/rules", ".mdc", 3, "cursor"),
                                          (".github/instructions", ".instructions.md", 3, "copilot"), (".agents/rules", ".md", 1, "antigravity")] {
            for f in Self.files(in: d.appendingPathComponent(path), [ends], deep: deep) { add(f, [agent]) }
        }
        return out
    }

    /// Claude Code's own notes about the project: one folder per repository, shared by
    /// its worktrees, under every config folder.
    private func notes(root: URL, cwd: URL, name: String) -> [Found] {
        var out: [Found] = []
        for d in claudeDirs {
            var folders: [(URL, String?)] = Set([root.path, cwd.path, AgentMemoryStore.resolve(root)?.path ?? root.path]).sorted().map {
                (d.appendingPathComponent("projects/\(WeightReader.slugify($0))/memory"), name)
            }
            if let own = Self.autoMemory(d, home: home) { folders = [(own, nil)] }
            for (folder, project) in folders {
                for f in Self.files(in: folder, [".md"], deep: 1) {
                    out.append(Found(url: f, agents: ["claude"], kind: f.lastPathComponent == "MEMORY.md" ? .index : .memory,
                                     project: project, fence: folder,
                                     top: project == nil ? "" : root.path, lock: nil))
                }
            }
        }
        return out
    }

    /// `autoMemoryDirectory` from the person's own settings. A project's settings may
    /// name one too, but a repository does not choose what the phone is shown.
    private static func autoMemory(_ config: URL, home: URL) -> URL? {
        guard let d = try? Data(contentsOf: config.appendingPathComponent("settings.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let p = o["autoMemoryDirectory"] as? String else { return nil }
        if p.hasPrefix("~/") { return home.appendingPathComponent(String(p.dropFirst(2))) }
        return p.hasPrefix("/") && p != "/" ? URL(fileURLWithPath: p) : nil
    }

    // MARK: - Looking

    /// The folder with `.git` at or above `cwd` (never the home folder itself), and for
    /// a worktree the repository it belongs to: ten lanes have one set of instructions.
    static func root(of cwd: URL, below home: URL) -> (top: URL?, main: URL?) {
        var d = cwd
        for _ in 0..<40 where d.path != "/" && d.path != home.standardizedFileURL.path {
            let git = d.appendingPathComponent(".git")
            if isFolder(git) { return (d, nil) }
            if let s = try? String(contentsOf: git, encoding: .utf8), s.hasPrefix("gitdir:") {
                let path = s.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
                if let r = path.range(of: "/.git/worktrees/"), path.hasPrefix("/") {
                    let main = URL(fileURLWithPath: String(path[..<r.lowerBound])).standardizedFileURL
                    if isFolder(main) { return (d, main) }
                }
                return (d, nil)
            }
            d = d.deletingLastPathComponent()
        }
        return (nil, nil)
    }

    static func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }
    static func isFolder(_ u: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue
    }

    /// Files by ending, in name order: at most 200 from one place, and no deeper than asked.
    static func files(in dir: URL, _ endings: [String], deep: Int, limit: Int = 200) -> [URL] {
        guard deep > 0, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [URL] = []
        for n in names.sorted() where !n.hasPrefix(".") {
            guard out.count < limit else { break }
            let u = dir.appendingPathComponent(n)
            if isFolder(u) { out += files(in: u, endings, deep: deep - 1, limit: limit - out.count) }
            else if endings.contains(where: { n.lowercased().hasSuffix($0) }) { out.append(u) }
        }
        return out
    }
}

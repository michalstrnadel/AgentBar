import Foundation
import Testing
@testable import AgentBar

/// Collision Radar: two live sessions on one file, or in one checkout. Found across
/// agents, not fooled by spellings or worktrees, gone once it is old or a session
/// has ended — and only ever a line on the row.
@Suite struct CollisionsTests {
    /// A real folder of its own per test: they run in parallel.
    private final class Sandbox {
        let root: URL
        init() throws {
            let base = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("collisions-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            root = base
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        /// A checkout: a folder with a `.git` directory.
        func repo(_ name: String) throws -> String {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"),
                                                    withIntermediateDirectories: true)
            return dir.path
        }

        /// A linked worktree: a folder whose `.git` is a file pointing back.
        func worktree(_ name: String, of repo: String) throws -> String {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "gitdir: \(repo)/.git/worktrees/\(name)\n"
                .write(to: dir.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
            return dir.path
        }

        func file(_ path: String) throws {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
        }

        /// A row as a hook writes it, read back through the real decoder.
        func session(_ id: String, agent: String, state: String = "tool", project: String = "webshop",
                     cwd: String, edits: [(String, TimeInterval)] = [], pid: Int32 = 0,
                     ts: TimeInterval = 5_000, extra: [String: Any] = [:]) throws -> Session {
            var o: [String: Any] = ["agent": agent, "state": state, "project": project, "cwd": cwd,
                                    "ts": ts, "pid": Int(pid), "started": true,
                                    "edits": edits.map { ["path": $0.0, "ts": $0.1] }]
            for (k, v) in extra { o[k] = v }
            let dir = root.appendingPathComponent("state")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(id).json")
            try JSONSerialization.data(withJSONObject: o).write(to: url)
            return try #require(Session(fileURL: url))
        }
    }

    private let disk = Collisions.Paths(canonical: Collisions.canonical, toplevel: Collisions.toplevel)
    private func detect(_ s: [Session], now: TimeInterval = 5_000) -> [String: Collisions.Mark] {
        Collisions.detect(s, now: now, paths: disk, isLive: { _ in true })
    }

    // MARK: - Files

    @Test func twoAgentsOnOneFileCollide() throws {
        let box = try Sandbox()
        let repo = try box.repo("webshop")
        try box.file(repo + "/src/auth.ts")
        let claude = try box.session("a", agent: "claude", cwd: repo, edits: [(repo + "/src/auth.ts", 4_700)])
        let codex = try box.session("b", agent: "codex", project: "webshop", cwd: repo,
                                    edits: [(repo + "/src/auth.ts", 4_820)])
        let marks = detect([claude, codex])
        #expect(marks["a"]?.kind == .file)
        #expect(marks["a"]?.note == "also editing auth.ts: Codex · webshop")
        #expect(marks["a"]?.target == "b")
        #expect(marks["b"]?.note == "also editing auth.ts: Claude · webshop")
        #expect(marks["b"]?.target == "a")
    }

    @Test func twoSessionsOfOneAgentAreToldApart() throws {
        let box = try Sandbox()
        let repo = try box.repo("api")
        let a = try box.session("a", agent: "claude", project: "api", cwd: repo, edits: [(repo + "/x.swift", 4_900)])
        let b = try box.session("b", agent: "claude", project: "api", cwd: repo, edits: [(repo + "/x.swift", 4_950)])
        #expect(detect([a, b])["a"]?.note == "also editing x.swift: another Claude · api")
    }

    /// A symbolic link, `/private` in front of `/var`, `..` in the middle: one file.
    @Test func spellingsOfOneFileAreOneFile() throws {
        let box = try Sandbox()
        let repo = try box.repo("real")
        try box.file(repo + "/Sources/Auth.swift")
        let link = box.root.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: repo)
        // NSTemporaryDirectory is under /var, which is a link to /private/var.
        let privateSpelling = repo.hasPrefix("/var/") ? "/private" + repo : repo
        let a = try box.session("a", agent: "claude", cwd: repo,
                                edits: [(link + "/Sources/../Sources/Auth.swift", 4_800)])
        let b = try box.session("b", agent: "codex", cwd: repo,
                                edits: [(privateSpelling + "/Sources/Auth.swift", 4_900)])
        let marks = detect([a, b])
        #expect(marks["a"]?.kind == .file)
        #expect(marks["b"]?.kind == .file)
        // A file deleted since still names the same place, through its folder.
        #expect(Collisions.canonical(link + "/Sources/Gone.swift")
                == Collisions.canonical(repo) + "/Sources/Gone.swift")
    }

    // MARK: - Trees

    /// Separate worktrees are how parallel agents should run: neither the same
    /// relative file nor the same repository makes them collide.
    @Test func worktreesOfOneRepoDoNotCollide() throws {
        let box = try Sandbox()
        let repo = try box.repo("app")
        let wt = try box.worktree("app-feature", of: repo)
        let a = try box.session("a", agent: "claude", cwd: repo, edits: [(repo + "/src/auth.ts", 4_900)])
        let b = try box.session("b", agent: "codex", cwd: wt, edits: [(wt + "/src/auth.ts", 4_950)])
        #expect(detect([a, b]).isEmpty)
        // A worktree nested inside the checkout (`.claude/worktrees/…`) is its own tree too.
        let nested = try box.worktree("app/.claude/worktrees/agent-1", of: repo)
        let c = try box.session("c", agent: "claude", cwd: nested, edits: [(nested + "/README.md", 4_950)])
        #expect(detect([a, c]).isEmpty)
    }

    @Test func oneCheckoutTwoFilesIsATreeOverlap() throws {
        let box = try Sandbox()
        let repo = try box.repo("shop")
        let a = try box.session("a", agent: "claude", project: "shop", cwd: repo,
                                edits: [(repo + "/src/cart.ts", 4_900)])
        let b = try box.session("b", agent: "codex", project: "shop", cwd: repo + "/src",
                                edits: [(repo + "/src/pay.ts", 4_950)])
        let marks = detect([a, b])
        #expect(marks["a"]?.kind == .tree)
        #expect(marks["a"]?.note == "same working tree: Codex · shop")
        #expect(marks["a"]?.path == Collisions.canonical(repo))
        #expect(marks["b"]?.kind == .tree)
    }

    /// The same file outranks the same tree; a third session in the tree on
    /// another file gets the quieter mark, naming both.
    @Test func aFileCollisionOutranksATreeOverlap() throws {
        let box = try Sandbox()
        let repo = try box.repo("shop")
        let a = try box.session("a", agent: "claude", cwd: repo, edits: [(repo + "/auth.ts", 4_900)])
        let b = try box.session("b", agent: "codex", cwd: repo, edits: [(repo + "/auth.ts", 4_960)])
        let c = try box.session("c", agent: "claude", cwd: repo, edits: [(repo + "/other.ts", 4_950)])
        let marks = detect([a, b, c])
        #expect(marks["a"]?.kind == .file)
        #expect(marks["b"]?.kind == .file)
        #expect(marks["c"]?.kind == .tree)
        #expect(marks["c"]?.others.map(\.id) == ["b", "a"])   // newest first
        #expect(marks["c"]?.note == "same working tree: Codex · webshop +1")
    }

    /// A session in two shared trees keeps the busier one, whichever the dictionary
    /// visits first. Until 1.68.2 the loop skipped a session once it had any mark, so
    /// the second tree was never weighed and the winner was down to hashing.
    @Test func aSessionInTwoSharedTreesKeepsTheBusier() throws {
        for _ in 0..<8 {   // hashing is seeded per process; vary the ids' order too
            let box = try Sandbox()
            let quiet = try box.repo("quiet")
            let busy = try box.repo("busy")
            let a = try box.session("a", agent: "claude", cwd: quiet,
                                    edits: [(quiet + "/x.ts", 4_990), (busy + "/y.ts", 4_900)])
            let b = try box.session("b", agent: "codex", cwd: quiet, edits: [(quiet + "/z.ts", 4_980)])
            let c = try box.session("c", agent: "gemini", cwd: busy, edits: [(busy + "/p.ts", 4_950)])
            let d = try box.session("d", agent: "cursor", cwd: busy, edits: [(busy + "/q.ts", 4_940)])
            let marks = detect([a, b, c, d].shuffled())
            #expect(marks["a"]?.kind == .tree)
            #expect(marks["a"]?.path == Collisions.canonical(busy))
            #expect(marks["a"]?.others.map(\.id) == ["c", "d"])
        }
    }

    /// Two shared trees, equally busy: the newer neighbour wins.
    @Test func twoEquallyBusyTreesKeepTheNewer() throws {
        let box = try Sandbox()
        let one = try box.repo("one")
        let two = try box.repo("two")
        let a = try box.session("a", agent: "claude", cwd: one,
                                edits: [(one + "/x.ts", 4_990), (two + "/y.ts", 4_900)])
        let b = try box.session("b", agent: "codex", cwd: one, edits: [(one + "/z.ts", 4_800)])
        let c = try box.session("c", agent: "gemini", cwd: two, edits: [(two + "/p.ts", 4_950)])
        #expect(detect([a, b, c])["a"]?.path == Collisions.canonical(two))
    }

    /// An agent that reports no edits counts in its directory's tree while it
    /// works — and not once it stops.
    @Test func anAgentWithoutEditsCountsWhileWorking() throws {
        let box = try Sandbox()
        let repo = try box.repo("site")
        let claude = try box.session("a", agent: "claude", cwd: repo, edits: [(repo + "/index.html", 4_900)])
        let gemini = try box.session("g", agent: "gemini", state: "thinking", cwd: repo + "/docs")
        #expect(detect([claude, gemini])["g"]?.kind == .tree)
        #expect(detect([claude, gemini])["a"]?.note == "same working tree: Gemini · webshop")
        let resting = try box.session("g", agent: "gemini", state: "done", cwd: repo)
        #expect(detect([claude, resting]).isEmpty)
        // A Claude session that has not edited yet is not "editing" just by working.
        let idle = try box.session("c", agent: "claude", state: "thinking", cwd: repo)
        #expect(detect([claude, idle]).isEmpty)
    }

    // MARK: - Time and liveness

    @Test func editsTooFarApartOrTooOldDoNotCount() throws {
        let box = try Sandbox()
        let repo = try box.repo("r")
        let f = repo + "/a.swift"
        // Eleven minutes apart: the window is ten.
        let a = try box.session("a", agent: "claude", cwd: repo, edits: [(f, 4_000)])
        let b = try box.session("b", agent: "codex", cwd: repo, edits: [(f, 4_660)])
        #expect(detect([a, b], now: 4_700)["a"]?.kind != .file)
        // Close together, but the later one is older than `fresh`: old news.
        let c = try box.session("c", agent: "claude", cwd: repo, edits: [(f, 4_000)])
        let d = try box.session("d", agent: "codex", cwd: repo, edits: [(f, 4_100)])
        #expect(detect([c, d], now: 4_100 + Collisions.fresh - 1)["c"]?.kind == .file)
        #expect(detect([c, d], now: 4_100 + Collisions.fresh + 1).isEmpty)
    }

    @Test func endedCloudAndDemoSessionsAreIgnored() throws {
        let box = try Sandbox()
        let repo = try box.repo("r")
        let now = Date().timeIntervalSince1970
        let f = repo + "/a.swift"
        // A process that has exited: its pid is what the store prunes rows by.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try p.run()
        p.waitUntilExit()
        let gone = try box.session("gone", agent: "codex", cwd: repo, edits: [(f, now - 30)],
                                   pid: p.processIdentifier, ts: now)
        let alive = try box.session("alive", agent: "claude", cwd: repo, edits: [(f, now - 60)],
                                    pid: getpid(), ts: now)
        #expect(Collisions.detect([gone, alive], now: now, paths: disk).isEmpty)
        let cloud = try box.session("cloud", agent: "codex", cwd: repo, edits: [(f, now - 30)],
                                    ts: now, extra: ["entrypoint": "cloud"])
        #expect(Collisions.detect([cloud, alive], now: now, paths: disk).isEmpty)
        let demo = try box.session(DemoApproval.sessionID, agent: "claude", cwd: repo,
                                   edits: [(f, now - 30)], ts: now)
        #expect(Collisions.detect([demo, alive], now: now, paths: disk).isEmpty)
    }

    // MARK: - Rows

    @Test func theRowsCarryItAndTheSwitchTakesItOff() throws {
        let box = try Sandbox()
        let repo = try box.repo("r")
        let a = try box.session("a", agent: "claude", cwd: repo, edits: [(repo + "/a.swift", 4_900)])
        let b = try box.session("b", agent: "codex", cwd: repo, edits: [(repo + "/a.swift", 4_950)])
        let on = Collisions.mark([a, b], now: 5_000, enabled: true, paths: disk, isLive: { _ in true })
        #expect(on.allSatisfy { $0.collision?.kind == .file })
        let off = Collisions.mark(on, now: 5_000, enabled: false, paths: disk, isLive: { _ in true })
        #expect(off.allSatisfy { $0.collision == nil })
        // The click goes to the other session — never the row's own — and the
        // tooltip says nothing is paused or answered.
        #expect(on.first { $0.id == "a" }?.collision?.target == "b")
        #expect(on[0].collision?.tooltip(now: 5_000).contains("Nothing is paused or answered") == true)
    }

    /// Codex's hooks name `apply_patch`, not a file: its row's edits come from the
    /// rollout, made absolute against the row's directory and merged into the ring.
    @Test func aCodexRowGetsItsEditsFromTheRollout() throws {
        let lines = [
            #"{"timestamp":"2026-10-07T10:00:00.000Z","type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","input":"*** Begin Patch\n*** Update File: src/auth.ts\n@@\n-a\n+b\n*** End Patch"}}"#,
            #"{"timestamp":"2026-10-07T10:02:00.000Z","type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","input":"*** Begin Patch\n*** Update File: src/auth.ts\n*** Add File: /abs/New.ts\n+x\n*** End Patch"}}"#,
        ]
        let fold = CodexRollout(lines)
        #expect(fold.patches.count == 3)
        let box = try Sandbox()
        let row = try box.session("codex-t", agent: "codex", cwd: "/repo")
        let merged = CodexRolloutReader.apply(fold, to: row)
        #expect(merged.edits.map(\.path) == ["/abs/New.ts", "/repo/src/auth.ts"])
        // One entry per file, at the newer of the two edits to it.
        #expect(merged.edits.first { $0.path == "/repo/src/auth.ts" }?.ts == 1_791_367_320)
    }

    // MARK: - Banners

    @Test func aBannerOnlyForACollisionThatBeganWhileAway() throws {
        let box = try Sandbox()
        let repo = try box.repo("r")
        let a = try box.session("a", agent: "claude", cwd: repo, edits: [(repo + "/auth.ts", 4_900)])
        let b = try box.session("b", agent: "codex", cwd: repo, edits: [(repo + "/auth.ts", 4_950)])
        let rows = Collisions.mark([a, b], now: 5_000, enabled: true, paths: disk, isLive: { _ in true })
        #expect(Collisions.pairs(rows).count == 1)   // one pair, seen from either row

        let away = Notifier.collisionEvents(previous: [], sessions: rows, away: true, enabled: true)
        #expect(away.post.count == 1)
        #expect(away.post.first?.title == "Codex and Claude are both editing auth.ts")
        #expect(away.post.first?.kind == .collision)
        #expect(away.post.first?.sessionId == "b")
        // Announced once.
        #expect(Notifier.collisionEvents(previous: away.seen, sessions: rows, away: true, enabled: true).post.isEmpty)
        // Began while you were looking: never, not even once you walk away.
        let here = Notifier.collisionEvents(previous: [], sessions: rows, away: false, enabled: true)
        #expect(here.post.isEmpty)
        #expect(Notifier.collisionEvents(previous: here.seen, sessions: rows, away: true, enabled: true).post.isEmpty)
        // Off by default, and off means off.
        #expect(Notifier.collisionEvents(previous: [], sessions: rows, away: true, enabled: false).post.isEmpty)
        // A tree overlap is never announced.
        let c = try box.session("c", agent: "claude", cwd: repo, edits: [(repo + "/x.ts", 4_900)])
        let d = try box.session("d", agent: "codex", cwd: repo, edits: [(repo + "/y.ts", 4_950)])
        let trees = Collisions.mark([c, d], now: 5_000, enabled: true, paths: disk, isLive: { _ in true })
        #expect(Notifier.collisionEvents(previous: [], sessions: trees, away: true, enabled: true).post.isEmpty)
    }
}

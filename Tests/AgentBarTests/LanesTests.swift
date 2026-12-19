import AppKit
import Testing
@testable import AgentBar

/// Move to Its Own Worktree…: the place and names are pinned with the CLI in
/// `SharedFixtureTests.lanePlanMatchesTheCLI`; here, what the prompt says, when the
/// item is offered, and that a real repository gains one worktree and one branch
/// and loses nothing.
@Suite struct LanesTests {
    private final class Box {
        let root: URL
        init() throws {
            root = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("lanes-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        var path: String { Collisions.canonical(root.path) }

        @discardableResult
        func git(_ args: [String], in dir: String) throws -> String {
            let tool = try #require(WorkDiff.tool)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false",
                           "-c", "init.defaultBranch=main"] + args
            p.currentDirectoryURL = URL(fileURLWithPath: dir)
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }

        func session(_ fields: [String: Any]) throws -> Session {
            var o: [String: Any] = ["agent": "claude", "state": "tool", "started": true, "ts": 1_000,
                                    "project": "webshop", "cwd": path]
            o.merge(fields) { $1 }
            let url = root.appendingPathComponent("row-\(UUID().uuidString).json")
            try JSONSerialization.data(withJSONObject: o).write(to: url)
            return try #require(Session(fileURL: url))
        }
    }

    private static let mark = Collisions.Mark(kind: .file, path: "/w/webshop/src/auth.ts",
                                              others: [.init(id: "x", who: "Codex", project: "webshop", at: 1)])

    @Test func thePromptSaysWhyWhereAndWhatStaysBehind() throws {
        let box = try Box()
        var s = try box.session(["prompt": "fix the login\nflow", "recap": "Changed auth.ts."])
        s.collision = Self.mark
        let plan = Lanes.Plan(top: "/w/webshop", place: .init(path: "/w/webshop-lanes/claude-ab", branch: "lane/claude-ab"),
                              files: ["src/auth.ts", "a", "b", "c", "d", "e", "f"], head: "1234567")
        let p = Lanes.prompt(for: s, plan: plan)
        #expect(!p.contains("\n"))
        #expect(p.contains("lane/claude-ab"))
        #expect(p.contains("1234567"))
        #expect(p.contains("editing auth.ts"))
        #expect(p.contains("fix the login flow"))
        #expect(p.contains("Changed auth.ts."))
        #expect(p.contains("src/auth.ts, a, b, c, d and 2 more"))
        #expect(p.contains("git -C /w/webshop diff"))
        #expect(p.contains("only your own"))
        #expect(p.contains("Do not change /w/webshop"))
    }

    @Test func noEditsKnownPointsAtStatusInstead() throws {
        let box = try Box()
        let s = try box.session([:])
        let plan = Lanes.Plan(top: "/w/r", place: .init(path: "/w/r-lanes/x", branch: "lane/x"), files: [], head: "abc")
        let p = Lanes.prompt(for: s, plan: plan)
        #expect(p.contains("git -C /w/r status"))
        #expect(!p.contains("The task was"))
    }

    @Test func offeredOnlyToACollidingRowInARepository() throws {
        let box = try Box()
        try box.git(["init", "-q"], in: box.path)
        var s = try box.session([:])
        #expect(!Lanes.canMove(s))                        // no collision
        s.collision = Self.mark
        #expect(Lanes.canMove(s) == (WorkDiff.tool != nil))
        var cloud = try box.session(["entrypoint": "cloud"])
        cloud.collision = Self.mark
        #expect(!Lanes.canMove(cloud))
        var gone = try box.session(["cwd": box.path + "/nope"])
        gone.collision = Self.mark
        #expect(!Lanes.canMove(gone))
        let plain = box.root.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        var outside = try box.session(["cwd": plain.path])
        outside.collision = Self.mark
        // Not a repository of its own — but the temp dir may sit inside one; only
        // assert when it does not.
        if Collisions.toplevel(Collisions.canonical(plain.path)) == nil { #expect(!Lanes.canMove(outside)) }
    }

    @Test func aRepositoryWithoutACommitIsRefused() throws {
        guard WorkDiff.tool != nil else { return }
        let box = try Box()
        let repo = box.path + "/webshop"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try box.git(["init", "-q"], in: repo)
        let s = try box.session(["cwd": repo])
        #expect(Lanes.plan(for: s) == .failure(.noCommit))
    }

    @Test func createAddsOneWorktreeAndOneBranchAndChangesNothingElse() throws {
        guard WorkDiff.tool != nil else { return }
        let box = try Box()
        let repo = box.path + "/webshop"
        try FileManager.default.createDirectory(atPath: repo + "/src", withIntermediateDirectories: true)
        try box.git(["init", "-q"], in: repo)
        try "one\n".write(toFile: repo + "/src/auth.ts", atomically: true, encoding: .utf8)
        try box.git(["add", "."], in: repo)
        try box.git(["commit", "-qm", "first"], in: repo)
        // Uncommitted work of both agents, and a file nobody committed.
        try "one\ntwo\n".write(toFile: repo + "/src/auth.ts", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: repo + "/notes.md", atomically: true, encoding: .utf8)
        let refsBefore = try box.git(["for-each-ref", "--format=%(refname) %(objectname)"], in: repo)
        let statusBefore = try box.git(["status", "--porcelain"], in: repo)

        let s = try box.session(["cwd": repo + "/src", "edits": [["path": repo + "/src/auth.ts", "ts": 900]]])
        let plan = try Lanes.plan(for: s).get()
        #expect(plan.top == repo)
        #expect(plan.place.path.hasPrefix(box.path + "/webshop-lanes/claude-"))
        #expect(plan.place.branch.hasPrefix("lane/claude-"))
        #expect(plan.files == ["src/auth.ts"])
        try Lanes.create(plan).get()

        #expect(FileManager.default.fileExists(atPath: plan.place.path + "/src/auth.ts"))
        #expect(try String(contentsOfFile: plan.place.path + "/src/auth.ts", encoding: .utf8) == "one\n")
        #expect(try String(contentsOfFile: repo + "/src/auth.ts", encoding: .utf8) == "one\ntwo\n")
        #expect(try box.git(["status", "--porcelain"], in: repo) == statusBefore)
        let refsAfter = try box.git(["for-each-ref", "--format=%(refname) %(objectname)"], in: repo)
        let added = Set(refsAfter.split(separator: "\n")).subtracting(refsBefore.split(separator: "\n"))
        #expect(Set(refsBefore.split(separator: "\n")).isSubset(of: Set(refsAfter.split(separator: "\n"))))
        #expect(added.count == 1 && added.first?.hasPrefix("refs/heads/\(plan.place.branch) ") == true)

        // The same session again gets the next name, never the same one.
        let again = try Lanes.plan(for: s).get()
        #expect(again.place.branch == plan.place.branch + "-2")
        #expect(again.place.path == plan.place.path + "-2")
    }

    @Test func gitRefusingIsReportedNotSwallowed() throws {
        guard WorkDiff.tool != nil else { return }
        let box = try Box()
        let repo = box.path + "/r"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try box.git(["init", "-q"], in: repo)
        try "x".write(toFile: repo + "/x", atomically: true, encoding: .utf8)
        try box.git(["add", "."], in: repo)
        try box.git(["commit", "-qm", "x"], in: repo)
        try box.git(["branch", "lane/taken"], in: repo)
        let plan = Lanes.Plan(top: repo, place: .init(path: box.path + "/r-lanes/t", branch: "lane/taken"),
                              files: [], head: "x")
        guard case .failure(.git(let why)) = Lanes.create(plan) else {
            Issue.record("expected git to refuse an existing branch"); return
        }
        #expect(why.contains("already exists"))
        #expect(!FileManager.default.fileExists(atPath: box.path + "/r-lanes/t"))
    }

    /// Every surface offers the same item, and only on a colliding row: the island
    /// note's right-click (after its own action), the row's right-click, the menu line.
    @Test @MainActor func everySurfaceOffersTheSameItem() throws {
        guard WorkDiff.tool != nil else { return }
        let box = try Box()
        try box.git(["init", "-q"], in: box.path)
        var s = try box.session([:])
        #expect(LaneMenu.shared.item(for: s) == nil)
        #expect(MenuBuilder.laneItem(for: s) == nil)
        s.collision = Self.mark
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                                                    timestamp: 0, windowNumber: 0, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        let note = IslandCollisionNote(mark: Self.mark, session: s) {}
        let menu = try #require(note.menu(for: event))
        #expect(menu.items.first?.title == "Bring Codex Forward")
        #expect(menu.items.last?.title == LaneMenu.title)
        #expect(MenuBuilder.laneItem(for: s)?.attributedTitle?.string == LaneMenu.title)
        // A note with no session to move has no menu.
        #expect(IslandCollisionNote(mark: Self.mark) {}.menu(for: event) == nil)
    }
}

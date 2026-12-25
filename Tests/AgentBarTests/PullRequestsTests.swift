import Foundation
import Testing
@testable import AgentBar

private let branch = PullRemote.Branch(name: "feat/x", owner: "me", places: [PullRemote("https://github.com/me/shop")!])

@Suite struct PullRemoteTests {
    @Test func everyWayARepositoryIsWritten() {
        for s in ["https://github.com/me/shop.git", "https://github.com/me/shop", "https://me@github.com/me/shop.git", "git@github.com:me/shop.git",
                  "github.com:me/shop", "ssh://git@github.com/me/shop.git", "ssh://git@ssh.github.com:443/me/shop.git", "https://GitHub.com/me/shop/"] {
            #expect(PullRemote(s)?.full == "github.com/me/shop", "\(s)")
        }
        #expect(PullRemote("git@git.firm.example:team/app.git")?.full == "git.firm.example/team/app")
    }

    @Test func whatIsNoRepositoryIsNotGuessedAt() {
        for s in ["", "/srv/git/shop.git", "../shop", "file:///srv/shop.git", "git@github-work:me/shop.git", "https://github.com/me", "https://github.com/me/shop/tree/main",
                  "https://127.0.0.1/me/shop", "https://github.com/me/--repo", "https://github.com/-x/shop", "https://github.com/me/..", "https://github.com/me/shop?x=1",
                  "https://gith\u{443}b.com/me/shop", "ext::sh -c touch /tmp/x", "git@github.com:me/a b.git", "https://-evil.example/me/shop"] {
            #expect(PullRemote(s) == nil, "\(s)")
        }
    }

    @Test func aBranchKnowsWhereItWasPushed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pull-\(UUID().uuidString)"), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        func put(_ s: String, _ p: String) throws {
            let u = root.appendingPathComponent(p)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
        }
        let origin = "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = git@github.com:me/shop.git\n"
        try put("ref: refs/heads/feat/x\n", "shop/.git/HEAD"); try put(origin, "shop/.git/config")
        try fm.createDirectory(at: root.appendingPathComponent("shop/src/deep"), withIntermediateDirectories: true)
        let shop = root.appendingPathComponent("shop").path
        #expect(PullRemote.branch(in: shop)?.places.map(\.full) == ["github.com/me/shop"])
        #expect(PullRemote.branch(in: shop + "/src/deep")?.name == "feat/x")
        // A fork: the pull request is most likely where it came from.
        try put(origin + "[remote \"upstream\"]\n\turl = https://github.com/them/shop\n[branch \"feat/x\"]\n\tremote = origin\n\tmerge = refs/heads/feat/x\n", "shop/.git/config")
        #expect(PullRemote.branch(in: shop).map { [$0.owner] + $0.places.map(\.full) } == ["me", "github.com/them/shop", "github.com/me/shop"])
        // A worktree has its own branch and the project's addresses.
        try put("gitdir: \(shop)/.git/worktrees/w\n", "w/.git"); try put("ref: refs/heads/fix\n", "shop/.git/worktrees/w/HEAD"); try put("../..\n", "shop/.git/worktrees/w/commondir")
        #expect(PullRemote.branch(in: root.appendingPathComponent("w").path)?.name == "fix")
        // The main branch, no branch, no project, no address.
        try put("ref: refs/remotes/origin/feat/x\n", "shop/.git/refs/remotes/origin/HEAD"); #expect(PullRemote.branch(in: shop) == nil)
        try put("ref: refs/heads/main\n", "shop/.git/HEAD"); #expect(PullRemote.branch(in: shop) == nil)
        try put("0123456789abcdef\n", "shop/.git/HEAD"); #expect(PullRemote.branch(in: shop) == nil)
        #expect(PullRemote.branch(in: root.path) == nil && PullRemote.branch(in: "") == nil)
        try put("ref: refs/heads/y\n", "shop/.git/HEAD"); try put("[remote \"origin\"]\n\turl = /srv/shop.git\n", "shop/.git/config"); #expect(PullRemote.branch(in: shop) == nil)
    }
}

@Suite struct PullRequestsTests {
    private func answer(_ rows: String) -> [LinkPull]? { GitHubCLI.read(Data(rows.utf8), branch, branch.places[0]) }
    private func row(_ n: Int, _ state: String, draft: Bool = false, owner: String = "me", url: String? = nil, checks: String = "[]") -> String {
        #"{"number":\#(n),"state":"\#(state)","isDraft":\#(draft),"url":"\#(url ?? "https://github.com/me/shop/pull/\(n)")","headRepositoryOwner":{"login":"\#(owner)"},"statusCheckRollup":\#(checks)}"#
    }

    @Test func itsStateInAWord() {
        #expect(answer("[" + [row(9, "MERGED"), row(7, "OPEN")].joined(separator: ",") + "]")?.first?.text == "PR #7, open")
        #expect(answer("[\(row(7, "OPEN", draft: true))]")?.first?.word == "draft")
        #expect(answer("[\(row(7, "CLOSED"))]")?.first?.word == "closed" && answer("[]") == [])
        let bad = #"[{"name":"test","startedAt":"2026-01-01T00:00:00Z","conclusion":"FAILURE"}]"#
        let again = #"[{"name":"test","startedAt":"2026-01-01T00:00:00Z","conclusion":"FAILURE"},{"name":"test","startedAt":"2026-01-02T00:00:00Z","conclusion":"SUCCESS"}]"#
        #expect(answer("[\(row(7, "OPEN", checks: bad))]")?.first?.word == "checks failing")
        #expect(answer("[\(row(7, "OPEN", checks: again))]")?.first?.word == "open")
        #expect(answer("[\(row(7, "OPEN", checks: #"[{"context":"ci","state":"ERROR"}]"#))]")?.first?.failing == true)
        // Over is over, whatever the checks said.
        #expect(answer("[\(row(7, "MERGED", checks: bad))]")?.first?.word == "merged")
    }

    @Test func onlyThisBranchsAndOnlyOnItsOwnHost() {
        #expect(answer("[\(row(7, "OPEN", owner: "stranger"))]") == [])
        for u in ["https://evil.example/me/shop/pull/7", "http://github.com/me/shop/pull/7", "https://github.com/me/shop/pull/8", "https://github.com@evil.example/me/shop/pull/7",
                  "https://github.com/me/shop/pull/7?x=1", "https://github.com:444/me/shop/pull/7", "https://github.com/me/shop/pull/7/files", "javascript:alert(1)"] {
            #expect(answer("[\(row(7, "OPEN", url: u))]") == [], "\(u)")
        }
        #expect(answer("<html>") == nil && answer("{}") == nil)
        #expect(LinkPull(number: 7, state: "open", url: "https://github.com/me/shop/pull/7").page != nil)
        #expect(LinkPull(number: 7, state: "open", url: "tel:123").page == nil)
    }

    final class Fake: PullAsker {
        var signedIn: Set<String> = ["github.com"], answers: [String: Result<LinkPull?, PullRequests.Failure>] = [:]
        var asked: [String] = []
        func hosts() -> Set<String> { signedIn }
        func pull(of b: PullRemote.Branch, in p: PullRemote) -> Result<LinkPull?, PullRequests.Failure> { asked.append(p.full + " " + b.name); return answers[p.full] ?? .success(nil) }
    }

    private func project(_ url: String = "git@github.com:me/shop.git") throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("pr-\(UUID().uuidString)/shop")
        try FileManager.default.createDirectory(at: u.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("ref: refs/heads/feat/x\n".utf8).write(to: u.appendingPathComponent(".git/HEAD"))
        try Data("[remote \"origin\"]\n\turl = \(url)\n".utf8).write(to: u.appendingPathComponent(".git/config"))
        return u
    }
    private func session(_ id: String, _ cwd: String, cloud: Bool = false) throws -> Session {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("s-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: f) }
        var o: [String: Any] = ["v": 1, "state": "tool", "sessionId": id, "cwd": cwd, "project": "shop", "agent": "claude", "ts": Date().timeIntervalSince1970, "started": true]
        if cloud { o["entrypoint"] = "cloud" }
        try JSONSerialization.data(withJSONObject: o).write(to: f)
        return try #require(Session(fileURL: f))
    }

    @Test @MainActor func itAsksSeldomAndOnlyWhenLetIn() async throws {
        let dir = try project(), s = try session("a", dir.path), gh = Fake()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        gh.answers["github.com/me/shop"] = .success(LinkPull(number: 7, state: "open", url: "https://github.com/me/shop/pull/7"))
        var on = false, now = Date(timeIntervalSince1970: 1_000)
        let p = PullRequests(gh: gh, on: { on }, clock: { now })
        func look(_ after: TimeInterval) async throws { now += after; p.look([s]); while p.busy { try await Task.sleep(for: .milliseconds(5)) } }
        try await look(0)
        #expect(gh.asked.isEmpty && p.pull(for: s) == nil)
        on = true
        // A cloud session has no folder here to ask about.
        p.look([try session("c", dir.path, cloud: true)])
        try await look(20)
        #expect(p.pull(for: s)?.text == "PR #7, open" && gh.asked == ["github.com/me/shop feat/x"])
        for _ in 0 ..< 10 { try await look(20) }
        #expect(gh.asked.count == 1)
        // Good for five minutes; a failure keeps what was known and waits longer.
        gh.answers["github.com/me/shop"] = .failure(.init())
        try await look(PullRequests.fresh)
        #expect(gh.asked.count == 2 && p.pull(for: s)?.number == 7)
        try await look(PullRequests.fresh)
        #expect(gh.asked.count == 2)
        gh.answers["github.com/me/shop"] = .success(LinkPull(number: 7, state: "merged", url: "https://github.com/me/shop/pull/7"))
        try await look(PullRequests.broken)
        #expect(p.pull(for: s)?.word == "merged" && gh.asked.count == 3)
        try await look(PullRequests.over - 60)
        #expect(gh.asked.count == 3)
        // Another branch is another question, and the old answer is not its answer.
        try Data("ref: refs/heads/other\n".utf8).write(to: dir.appendingPathComponent(".git/HEAD"))
        gh.answers = [:]
        try await look(20)
        #expect(p.pull(for: s) == nil && gh.asked.last == "github.com/me/shop other")
        on = false
        #expect(p.pull(for: s) == nil)
    }

    @Test @MainActor func signedOutOrElsewhereNothingIsAsked() async throws {
        let dir = try project("https://git.firm.example/team/app"), s = try session("a", dir.path), gh = Fake()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        for signedIn in [[], ["github.com"]] as [Set<String>] {
            gh.signedIn = signedIn
            let p = PullRequests(gh: gh, on: { true })
            p.look([s])
            while p.busy { try await Task.sleep(for: .milliseconds(5)) }
            #expect(gh.asked.isEmpty && p.pull(for: s) == nil)
        }
    }

    /// A `gh` of our own, which writes down how it was called.
    private func tool(_ body: String) throws -> (URL, GitHubCLI) {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("gh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d.appendingPathComponent(".config/gh"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\ncd \(d.path)\nprintf '%s\\n' \"$@\" >> args\nenv > env\n\(body)\n".utf8).write(to: d.appendingPathComponent("gh"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: d.appendingPathComponent("gh").path)
        return (d, GitHubCLI(tool: { d.appendingPathComponent("gh").path }, environment: ["GH_TOKEN": "not-for-gh", "PATH": "/usr/bin"], home: d.path, timeout: 5))
    }

    @Test func theCommandIsAQuestionAndCarriesNoToken() throws {
        let (d, gh) = try tool("echo '[\(row(7, "OPEN"))]'")
        defer { try? FileManager.default.removeItem(at: d) }
        #expect(gh.hosts().isEmpty)
        try Data("github.com:\n    oauth_token: made-up\n    user: me\n\"git.firm.example\":\n    user: me\nnot a host:\n".utf8).write(to: d.appendingPathComponent(".config/gh/hosts.yml"))
        #expect(gh.hosts() == ["github.com", "git.firm.example"])
        guard case .success(let p?) = gh.pull(of: branch, in: branch.places[0]) else { Issue.record("no answer"); return }
        #expect(p.number == 7)
        let args = try String(contentsOf: d.appendingPathComponent("args"), encoding: .utf8).split(separator: "\n").map(String.init)
        let env = try String(contentsOf: d.appendingPathComponent("env"), encoding: .utf8)
        #expect(args.prefix(5) == ["pr", "list", "--repo", "github.com/me/shop", "--head=feat/x"])
        #expect(env.contains("GH_PROMPT_DISABLED=1") && !env.contains("not-for-gh"))
        var none = gh; none.tool = { nil }
        #expect(none.hosts().isEmpty)
        if case .success = none.pull(of: branch, in: branch.places[0]) { Issue.record("nobody was there to answer") }
    }

    @Test func aSlowOrRefusingToolIsGivenUp() throws {
        var (d, gh) = try tool("exec sleep 30")
        defer { try? FileManager.default.removeItem(at: d) }
        gh.timeout = 1
        let began = Date()
        if case .success = gh.pull(of: branch, in: branch.places[0]) { Issue.record("it never answered") }
        #expect(Date().timeIntervalSince(began) < 15)
        // May see the pull request and not its checks: asked again without them.
        let (e, half) = try tool("case \"$*\" in *statusCheckRollup*) echo 'GraphQL: Resource not accessible' >&2; exit 1;; esac\necho '[\(row(8, "OPEN"))]'")
        defer { try? FileManager.default.removeItem(at: e) }
        if case .success(let p) = half.pull(of: branch, in: branch.places[0]) { #expect(p?.number == 8) } else { Issue.record("no answer") }
    }
}

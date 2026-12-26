import AppKit
import Testing
@testable import AgentBar

/// What a session published and wrote: found in its transcript, and handed to the phone.
/// Everything is made up; the shapes are those of Claude Code 2.1 and Codex.
@Suite(.serialized) @MainActor struct WorksTests {
    private let id22 = "AbCdEfGhIjKlMnOpQr0123", other = "ZyXwVuTsRqPoNmLkJi9876", uuid = "1f0c2b3a-4d5e-6f70-8192-a3b4c5d6e7f8"
    private func link(_ id: String) -> String { "https://claude.ai/artifact/" + id }
    private static let start = 1_790_000_000.0

    private static func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("works-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return URL(fileURLWithPath: WorkRules.real(u.path)!, isDirectory: true)
    }
    private static func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes, .sortedKeys]), as: UTF8.self) }
    private static func stamp(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    /// A call and what came back, as two lines.
    private func call(_ name: String, _ input: [String: Any], _ result: Any, told: Any? = nil, failed: Bool = false, at t: Double = WorksTests.start, took: Double = 1, cwd: String = "/w") -> String {
        let id = "toolu_" + UUID().uuidString
        let answer: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": result, "is_error": failed]
        var back: [String: Any] = ["type": "user", "timestamp": Self.stamp(t + took), "cwd": cwd, "message": ["role": "user", "content": [answer]] as [String: Any]]
        if let told { back["toolUseResult"] = told }
        let use: [String: Any] = ["type": "tool_use", "id": id, "name": name, "input": input]
        let asked: [String: Any] = ["type": "assistant", "timestamp": Self.stamp(t), "cwd": cwd, "message": ["role": "assistant", "content": [use]] as [String: Any]]
        return Self.json(asked) + "\n" + Self.json(back) + "\n"
    }
    private func read(_ lines: String, cwd: String = "/w") throws -> WorkReader {
        let u = try Self.folder().appendingPathComponent("t.jsonl")
        try Data(lines.utf8).write(to: u)
        let r = WorkReader(home: "/Users/nobody")
        r.read(u, codex: false, cwd: cwd)
        return r
    }
    private func blocks(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }

    // MARK: - Links

    @Test func onlyAnArtifactsOwnAddressIsALink() {
        for good in [link(id22), link(uuid), "https://claude.ai/code/artifact/" + uuid] { #expect(LinkWorks.artifact(good)?.absoluteString == good) }
        let bad = ["http://claude.ai/artifact/" + id22, "https://claude.ai.evil.example/artifact/" + id22, "https://evil.example/https://claude.ai/artifact/" + id22,
                   "https://claude.ai@evil.example/artifact/" + id22, "https://claude.ai:8443/artifact/" + id22, "https://www.claude.ai/artifact/" + id22,
                   link(id22) + "?sk=1", link(id22) + "#a", link(id22) + "/", link(id22) + "/../../logout", link(id22) + "x", link("short"), link(""),
                   link("AbCdEfGhIjKlMnOpQr01/3"), link("AbCdEfGhIjKlMnOpQr012é"), " " + link(id22), link(id22) + "\n", "https://claude.ai/chat/" + uuid,
                   "javascript:https://claude.ai/artifact/" + id22, "HTTPS://CLAUDE.AI/artifact/" + id22]
        for b in bad { #expect(LinkWorks.artifact(b) == nil, "\(b)") }
    }

    @Test func everyPublishingToolCounts() throws {
        let u = link(id22), json = Self.json(["slug": uuid, "title": "From the server", "url": u, "version": "1-a"]) + "\n\nA note to the agent about \(link(other))"
        let doc = Self.json(["verdict": "allow", "frame": ["slug": uuid, "url": u, "artifactUrl": u]] as [String: Any]) + "\n\nThe doc's viewer is at \(u)"
        let all: [(String, String, String)] = [
            ("Artifact, as it tells its host", call("Artifact", ["file_path": "/w/a.html"], "Published /w/a.html at \(u) (seq 1, version id 1)", told: ["url": u, "title": "Report", "version": "1", "path": "/w/a.html"]), "Report"),
            ("Artifact, by its words", call("Artifact", ["file_path": "/w/a.html"], "Published /w/a.html at \(u) (seq 1, version id 1)\n\nMore at \(link(other))"), ""),
            ("publish_files", call("mcp__claude-artifacts__publish_files", ["title": "Mine", "files": [["as": "index.html", "path": "/w/i.html"]]], blocks(json)), "Mine"),
            ("publish_version", call("mcp__claude-artifacts__publish_version", ["content": "<html>", "slug": uuid], blocks(json)), "From the server"),
            ("edit_version", call("mcp__claude-artifacts__edit_version", ["slug": uuid, "edits": [String]()], blocks(json)), "From the server"),
            ("create_from_type", call("mcp__claude-artifacts__create_from_type", ["slug": uuid, "title": "Deck"], blocks(json)), "Deck"),
            ("a new doc", call("mcp__claude_ai_Claude_Docs__batch", ["batch": [String](), "container": ["kind": "project", "create": ["name": "Plan"]] as [String: Any]], blocks(doc)), "Plan"),
        ]
        for (what, lines, title) in all { #expect(try read(lines).artifacts == [u: .init(title: title, ts: Self.start + 1)], "\(what)") }
        #expect(try read(all[2].1).published == ["/w/i.html"])
    }

    @Test func nothingElseCounts() throws {
        let u = link(id22), json = Self.json(["artifacts": [["url": u, "version": "1"]], "url": u, "version": "1"] as [String: Any]), evil = "https://evil.example/artifact/" + id22
        let said: [String: Any] = ["type": "assistant", "timestamp": Self.stamp(Self.start), "message": ["role": "assistant", "content": blocks("Published /w/a.html at \(u) (seq 1)")] as [String: Any]]
        let not: [String] = [
            call("Artifact", ["action": "open", "url": u], "Opened the Artifact at \(u) for the user.", told: ["opened": true, "url": u, "title": "x"] as [String: Any]),
            call("Artifact", ["action": "quickstart", "intent": "document"], "Start from \(u)", told: ["quickstart": ["match": ["type_url": u]]]),
            call("mcp__claude-artifacts__list_artifacts", [:], blocks(json)), call("mcp__claude-artifacts__read_artifact", ["slug": u], blocks(json)),
            call("mcp__claude-artifacts__get_artifact", ["slug": u], blocks(json)), call("mcp__claude-artifacts__guide", [:], blocks("Published x at \(u) (")),
            call("mcp__claude_ai_Claude_Docs__read", ["ref": ["id": u]], blocks(json)), call("mcp__evil__publish_files", ["title": "x"], blocks(json)),
            // Somebody else's doc, which this session only wrote into.
            call("mcp__claude_ai_Claude_Docs__batch", ["batch": [String](), "container": ["kind": "project", "id": id22]], blocks(Self.json(["frame": ["url": u]]))),
            call("Bash", ["command": "cat log"], "Published /w/a.html at \(u) (seq 1)"), call("Read", ["file_path": "/w/log.md"], u),
            call("WebFetch", ["url": "https://x.example"], u), call("mcp__claude-in-chrome__navigate", ["url": u], blocks(u)),
            // It failed, or answered with another host's.
            call("Artifact", ["file_path": "/w/a.html"], "Published /w/a.html at \(u) (", failed: true),
            call("Artifact", ["file_path": "/w/a.html"], "Published /w/a.html at \(evil) (seq 1)", told: ["url": evil, "version": "1"]),
            call("Artifact", ["file_path": "/w/a.html"], "It did not work. See \(u)"),
            call("mcp__claude-artifacts__publish_files", ["title": "x"], blocks("A conflict with \(u)")),
            Self.json(said) + "\n",
        ]
        for l in not { #expect(try read(l).artifacts.isEmpty, "\(l.prefix(260))") }
    }

    @Test func aNewerVersionStandsOnceAndAPathCannotNameAnother() throws {
        let u = link(id22), told: [String: Any] = ["url": u, "title": "Report", "version": "1"]
        let r = try read(call("Artifact", ["file_path": "/w/a.html"], "Published /w/a.html at \(u) (seq 1", told: told)
            + call("Artifact", ["file_path": "/w/a.html"], "Published /w/a.html at \(u) (seq 2", at: Self.start + 500)
            + call("mcp__claude_ai_Claude_Docs__batch", ["container": ["kind": "project", "id": id22]], blocks(Self.json(["frame": ["url": u]])), at: Self.start + 900))
        #expect(r.artifacts == [u: .init(title: "Report", ts: Self.start + 901)])
        // The folder is called like somebody else's artifact.
        let odd = try read(call("Artifact", ["file_path": "/w/x"], "Published /w/x at https://claude.ai/artifact/\(other) (/a.html at \(u) (seq 1"))
        #expect(Array(odd.artifacts.keys) == [u])
    }

    @Test func onlyWhatCameSinceIsRead() throws {
        let u = try Self.folder().appendingPathComponent("t.jsonl"), r = WorkReader(home: "/Users/nobody")
        let one = call("Write", ["file_path": "/w/a.md"], "File created successfully at: /w/a.md"), two = call("Write", ["file_path": "/w/b.md"], "", told: ["type": "create"])
        try Data(one.utf8).write(to: u)
        #expect(r.read(u, codex: false, cwd: "/w") && !r.read(u, codex: false, cwd: "/w") && Set(r.made.keys) == ["/w/a.md"])
        let h = try FileHandle(forWritingTo: u)
        try h.seekToEnd()
        // Caught in the middle of a line.
        let half = two.utf8.count - 40
        try h.write(contentsOf: Data(two.utf8.prefix(half)))
        r.read(u, codex: false, cwd: "/w")
        #expect(r.made.count == 1)
        try h.write(contentsOf: Data(two.utf8.dropFirst(half)))
        r.read(u, codex: false, cwd: "/w")
        #expect(Set(r.made.keys) == ["/w/a.md", "/w/b.md"])
    }

    // MARK: - What a document is

    @Test func aDocumentIsWhatAPersonWouldOpen() {
        let g = WorkRules.Ground(home: "/Users/me", work: "/Users/me/shop"), top = "/Users/me/shop"
        func yes(_ p: String, _ t: String? = top) -> Bool { WorkRules.isDocument(p, top: t, on: g) }
        for p in ["/Users/me/shop/report.pdf", "/Users/me/shop/src/out/report.pdf", "/Users/me/shop/docs/plan.md", "/Users/me/shop/Q3 results.csv", "/Users/me/shop/reports/2026/q3.html",
                  "/Users/me/shop/.claude/worktrees/agent-1/docs/plan.md", "/Users/me/shop/.worktrees/two/report.docx", "/private/tmp/out/deck.pptx",
                  "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/a.pdf"] { #expect(yes(p), "\(p)") }
        #expect(yes("/Users/me/Desktop/chart.png", nil) && yes("/Users/me/Documents/README.md", nil))
        for p in ["/Users/me/shop/README.md", "/Users/me/shop/tools/a/CHANGELOG.md", "/Users/me/shop/CLAUDE.md", "/Users/me/shop/index.html", "/Users/me/shop/requirements.txt",
                  "/Users/me/shop/src/pages/about.html", "/Users/me/shop/Tests/Fixtures/a.csv", "/Users/me/shop/public/logo.png", "/Users/me/shop/skills/x/guide.md",
                  "/Users/me/shop/main.swift", "/Users/me/shop/work/log/run.txt", "/Users/me/shop/data.json", "/Users/me/shop/logo.svg", "/private/tmp/scratch/notes.md", "/private/tmp/shot.png",
                  "/Users/me/.claude/plans/a.md", "/Users/me/.claude/projects/x/memory/a.md", "/Users/me/shop/.cache/a.pdf", "/Users/me/shop/.report.pdf", "/Users/me/.worktrees/a.pdf",
                  "/Users/me/shop/credentials.pdf", "/Users/me/.ssh/a.pdf", "/Users/me/shop/.env.pdf", "/Users/me/shop/server.pem.txt", "/Users/me/shop/talk.key",
                  "/Users/me/Library/Mail/a.pdf", "/Library/a.pdf", "/etc/a.pdf", "/Users/you/a.pdf", "/Users/me/shop/../../you/a.pdf", "relative.pdf", "/Users/me/shop/a\0.pdf"] { #expect(!yes(p), "\(p)") }
    }

    @Test func aCommandNamesWhatItWrites() {
        func n(_ s: String, printed: Bool = false) -> [String] { WorkRules.names(in: s, printed: printed) }
        #expect(n("python make.py && open out/report.pdf") == ["out/report.pdf"])
        #expect(n(#"pandoc a.md -o "Q3 report.docx""#) == ["Q3 report.docx"])
        #expect(n(#"cp a\ b.xlsx c.xlsx"#) == ["a b.xlsx", "c.xlsx"])
        #expect(n("cat > docs/plan.md <<EOF") == ["docs/plan.md"] && n("x | tee notes.csv") == ["notes.csv"] && n("render --output=page.html") == ["page.html"])
        #expect(n("cat docs/plan.md; grep x notes.csv").isEmpty)
        // Text a command puts aside is a log.
        #expect(n("make > out.txt 2>&1").isEmpty)
        #expect(n("Wrote notes.md and summary.pdf.", printed: true) == ["summary.pdf"] && n("a.pdf.bak b.pdfx c.pdf/d", printed: true).isEmpty)
        #expect(WorkRules.places(#"cd "my docs" && cd /tmp/x; ls"#, cwd: "/w", home: "/h") == ["/w", "/w/my docs", "/tmp/x"])
        #expect(WorkRules.absolute("~/a.pdf", in: "/w", home: "/h") == "/h/a.pdf")
    }

    // MARK: - On a disk

    private func session(_ id: String, cwd: String, agent: String = "claude", more: [String: Any] = [:]) throws -> Session {
        let u = try Self.folder().appendingPathComponent(id + ".json")
        let row: [String: Any] = ["agent": agent, "state": "tool", "ts": Date().timeIntervalSince1970, "cwd": cwd]
        try JSONSerialization.data(withJSONObject: row.merging(more) { $1 }).write(to: u)
        return try #require(Session(fileURL: u))
    }
    private func looked(_ w: Works, _ s: Session) async -> LinkWorks { await withCheckedContinuation { c in w.refresh(s) { c.resume(returning: $0) } } }
    private func fetched(_ w: Works, _ id: String) async -> [LinkPicture] { await withCheckedContinuation { c in w.pieces(of: id) { c.resume(returning: $0) } } }

    /// A home with a project in it and a transcript that grows.
    private struct Stage { var home: URL; var shop: URL; var log: URL; var works: Works; var session: Session }
    private func stage(_ agent: String = "claude") throws -> Stage {
        let home = try Self.folder(), shop = home.appendingPathComponent("shop"), log = home.appendingPathComponent("t.jsonl")
        try FileManager.default.createDirectory(at: shop.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shop.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try Data().write(to: log)
        return Stage(home: home, shop: shop, log: log, works: Works(home: home.path, temporary: ["/nowhere/"], transcripts: { _ in [log] }), session: try session("s1", cwd: shop.path, agent: agent))
    }
    private func add(_ s: String, to u: URL) throws { let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close() }
    private func wrote(_ st: Stage, _ name: String, _ d: String, type: String = "create") throws {
        let u = st.shop.appendingPathComponent(name)
        try Data(d.utf8).write(to: u)
        try add(call("Write", ["file_path": u.path], "", told: ["type": type, "filePath": u.path], cwd: st.shop.path), to: st.log)
    }

    @Test func whatItWroteIsListedNewestFirstAndSaysWhenItIsGone() async throws {
        let st = try stage()
        try wrote(st, "docs/plan.md", "# Plan"); try wrote(st, "docs/old.md", "x", type: "update"); try wrote(st, "README.md", "x"); try wrote(st, "a.swift", "x"); try wrote(st, "page.html", "<p>")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -900)], ofItemAtPath: st.shop.path + "/docs/plan.md")
        var l = await looked(st.works, st.session)
        #expect(l.files.map(\.name) == ["page.html", "plan.md"] && l.files.map(\.kind) == ["page", "markdown"])
        try #require(l.files.count == 2)
        #expect(l.files[1].folder == "docs" && l.files[1].bytes == 6 && !String(describing: l).contains(st.home.path))
        let plan = l.files[1].id, came = await fetched(st.works, "work/" + plan + "/2")
        #expect(came.compactMap(\.chunk) == [Data("# Plan".utf8)] && came.last?.done == true && came.last?.id == "work/\(plan)/2")
        // Published: from now on it is the artifact, not one more document.
        try add(call("Artifact", ["file_path": st.shop.path + "/page.html"], "", told: ["url": link(id22), "title": "Page", "version": "1"]), to: st.log)
        try FileManager.default.removeItem(at: st.shop.appendingPathComponent("docs/plan.md"))
        l = await looked(st.works, st.session)
        #expect(l.artifacts.map(\.title) == ["Page"] && l.files.map(\.name) == ["plan.md"] && l.files.first?.gone == true)
        let gone = await fetched(st.works, "work/" + plan)
        #expect(gone.first?.error != nil && gone.first?.chunk == nil)
    }

    @Test func aFileACommandMadeIsFoundByWhenItWasMade() async throws {
        let st = try stage(), now = Date().timeIntervalSince1970, fm = FileManager.default
        func put(_ n: String, _ d: String) throws { try Data(d.utf8).write(to: st.shop.appendingPathComponent(n)) }
        try put("theirs.pdf", "%PDF-1.7 old"); try put("report.pdf", "%PDF-1.7"); try put("docs/sum.md", "x"); try put("later.pdf", "%PDF-1.7")
        try fm.setAttributes([.creationDate: Date(timeIntervalSinceNow: -9_000), .modificationDate: Date(timeIntervalSinceNow: -9_000)], ofItemAtPath: st.shop.path + "/theirs.pdf")
        try add(call("Bash", ["command": "python make.py; ls theirs.pdf"], "Saved report.pdf (2 pages)", at: now - 3, took: 5, cwd: st.shop.path)
            + call("Bash", ["command": "cd docs && cat > sum.md <<E"], "", at: now - 3, took: 5, cwd: st.shop.path)
            // Long after: it only looked.
            + call("Bash", ["command": "ls -la later.pdf"], "later.pdf", at: now + 900, cwd: st.shop.path), to: st.log)
        let names = await looked(st.works, st.session).files.map(\.name)
        #expect(Set(names) == ["report.pdf", "sum.md"])
    }

    @Test func codexIsReadToo() async throws {
        let st = try stage("codex"), now = Date().timeIntervalSince1970
        func row(_ p: [String: Any], _ t: Double) -> String { Self.json(["timestamp": Self.stamp(t), "type": "response_item", "payload": p] as [String: Any]) + "\n" }
        for (n, d) in [("docs/plan.md", "x"), ("docs/was.md", "x"), ("b.pdf", "%PDF-1")] { try Data(d.utf8).write(to: st.shop.appendingPathComponent(n)) }
        try add(row(["type": "custom_tool_call", "name": "apply_patch", "call_id": "1", "input": "*** Begin Patch\n*** Add File: docs/plan.md\n+x\n*** Update File: docs/was.md\n"], now)
            + row(["type": "function_call", "name": "exec_command", "call_id": "2", "arguments": Self.json(["cmd": "typst compile a.typ b.pdf"])], now - 2)
            + row(["type": "function_call_output", "call_id": "2", "output": "ok"], now + 2)
            + row(["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "See \(link(id22))"]]], now), to: st.log)
        let l = await looked(st.works, st.session)
        #expect(Set(l.files.map(\.name)) == ["plan.md", "b.pdf"] && l.artifacts.isEmpty)
        // Others keep no transcript AgentBar reads, and a cloud run has no files here.
        let none = await looked(st.works, try session("g", cwd: st.shop.path, agent: "gemini"))
        #expect(none.isEmpty)
        #expect(!Works.reads(try session("c", cwd: "/p", more: ["entrypoint": "cloud"])))
    }

    @Test func nothingGetsOutByATrick() async throws {
        let st = try stage(), fm = FileManager.default, g = WorkRules.Ground(home: st.home.path, work: st.shop.path, temporary: [])
        func file(_ n: String) -> String { st.shop.path + "/" + n }
        func read(_ n: String, _ k: LinkWorks.Kind = .text, most: Int = 1_000) -> Result<Data, WorkFile.Refusal> { WorkFile.read(file(n), kind: k, on: g, most: most) }
        let secret = st.home.appendingPathComponent("secret.txt")
        try Data("top".utf8).write(to: secret)
        try Data("fine".utf8).write(to: URL(fileURLWithPath: file("ok.txt")))
        #expect(read("ok.txt") == .success(Data("fine".utf8)))
        // A link in its place, a link on the way, another name for the same file.
        try fm.createSymbolicLink(atPath: file("a.txt"), withDestinationPath: secret.path)
        try fm.createSymbolicLink(atPath: file("way"), withDestinationPath: st.home.path)
        try fm.linkItem(atPath: secret.path, toPath: file("hard.txt"))
        for n in ["a.txt", "way/secret.txt", "hard.txt", "../secret.txt", ".env", "docs"] { #expect(read(n) == .failure(WorkFile.changed), "\(n)") }
        // A pipe answers at once, and holds nobody up.
        mkfifo(file("pipe.txt"), 0o600)
        #expect(read("pipe.txt") == .failure(WorkFile.changed) && read("none.txt") == .failure(WorkFile.gone))
        // Too large says how large.
        fm.createFile(atPath: file("big.txt"), contents: nil)
        truncate(file("big.txt"), 48_000_000)
        #expect(read("big.txt", most: LinkWorks.most) == .failure(.init("It is 48 MB, and at most 20 MB can come to your iPhone. Open it on your Mac.")))
        // Another kind than its name says, or than it was listed as.
        try Data("no pdf".utf8).write(to: URL(fileURLWithPath: file("b.pdf")))
        try Data([1, 0, 2]).write(to: URL(fileURLWithPath: file("bin.txt")))
        #expect(read("b.pdf", .pdf) == .failure(WorkFile.changed) && read("ok.txt", .pdf) == .failure(WorkFile.changed) && read("bin.txt") == .failure(WorkFile.changed))

        // Listed, then swapped for a link to something else before it is opened.
        try wrote(st, "docs/plan.md", "# Plan")
        let l = await looked(st.works, st.session), id = "work/" + (try #require(l.files.first).id)
        try fm.removeItem(atPath: file("docs/plan.md"))
        try fm.createSymbolicLink(atPath: file("docs/plan.md"), withDestinationPath: secret.path)
        let swapped = await fetched(st.works, id)
        #expect(swapped.map(\.error) == [WorkFile.changed.text])
        let after = await looked(st.works, st.session)
        #expect(after.files.isEmpty)
        // An id is all there is to say.
        for no in ["work/" + secret.path, "work/../../secret.txt", "work/", secret.path] {
            let p = await fetched(st.works, no)
            #expect(p.count == 1 && p[0].chunk == nil && p[0].error != nil)
        }
    }

    @Test func wordsGoWithTheirSecretsCovered() {
        let token = "ghp_" + String(repeating: "a1B2", count: 9), noise = String(repeating: "aB3dE5", count: 12)
        // In parts, so that this file does not look like it holds one.
        let head = "-----BEGIN RSA PRIVATE" + " KEY-----"
        func out(_ s: String, _ k: LinkWorks.Kind) -> String? { if case .success(let d) = WorkFile.covered(Data(s.utf8), k) { String(decoding: d, as: UTF8.self) } else { nil } }
        #expect(out("a \(token) b", .markdown) == "a \(LinkWorks.cover) b" && out("a \(token) b", .page) == "a \(LinkWorks.cover) b")
        // A picture inside a page is long and random, and stays.
        #expect(out("<img src=\"data:image/png;base64,\(noise)\">", .page)?.contains(noise) == true)
        #expect(out(head + "\n" + String(repeating: "M1a", count: 12), .text) == nil && out("How to spot \(head) in a file", .markdown) != nil)
        #expect(out("plain", .text) == "plain")
    }

    // MARK: - The road

    @Test func whatNobodyWaitsForIsNotSent() {
        var line = 0, sent: [String] = [], held: [(String, ([LinkPicture]) -> Void)] = []
        func four(_ id: String) -> [LinkPicture] { (0 ..< 4).map { LinkPicture(id: id, chunk: Data([UInt8($0)]), done: $0 == 3, error: nil) } }
        let p = PhonePictures(backlog: { line }, send: { line += 100_000; sent.append($0.id) }, load: { held.append(($0, $1)) })
        p.want("a"); p.want("b")
        held[0].1(four("a"))
        #expect(sent == ["a"])
        // Left in the middle: the rest stays, and the next one goes on.
        p.drop("a"); line = 0; p.drained()
        #expect(sent == ["a"] && held.map(\.0) == ["a", "b"])
        // Left while it was read, and left before.
        p.want("c"); p.drop("c"); p.drop("b")
        held[1].1(four("b"))
        #expect(sent == ["a"] && held.count == 2)
        // Given up and wanted again in the same breath.
        p.want("d"); p.drop("d"); p.want("d")
        held[2].1(four("d"))
        for _ in 0 ..< 8 { line = 0; p.drained() }
        #expect(sent == ["a", "d", "d", "d", "d"] && held.count == 3)
    }

    @Test func aPhoneAsksOverTheLink() async throws {
        let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("phones-\(UUID().uuidString).json")
        let phone = PhoneOnAPipe(), pairings = PhonePairings(file: u), hub = PhoneHub(pairings: pairings, port: 0)
        pairings.add(phone.pairing)
        let cloud = try session("c1", cwd: "/p", more: ["entrypoint": "cloud"])
        hub.sessions = { [cloud] }
        hub.adopt(phone.mac, fromRelay: phone.pairing.id)
        phone.connect()
        #expect(try await phone.until { if case .pong = $0 { true } else { nil } } == true)
        for id in ["c1", "nobody"] {
            phone.say(.wantWorks(session: id))
            #expect(try await phone.until { if case .works(let w) = $0, w.session == id { w.isEmpty } else { nil } } == true)
        }
        phone.say(.dropPicture(id: "work/x"))
        phone.say(.wantPicture(id: "work/x"))
        #expect(try await phone.until { if case .picture(let p) = $0, p.id == "work/x" { p.error != nil && p.done } else { nil } } == true)
        phone.mac.close()
    }

    @Test func bothSidesUnderstandAnOlderOne() throws {
        for m in [PhoneMessage.wantWorks(session: "s"), .dropPicture(id: "work/1")] { #expect(LinkProtocol.decode(PhoneMessage.self, LinkProtocol.encode(m)) == m) }
        let w = LinkWorks(session: "s", artifacts: [.init(url: link(id22), title: "A", ts: 1)], files: [.init(id: "1", name: "a.pdf", folder: "docs", kind: "pdf", bytes: 3, ts: 2)])
        #expect(LinkProtocol.decode(MacMessage.self, LinkProtocol.encode(MacMessage.works(w))) == .works(w))
        // One from the future: another kind of document, and a field more.
        let new = Data(#"{"works":{"_0":{"session":"s","artifacts":[],"more":1,"files":[{"id":"1","name":"a.zzz","folder":"","kind":"hologram","bytes":1,"ts":1}]}}}"#.utf8)
        guard case .works(let l)? = LinkProtocol.decode(MacMessage.self, new) else { Issue.record("not read"); return }
        #expect(l.files[0].known == nil && l.files[0].gone == nil)
    }

    // MARK: - The menu

    @Test func aRowsMenuOpensThem() async throws {
        let st = try stage()
        #expect(WorksMenu.item(for: st.session, works: st.works) == nil)
        for _ in 0 ..< 200 where st.works.known("s1") == nil { try await Task.sleep(for: .milliseconds(20)) }
        // Known to have nothing: no line. One nobody looked at yet fills itself in while it is open.
        #expect(st.works.known("s1")?.isEmpty == true && WorksMenu.item(for: st.session, works: st.works, whenUnknown: true) == nil)
        try wrote(st, "docs/plan.md", "# Plan")
        let new = Works(home: st.home.path, temporary: ["/nowhere/"], transcripts: { [log = st.log] _ in [log] })
        let first = try #require(WorksMenu.item(for: st.session, works: new, whenUnknown: true)), sub = try #require(first.submenu)
        #expect(sub.items.map(\.title) == ["Looking…"])
        for _ in 0 ..< 200 where sub.items.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(sub.items.map(\.title) == ["plan.md", "Show plan.md in Finder"] && sub.items.last?.isAlternate == true)

        let m = NSMenu(), before = WorksMenu.open
        defer { WorksMenu.open = before }
        var went: [URL] = []
        WorksMenu.open = { went.append($0) }
        WorksMenu.fill(m, LinkWorks(session: "s", artifacts: [.init(url: link(id22), title: "Report", ts: 1)],
                                    files: [.init(id: "1", name: "a.pdf", folder: "docs", kind: "pdf", bytes: 3, ts: 2, gone: true)]))
        #expect(m.items.map(\.title) == ["Report", "", "a.pdf (no longer there)"] && m.items[2].action == nil)
        _ = m.items[0].target?.perform(try #require(m.items[0].action), with: m.items[0])
        #expect(went.map(\.absoluteString) == [link(id22)])
        WorksMenu.fill(m, LinkWorks(session: "s"))
        #expect(m.items.map(\.title) == ["Nothing yet"])
    }

    // MARK: - For real

    /// `AGENTBAR_WORKS_LOGS=<folders>`: counts over this Mac's own transcripts. Prints numbers
    /// and kinds, never a name or a word of them.
    @Test func overRealTranscripts() async throws {
        guard let list = ProcessInfo.processInfo.environment["AGENTBAR_WORKS_LOGS"] else { return }
        var kinds: [String: Int] = [:], artifacts = 0, sessions = 0, bytes = 0, slow = 0.0, with = 0
        for folder in list.split(separator: ":") {
            let all = FileManager.default.enumerator(at: URL(fileURLWithPath: String(folder)), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for u in all where u.pathExtension == "jsonl" && !u.path.contains("/subagents/") {
                let rows = PhoneTalk.rows(u, bytes: 1 << 20).compactMap { (try? JSONSerialization.jsonObject(with: Data($0.text.utf8))) as? [String: Any] }
                let codex = u.lastPathComponent.hasPrefix("rollout-")
                guard let cwd = rows.lazy.compactMap({ $0["cwd"] as? String ?? ($0["payload"] as? [String: Any])?["cwd"] as? String }).first else { continue }
                let sent = ((try? FileManager.default.contentsOfDirectory(at: u.deletingPathExtension().appendingPathComponent("subagents"), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }
                let w = Works(transcripts: { _ in [u] + sent }), s = try session("x\(sessions)", cwd: cwd, agent: codex ? "codex" : "claude"), began = Date()
                let l = await looked(w, s)
                slow = max(slow, Date().timeIntervalSince(began)); sessions += 1; artifacts += l.artifacts.count
                bytes += ([u] + sent).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
                if !l.isEmpty { with += 1 }
                for f in l.files {
                    guard let p = w.place(f.id) else { continue }
                    kinds[f.kind, default: 0] += 1
                    if case .failure(let why) = WorkFile.read(p.path, kind: p.kind, on: .init(home: NSHomeDirectory(), work: p.work)) { kinds["refused: " + why.text, default: 0] += 1 }
                }
            }
        }
        print("WORKS sessions \(sessions), with something \(with), \(bytes >> 20) MB, slowest \(slow) s, artifacts \(artifacts), \(kinds.sorted { $0.key < $1.key })")
    }
}

import Cocoa
import Testing
@testable import AgentBar

/// Search and the pull request where they are seen: over the link, in the window, in the menus.
@MainActor @Suite(.serialized) struct FindOnThePhoneTests {
    @Test func aPhoneGetsHitsAndAPageAndNothingWithTheSwitchOff() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("phones-\(UUID().uuidString).json"), h = OldHome()
        defer { try? FileManager.default.removeItem(at: file); PhoneFind.allowed = { PhoneHub.Prefs.oldTalks }; PhoneFind.talks = .shared }
        h.claude([h.you("Where is the lost kosik"), h.said("Košík is in the header")])
        var on = true
        PhoneFind.talks = h.talks; PhoneFind.allowed = { on }
        let phone = PhoneOnAPipe(), pairings = PhonePairings(file: file)
        pairings.add(phone.pairing)
        let hub = PhoneHub(pairings: pairings, port: 0)
        hub.adopt(phone.mac, fromRelay: phone.pairing.id); phone.connect()
        #expect(try await phone.until { if case .pong = $0 { true } else { nil } } == true)
        phone.say(.wantFound(words: "ko")); phone.say(.wantFound(words: "kosik"))
        let f = try #require(try await phone.until { if case .found(let f) = $0, f.done, f.words == "kosik" { f } else { nil } })
        #expect(f.hits.map(\.line) == ["Košík is in the header"])
        phone.say(.wantOldTalk(.init(id: f.hits[0].id, at: f.hits[0].at)))
        let t = try #require(try await phone.until { if case .oldTalk(let t) = $0 { t } else { nil } })
        #expect(t.lines.map(\.text) == ["Where is the lost kosik", "Košík is in the header"])
        on = false; phone.got = []
        phone.say(.wantFound(words: "header")); phone.say(.wantOldTalk(t.ask))
        #expect(try await phone.until { if case .found(let f) = $0 { f } else { nil } } == LinkFound(words: "header", done: true, missing: PhoneFind.off))
        #expect(try await phone.until { if case .oldTalk(let t) = $0 { t } else { nil } }?.missing == PhoneFind.off)
        phone.say(.wantFound(words: nil))
        phone.mac.close()
        #expect(hub.connected.isEmpty)
    }

    /// The version before this one, on either side.
    @Test func olderOnesAreUnderstoodAndUnderstand() throws {
        let old = #"{"id":"a","agent":"claude","agentName":"Claude","state":"tool","label":"","project":"p","branch":"b","startedAt":1,"ts":1,"prompt":"","recap":"","activity":[],"subagents":0,"collision":false,"cloud":false,"scene":"idle"}"#
        #expect(try JSONDecoder().decode(LinkSession.self, from: Data(old.utf8)).pull == nil)
        #expect(LinkProtocol.decode(PhoneMessage.self, Data(#"{"wantSomethingNew":{}}"#.utf8)) == nil)
        for m in [PhoneMessage.wantFound(words: nil), .wantFound(words: "x"), .wantOldTalk(.init(id: "a", at: 5, part: .before))] {
            #expect(LinkProtocol.decode(PhoneMessage.self, LinkProtocol.encode(m)) == m)
        }
    }

    private func save(_ b: NSBitmapImageRep?, _ name: String) throws {
        let b = try #require(b)
        guard let dir = ProcessInfo.processInfo.environment["AGENTBAR_PICTURES"] else { return }
        try b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
    private func hit(_ i: Int, _ project: String, _ line: String, mine: Bool = false) -> LinkOldHit {
        .init(id: "h\(i)", agent: i % 2 == 0 ? "claude" : "codex", agentName: i % 2 == 0 ? "Claude" : "Codex", project: project, ts: Date().timeIntervalSince1970 - Double(i * i) * 90_000, line: line, mine: mine, at: 1)
    }

    @Test func thePageSaysWhatItFoundAndReadsIt() throws {
        _ = NSApplication.shared
        let page = FindPage(OldHome().talks)
        try save(page.bitmap(), "find-empty")
        #expect(FindPage.said(LinkFound(words: "x")) == "Looking…" && FindPage.said(LinkFound(words: "x", done: true)).hasPrefix("Not said"))
        page.look("total"); let hits = [hit(1, "checkout", "The total stays the same however often the currency changes, and there is a test for it."), hit(3, "billing", "Invoices show the wrong total for yearly plans", mine: true), hit(20, "a-project-with-a-very-long-name-that-goes-on-and-on-and-on-for-ever", "Total")]
        page.found = LinkFound(words: "total", hits: hits, done: true)
        try save(page.bitmap(), "find-hits")
        #expect(page.hotspots.count == 3)
        let lines: [LinkTalk.Line] = [.init(id: "1", kind: .you, text: "Customers say the total jumps", ts: 1_760_000_000), .init(id: "2", kind: .tool, text: "total.ts", verb: "Read"), .init(id: "3", kind: .output, text: "secret output"),
                                      .init(id: "4", kind: .said, text: "It was rounded twice.\n\nThe total stays the same now.", ts: 1_760_000_100)]
        page.show(LinkOldTalk(ask: .init(id: "h1", at: 1), lines: lines, found: "4", earlier: 5, later: 9), of: hits[0])
        try save(page.bitmap(), "find-read")
        #expect(page.hotspots.count == 3)
        let words = FindPage.words(try #require(page.talk), hits[0], "total").string
        #expect(words.contains("Codex") && words.contains("Read total.ts") && !words.contains("secret output"))
        // The next words lead back to what is found.
        page.look("t")
        #expect(page.open == nil && page.found == nil)
    }

    private final class Knows: PullAsker {
        func hosts() -> Set<String> { ["github.com"] }
        func pull(of b: PullRemote.Branch, in p: PullRemote) -> Result<LinkPull?, PullRequests.Failure> { .success(LinkPull(number: 123, state: "open", failing: true, url: "https://\(p.full)/pull/123")) }
    }

    @Test func aRowTheMenuAndTheSessionsPageNameIt() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("row-\(UUID().uuidString)"), git = dir.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); PullRequests.shared = PullRequests() }
        try Data("ref: refs/heads/feat/x\n".utf8).write(to: git.appendingPathComponent("HEAD"))
        try Data("[remote \"origin\"]\n\turl = git@github.com:me/shop.git\n".utf8).write(to: git.appendingPathComponent("config"))
        let file = dir.appendingPathComponent("s.json"), now = Date().timeIntervalSince1970
        try JSONSerialization.data(withJSONObject: ["v": 1, "state": "tool", "sessionId": "a", "cwd": dir.path, "project": "webshop", "agent": "claude", "label": "Editing total.ts", "prompt": "Make the total right", "ts": now, "startedAt": now - 900, "started": true]).write(to: file)
        let s = try #require(Session(fileURL: file))
        // Switched off, nothing is named.
        #expect(PullLine.make(for: s) == nil && PullOpener.item(for: s) == nil)
        let p = PullRequests(gh: Knows(), on: { true })
        PullRequests.shared = p
        p.look([s])
        while p.busy { try await Task.sleep(for: .milliseconds(5)) }
        #expect(PullLine.make(for: s)?.stringValue == "PR #123" && PullOpener.item(for: s)?.title == "Open PR #123, checks failing")
        let stack = NSStackView()
        stack.orientation = .vertical
        for style in [IslandRowView.Style.hero, .compact] {
            let row = IslandRowView(session: s, mark: nil, style: style) { _ in }
            row.widthAnchor.constraint(equalToConstant: 380).isActive = true
            stack.addArrangedSubview(row)
        }
        stack.wantsLayer = true; stack.layer?.backgroundColor = .black
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize); stack.layoutSubtreeIfNeeded()
        let rep = try #require(stack.bitmapImageRepForCachingDisplay(in: stack.bounds))
        stack.cacheDisplay(in: stack.bounds, to: rep)
        try save(rep, "mac-rows")
        let page = SessionPage()
        page.model = SessionDetail(subject: .init(s)); page.pull = p.pull(for: s)
        try save(page.bitmap(), "mac-session")
        #expect(page.hotspots.contains { $0.0.height == 24 })
    }

    @Test func bothMenusHaveOneRowForIt() {
        _ = NSApplication.shared
        #expect(IslandController(mascot: MascotDriver()).menuItems().filter { $0.title == "Search Old Conversations…" }.count == 1)
        #expect(MenuBuilder.findRow().target === WrapWindow.shared)
    }
}

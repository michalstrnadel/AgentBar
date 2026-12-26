import Darwin
import Foundation
import Testing
@testable import AgentBar

/// A made-up home with made-up conversations. Nobody's own are ever read here.
final class OldHome {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("old-talks-\(UUID().uuidString)")
    var records: [HistoryStore.Record] = []
    private var clock = 1_760_000_000.0
    deinit { try? FileManager.default.removeItem(at: root) }

    func iso(_ t: Double) -> String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: t)) }
    func json(_ o: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: .withoutEscapingSlashes), as: UTF8.self) }

    func you(_ t: String, cwd: String = "/Users/me/src/webshop") -> String {
        clock += 60
        return json(["type": "user", "cwd": cwd, "timestamp": iso(clock), "message": ["role": "user", "content": t]])
    }
    func said(_ t: String, side: Bool = false) -> String {
        clock += 60
        return json(["type": "assistant", "isSidechain": side, "timestamp": iso(clock), "message": ["role": "assistant", "content": [["type": "text", "text": t]]]])
    }
    func ran(_ command: String, _ result: String) -> [String] {
        let id = UUID().uuidString
        return [json(["type": "assistant", "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": "Bash", "input": ["command": command]]]]]),
                json(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": result]]]])]
    }
    /// `age`: hours since anything was written to it.
    @discardableResult
    func claude(_ lines: [String], name: String = UUID().uuidString, age: Double = 1, folder: String = "-Users-me-src-webshop") -> URL {
        write(lines.joined(separator: "\n") + "\n", to: "claude/projects/\(folder)/\(name).jsonl", age)
    }
    @discardableResult
    func codex(_ words: [(Bool, String)], cwd: String, age: Double = 1) -> URL {
        var l = [json(["type": "session_meta", "payload": ["cwd": cwd]])]
        for (mine, t) in words {
            l.append(json(["timestamp": iso(clock), "type": "response_item", "payload": ["type": "message", "role": mine ? "user" : "assistant", "content": [["type": mine ? "input_text" : "output_text", "text": t]]]]))
        }
        return write(l.joined(separator: "\n") + "\n", to: "codex/sessions/2026/10/01/rollout-2026-10-01T10-00-00-\(UUID().uuidString.lowercased()).jsonl", age)
    }
    @discardableResult
    func write(_ s: String, to path: String, _ age: Double) -> URL {
        let u = root.appendingPathComponent(path)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(s.utf8).write(to: u)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age * 3600)], ofItemAtPath: u.path)
        return u
    }
    var talks: OldTalks {
        let t = OldTalks()
        t.places = { [self] in OldTalks.Places(claude: [root.appendingPathComponent("claude/projects")], codex: root.appendingPathComponent("codex"), history: { self.records }) }
        return t
    }
    func find(_ words: String, most: Int = OldTalks.most) -> LinkFound {
        var last = LinkFound(words: "")
        let lock = NSLock()
        talks.run(words, most: most) { f in lock.lock(); if !last.done { last = f }; lock.unlock() }
        return last
    }
}

@Suite struct OldTalkBytesTests {
    @Test func lettersLoseTheirAccentsAndCapitalsHoweverTheyAreWritten() {
        func f(_ s: String) -> String { String(decoding: OldTalkBytes.fold(s), as: UTF8.self) }
        #expect(f("Příšerně ŽLUŤOUČKÝ kůň") == "priserne zlutoucky kun")
        #expect(f("Příšerně".decomposedStringWithCanonicalMapping) == "priserne")
        #expect(f("Tiếng Việt") == "tieng viet" && f("ПРИВЕТ") == "привет")
        #expect(f("日本 🚀 ok") == "日本 🚀 ok" && f("") == "")
        // Across the sixteen bytes that are done at once.
        for n in 0 ..< 40 { let pad = String(repeating: "A", count: n); #expect(f(pad + "Č" + pad + "Z") == pad.lowercased() + "c" + pad.lowercased() + "z") }
    }

    @Test func brokenBytesNeverGrow() {
        var g = SystemRandomNumberGenerator()
        for _ in 0 ..< 500 {
            let a = (0 ..< Int.random(in: 1 ... 90, using: &g)).map { _ in UInt8.random(in: 0 ... 255, using: &g) }
            // A byte more, which has to stay as it was.
            var out = [UInt8](repeating: 0xAB, count: a.count + 1)
            let n = a.withUnsafeBufferPointer { s in out.withUnsafeMutableBufferPointer { OldTalkBytes.fold(s.baseAddress!, a.count, into: $0.baseAddress!) } }
            #expect(n <= a.count && out.last == 0xAB)
        }
    }
}

@Suite struct OldTalksTests {
    @Test func wordsAreFoundWithoutAccentsInBothAgentsConversations() throws {
        let h = OldHome()
        h.claude([h.you("Oprav prosím příšerně žluťoučké tlačítko v košíku"), h.said("Hotovo, tlačítko je zelené.")], age: 2)
        h.codex([(true, "Proč je kosik prázdný?"), (false, "Košík se maže při odhlášení.")], cwd: "/Users/me/src/billing", age: 1)
        let f = h.find("kosik")
        // The latest conversation first, and in each the latest line.
        #expect(f.done && !f.short && f.hits.map(\.agent) == ["codex", "claude"])
        #expect(f.hits.first?.project == "billing" && f.hits.first?.mine == false && f.hits.first?.line == "Košík se maže při odhlášení.")
        let g = h.find("ZLUTOUCKE priserne")
        #expect(g.hits.count == 1 && g.hits[0].project == "webshop" && g.hits[0].mine && g.hits[0].line.contains("příšerně žluťoučké"))
        #expect(LinkWords.ranges(of: "zlutoucke", in: g.hits[0].line).map { String(g.hits[0].line[$0]) } == ["žluťoučké"])
        #expect(h.find("nikde").hits.isEmpty && h.find("nikde").done)
    }

    @Test func aProjectIsFoundByItsNameAndNarrowedByAWord() {
        let h = OldHome()
        h.claude([h.you("Start"), h.said("Ready"), h.you("Make the header smaller")], age: 3)
        h.codex([(true, "Make the total right")], cwd: "/Users/me/src/billing")
        #expect(h.find("webshop").hits.map(\.line) == ["Make the header smaller"])
        #expect(h.find("make").hits.count == 2)
        #expect(h.find("billing make").hits.map(\.agent) == ["codex"])
        #expect(h.find("billing header").hits.isEmpty)
    }

    @Test func onlyWhatWasSaidCounts() {
        let h = OldHome()
        h.claude([h.you("Look around")] + h.ran("cat needle.txt", "the needle is here") + [h.said("needle in a subagent", side: true), h.said("Nothing found")])
        h.claude([h.you("needle")], name: "agent-a1b2")
        // A word every line of the file has in its own frame, and nobody said.
        #expect(h.find("needle").hits.isEmpty && h.find("timestamp").hits.isEmpty)
        #expect(h.find("a").hits.isEmpty && h.find("  ").hits.isEmpty)
    }

    /// "message" is in every line's frame. It is found however long ago it was said.
    @Test func aWordOfTheFrameIsFoundWhereItWasSaid() {
        let h = OldHome()
        h.claude([h.you("The commit message is wrong")] + (0 ..< 700).map { h.said("step \($0)") })
        #expect(h.find("message").hits.map(\.line) == ["The commit message is wrong"])
    }

    @Test func aQuoteAndABackslashAreWordsToo() {
        let h = OldHome()
        h.claude([h.you(#"Say "hello there" from C:\work"#)])
        #expect(h.find(#""hello"#).hits.count == 1 && h.find(#"c:\work"#).hits.count == 1)
    }

    @Test func secretsAreCoveredAndCannotBeGuessedAt() throws {
        let h = OldHome(), secret = "zebra77stripes42"
        h.claude([h.you("Use the staging password=\(secret) for the deploy"), h.said("password: \(secret) is in the file")]
                 + h.ran("deploy --password=\(secret)", "token=\(secret)") + [h.said("Deployed")])
        #expect(h.find("zebra77").hits.isEmpty && h.find(secret).hits.isEmpty)
        let hit = try #require(h.find("staging").hits.first)
        #expect(hit.line.contains(SecretMask.cover) && !hit.line.contains("zebra"))
        let page = h.talks.page(LinkOldAsk(id: hit.id, at: hit.at)), all = page.lines.map(\.text).joined(separator: "\n")
        #expect(page.lines.count == 5 && !all.contains("zebra") && all.contains(SecretMask.cover))
        // Cut in the middle of it, it is covered all the same.
        #expect(!PhoneTalk.text(String(repeating: "x ", count: 740) + "password=" + secret, covered: true).contains("zeb"))
    }

    @Test func itStopsAtItsLimitAndSaysSo() {
        let h = OldHome()
        for i in 0 ..< 12 { h.claude([h.you("common word number \(i)")], age: Double(i + 1)) }
        let f = h.find("common", most: 5)
        #expect(f.done && f.short && f.hits.count == 5)
        #expect(!h.find("common", most: 12).short)
        let slow = h.talks
        slow.patience = -1
        var last: LinkFound?
        slow.run("common") { last = $0 }
        #expect(last?.done == true && last?.short == true && last?.hits.isEmpty == true)
    }

    @Test func theNextLetterEndsTheLastSearch() {
        let h = OldHome(), t = h.talks
        for i in 0 ..< 30 { h.claude([h.you("some words \(i)")] + h.ran("ls", String(repeating: "x", count: 100_000)), age: Double(i + 1)) }
        t.workers = 1
        let first = OldTalks.Search()
        first.cancel()
        var told = 0
        t.run("some words", first) { _ in told += 1 }
        #expect(told == 0 && first.files == 0)
        // Ended from its first answer on: the rest of the files stay closed.
        let second = OldTalks.Search()
        t.run("some words", second) { _ in told += 1; second.cancel() }
        #expect(told == 1 && second.files < 5)
    }

    @Test func hugeAndBrokenFilesAreSurvived() throws {
        let h = OldHome()
        let picture = h.json(["type": "user", "message": ["role": "user", "content": [["type": "text", "text": "needle by a picture"], ["type": "image", "data": String(repeating: "A", count: 9_000_000)]]]])
        let u = h.claude([h.you("Before"), picture, "{\"type\":\"user\",\"message\":{\"content\":\"needle cut in ha", "\u{0}\u{1}", "", h.you("needle after it")])
        // Still being written: no line's end, and half a letter.
        let f = try FileHandle(forWritingTo: u)
        try f.seekToEnd(); try f.write(contentsOf: Data("{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"needle \u{159}".utf8.dropLast())); try f.close()
        #expect(h.find("needle").hits.map(\.line) == ["needle after it"])
        h.write("", to: "claude/projects/x/empty.jsonl", 1)
        let dir = h.root.appendingPathComponent("claude/projects/x")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("folder.jsonl"), withIntermediateDirectories: true)
        #expect(mkfifo(dir.appendingPathComponent("pipe.jsonl").path, 0o600) == 0)
        h.write(String(repeating: "\n", count: 3_000_000), to: "claude/projects/x/blank.jsonl", 1)
        let hit = try #require(h.find("needle").hits.first)
        let page = h.talks.page(LinkOldAsk(id: hit.id, at: hit.at))
        #expect(page.found != nil && page.found == page.lines.first { $0.text == "needle after it" }?.id)
        // Past the picture, back to the beginning.
        var back = page
        for _ in 0 ..< 6 { if let e = back.earlier { back = try #require(back.joined(h.talks.page(LinkOldAsk(id: hit.id, at: e, part: .before)))) } }
        #expect(back.earlier == nil && back.lines.first?.text == "Before")
    }

    @Test func aLongConversationIsReadInPagesWithoutAGap() throws {
        let h = OldHome()
        var l: [String] = []
        for i in 0 ..< 300 { l.append(h.you("question \(i)")); l += h.ran("step \(i)", String(repeating: "o", count: i % 40 == 0 ? 700_000 : 200)); l.append(h.said("answer \(i)")) }
        h.claude(l)
        let hit = try #require(h.find("answer 200").hits.first), t = h.talks
        var all = t.page(LinkOldAsk(id: hit.id, at: hit.at))
        #expect(all.lines.count >= 20 && all.lines.count <= OldTalkPage.most + 4 && all.earlier != nil && all.later != nil)
        #expect(all.lines.first { $0.id == all.found }?.text == "answer 200")
        for _ in 0 ..< 200 { guard let e = all.earlier else { break }; all = try #require(all.joined(t.page(LinkOldAsk(id: hit.id, at: e, part: .before)))) }
        for _ in 0 ..< 200 { guard let e = all.later else { break }; all = try #require(all.joined(t.page(LinkOldAsk(id: hit.id, at: e, part: .after)))) }
        #expect(all.earlier == nil && all.later == nil)
        let words = all.lines.filter { $0.kind == .you || $0.kind == .said }.map(\.text)
        #expect(words == (0 ..< 300).flatMap { ["question \($0)", "answer \($0)"] })
        #expect(Set(all.lines.map(\.id)).count == all.lines.count)
    }

    @Test func onlyAConversationOfThisMacCanBeNamed() {
        let h = OldHome()
        h.claude([h.you("hello")])
        for id in ["", "../../etc/passwd", "/etc/passwd", "n", "0123456789abcdef01234567"] {
            #expect(h.talks.page(LinkOldAsk(id: id, at: 0)).missing == OldTalks.gone)
        }
        let id = h.find("hello").hits[0].id
        #expect(!id.contains("/") && id.count == 24)
        // Any place in it is a place; it is never read past its end.
        #expect(h.talks.page(LinkOldAsk(id: id, at: .max)).lines.map(\.text) == ["hello"])
        #expect(h.talks.page(LinkOldAsk(id: id, at: 7, part: .after)).lines.isEmpty)
    }

    /// The phone's notification centre knows the session and nothing of its file.
    @Test func aSessionThatIsOverIsReadByItsName() {
        let h = OldHome(), f = h.codex([(true, "fix it"), (false, "fixed")], cwd: "/x/shop")
        h.claude([h.you("hello"), h.said("goodbye")], name: "a1b2")
        #expect(h.talks.page(LinkOldAsk(id: LinkOldHit.id(session: "a1b2"), at: LinkOldHit.end)).lines.map(\.text) == ["hello", "goodbye"])
        #expect(h.talks.page(LinkOldAsk(id: LinkOldHit.id(session: "codex-" + f.deletingPathExtension().lastPathComponent.suffix(36)), at: LinkOldHit.end)).lines.last?.text == "fixed")
        #expect(h.talks.page(LinkOldAsk(id: LinkOldHit.id(session: "../a1b2"), at: 0)).missing == OldTalks.gone)
    }

    @Test func otherAgentsAreFoundByWhatAgentBarNoted() throws {
        let h = OldHome(), line = #"{"agent":"gemini","sessionId":"g1","project":"docs","cwd":"/x/docs","prompt":"Zkontroluj odkazy, password=zebra77stripes42","label":"Done","endedAt":1760000000,"startedAt":1759999000,"state":"done"}"#
        h.records = HistoryStore.read(url: h.write(line + "\n", to: "history.jsonl", 0))
        try #require(h.records.count == 1)
        let hit = try #require(h.find("docs odkazy").hits.first)
        #expect(hit.agent == "gemini" && !hit.line.contains("zebra"))
        let page = h.talks.page(LinkOldAsk(id: hit.id, at: 0))
        #expect(page.missing?.contains("only what it noted") == true && page.lines.first?.kind == .you && !page.lines[0].text.contains("zebra"))
    }

    /// See `bench/old-talks.py`.
    @Test func bench() throws {
        guard let dir = ProcessInfo.processInfo.environment["AGENTBAR_FIND_BENCH"] else { return }
        let root = URL(fileURLWithPath: dir), t = OldTalks()
        t.places = { OldTalks.Places(claude: [root.appendingPathComponent("claude/projects")], codex: root.appendingPathComponent("codex"), history: { [] }) }
        t.patience = 60
        func used() -> Int {
            var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
            return Int(i.phys_footprint) >> 20
        }
        let files = OldTalks.files(t.places())
        let size = files.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.url.path)[.size] as? Int) ?? 0) } >> 20
        print("bench: \(files.count) files, \(size) MB, \(t.workers) at once, \(used()) MB before")
        for words in ["neverheard", "neverheard", "priserne zlutoucky", "timestamp", "project42", "button"] {
            var first: Double?, last = LinkFound(words: ""), top = 0
            let s = OldTalks.Search(), began = Date(), lock = NSLock()
            t.run(words, s) { f in lock.lock(); if first == nil, !f.hits.isEmpty { first = Date().timeIntervalSince(began) }; top = max(top, used()); if !last.done { last = f }; lock.unlock() }
            print(words, String(format: ": %d found, first %.2f s, all %.2f s, %d files opened, %d MB", last.hits.count, first ?? -1, Date().timeIntervalSince(began), s.files, top))
            if let h = last.hits.last { let b = Date(); let p = t.page(LinkOldAsk(id: h.id, at: h.at)); print(String(format: "  a page of it: %d lines, %.3f s", p.lines.count, Date().timeIntervalSince(b))) }
        }
    }
}

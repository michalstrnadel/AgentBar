import Foundation
import Testing
@testable import AgentBar

/// The conversation shown on the iPhone, read out of the agents' own files.
@Suite struct PhoneTalkTests {
    private func rows(_ lines: [Any]) -> [PhoneTalk.Row] {
        var at: UInt64 = 0
        return lines.map { l in
            let s = String(decoding: try! JSONSerialization.data(withJSONObject: l, options: [.withoutEscapingSlashes]), as: UTF8.self)
            defer { at += UInt64(s.utf8.count) + 1 }
            return PhoneTalk.Row(at: at, text: Substring(s))
        }
    }
    private func claude(_ type: String, _ content: Any, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["type": type, "timestamp": "2026-12-24T10:00:00.000Z", "message": ["content": content]].merging(extra) { $1 }
    }
    private func short(_ l: [LinkTalk.Line]) -> [String] { l.map { "\($0.kind.rawValue) \($0.verb)|\($0.text)" } }

    @Test func aClaudeTurnReadsAsATalk() {
        let lines = PhoneTalk.claude(rows([
            claude("user", "Fix the bug\nin the parser"),
            claude("user", "<system-reminder>x</system-reminder>"),
            claude("user", "hidden", ["isMeta": true]),
            claude("user", "a summary", ["isCompactSummary": true]),
            claude("assistant", [["type": "thinking", "thinking": "hm"], ["type": "text", "text": "Looking.\n\nThen fixing."]]),
            claude("assistant", [["type": "tool_use", "id": "a", "name": "Read", "input": ["file_path": "/x/Parser.swift"]]]),
            claude("user", [["type": "tool_result", "tool_use_id": "a", "content": "the whole file"]]),
            claude("assistant", [["type": "tool_use", "id": "b", "name": "Bash", "input": ["command": "cd /x && swift test"]]]),
            claude("user", [["type": "tool_result", "tool_use_id": "b", "content": [["type": "text", "text": "\u{1b}[31mok\u{1b}[0m\nall passed"]]]]),
            claude("assistant", [["type": "tool_use", "id": "c", "name": "mcp__docs__find", "input": [:]]]),
            claude("user", [["type": "tool_result", "tool_use_id": "c", "is_error": true, "content": "no such page"]]),
            claude("assistant", [["type": "text", "text": "a subagent"]], ["isSidechain": true]),
        ]))
        #expect(short(lines) == ["you |Fix the bug\nin the parser", "said |Looking.\n\nThen fixing.", "tool Read|Parser.swift",
                                 "tool Run|swift test", "output |ok\nall passed", "tool Use|find", "failed |no such page"])
        #expect(Set(lines.map(\.id)).count == lines.count)
        #expect(lines[0].ts == 1_798_106_400)
    }

    @Test func aCodexTurnReadsAsATalk() {
        func item(_ p: [String: Any]) -> [String: Any] { ["type": "response_item", "timestamp": "2026-12-24T10:00:00Z", "payload": p] }
        func said(_ role: String, _ kind: String, _ t: String) -> [String: Any] { item(["type": "message", "role": role, "content": [["type": kind, "text": t]]]) }
        let lines = PhoneTalk.codex(rows([
            said("developer", "input_text", "rules"), said("user", "input_text", "# AGENTS.md instructions"), said("user", "input_text", "<environment_context>"),
            said("user", "input_text", "Tidy up"), said("assistant", "output_text", "On it."),
            item(["type": "function_call", "name": "exec_command", "arguments": #"{"cmd":"ls"}"#, "call_id": "1"]),
            item(["type": "function_call_output", "call_id": "1", "output": "Chunk ID: 1\nWall time: 0.1 seconds\nProcess exited with code 2\nOutput:\nno such file"]),
            item(["type": "custom_tool_call", "name": "apply_patch", "input": "*** Update File: src/a.swift\n"]),
            item(["type": "function_call_output", "call_id": "2", "output": "Exit code: 0\nWall time: 0.1 seconds\nOutput:\ndone"]),
        ]))
        #expect(short(lines) == ["you |Tidy up", "said |On it.", "tool Run|ls", "failed |no such file", "tool Edit|a.swift", "output |done"])
    }

    @Test func nothingHidesInTheText() {
        #expect(PhoneTalk.text("a\u{202E}b\u{200B}c\u{0007}\nd\te") == "abc\nd    e")
        let long = PhoneTalk.text(String(repeating: "x", count: 5_000))
        #expect(long.count == 1_500 && long.hasSuffix("…"))
        let end = PhoneTalk.text(String(repeating: "x", count: 5_000) + "end", end: true, limit: 100)
        #expect(end.count == 100 && end.hasPrefix("…") && end.hasSuffix("end"))
        // What was said comes whole, up to what only a pasted file reaches.
        #expect(PhoneTalk.Cut().words >= 16_000)
        #expect(PhoneTalk.text("10%\r50%\r100%") == "100%")
        #expect(PhoneTalk.text("one\r\ntwo") == "one\ntwo")
    }

    @Test func onlyTheEndIsSentAndItFitsAFrame() {
        let many = (0 ..< 200).map { LinkTalk.Line(id: "\($0)", kind: .said, text: "hi") }
        #expect(PhoneTalk.tail(many).map(\.id) == (120 ..< 200).map(String.init))
        let big = (0 ..< 200).map { LinkTalk.Line(id: "\($0)", kind: .said, text: String(repeating: "ž", count: 1_500)) }
        let sent = LinkProtocol.encode(MacMessage.talk(LinkTalk(session: "s", lines: PhoneTalk.tail(big))))
        #expect(sent.count < 160_000 && PhoneTalk.tail(big).last?.id == "199")
    }

    @Test func aLineKeepsItsIdWhenTheWindowMoves() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("talk-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let line = { (n: Int) in #"{"type":"assistant","message":{"content":[{"type":"text","text":"line \#(n)"}]}}"# + "\n" }
        try (0 ..< 50).map(line).joined().write(to: url, atomically: true, encoding: .utf8)
        let before = PhoneTalk.claude(PhoneTalk.rows(url, bytes: 1_000))
        #expect(before.count > 3 && before.last?.text == "line 49")
        try (0 ..< 53).map(line).joined().write(to: url, atomically: true, encoding: .utf8)
        let after = PhoneTalk.claude(PhoneTalk.rows(url, bytes: 1_000))
        #expect(after.last?.text == "line 52")
        #expect(after.first { $0.text == "line 49" }?.id == before.last?.id)
    }

    private func session(_ agent: String, id: String = "s1", _ extra: [String: Any] = [:]) throws -> Session {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(id)-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONSerialization.data(withJSONObject: ["agent": agent, "sessionId": id, "state": "done", "started": true, "ts": 1, "pid": 1].merging(extra) { $1 }).write(to: url)
        return try #require(Session(fileURL: url))
    }

    @Test func anotherAgentShowsWhatItsHooksSaid() throws {
        let s = try session("gemini", ["prompt": "Fix it", "recap": "Fixed."])
        let t = PhoneTalk.little(s, why: "why")
        #expect(t.missing == "why" && short(t.lines) == ["you |Fix it", "said |Fixed."])
    }

    @Test @MainActor func followingSendsAgainOnlyWhenItGrows() async throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("talk-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let line = { (t: String) in #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(t)"}]}}"# + "\n" }
        try line("one").write(to: url, atomically: true, encoding: .utf8)
        let s = try session("claude")
        var got: [LinkTalk] = []
        let f = PhoneTalkFollow(session: "s1", find: { s }, locate: { _ in url }, older: { true }, send: { got.append($0) })
        f.start()
        func until(_ n: Int) async throws { for _ in 0 ..< 200 where got.count < n { try await Task.sleep(for: .milliseconds(100)) } }
        try await until(1)
        try await Task.sleep(for: .milliseconds(1_800))
        #expect(got.map { $0.lines.map(\.text) } == [["one"]])
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd(); try h.write(contentsOf: Data(line("two").utf8)); try h.close()
        try await until(2)
        #expect(got.last?.lines.map(\.text) == ["one", "two"])
        #expect(got.last?.lines.first?.id == got.first?.lines.first?.id)
        f.stop()
    }

    // MARK: - All of it

    private func said(_ t: String) -> String { #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(t)"}]}}"# + "\n" }
    private func ran(_ n: Int, _ out: String) -> String {
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t\#(n)","name":"Bash","input":{"command":"ls \#(n)"}}]}}"# + "\n"
            + #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t\#(n)","content":"\#(out)"}]}}"# + "\n"
    }
    private func queued(_ t: String, _ origin: String = #"{"kind":"human"}"#, mode: String = "prompt") -> String {
        #"{"parentUuid":"x","isSidechain":false,"attachment":{"type":"queued_command","prompt":\#(t),"commandMode":"\#(mode)","origin":\#(origin)},"type":"attachment"}"# + "\n"
    }
    private func file(_ s: String) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("talk-\(UUID().uuidString).jsonl")
        try s.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// What a person adds while the agent works, here or from the phone, is theirs all the same.
    @Test func wordsSaidInTheMiddleOfATurnAreThere() {
        let picture = #"[{"type":"text","text":"and this"},{"type":"image","source":{"data":"\#(String(repeating: "A", count: 9_000))"}}]"#
        let all = queued(#""also that""#) + queued(picture) + queued(#""from the phone""#, #"{"kind":"plugin","name":"agentbar","asUser":true}"#)
            + queued(#""a plugin's own""#, #"{"kind":"plugin","name":"x"}"#) + queued(#""<task-notification>""#, #"{"kind":"task-notification"}"#, mode: "task-notification")
        let lines = PhoneTalk.claude(all.split(separator: "\n").enumerated().map { .init(at: UInt64($0), text: $1) })
        #expect(lines.map(\.text) == ["also that", "and this", "from the phone"] && lines.allSatisfy { $0.kind == .you && $0.verb == LinkTalk.Line.mid })
    }

    @Test func aCommandSaysWhatItIsForAndAPasteIsJustItsWords() {
        let s = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Bash","input":{"command":"ls","description":"List the files"}}]}}"# + "\n"
            + #"{"type":"user","message":{"content":[{"type":"text","text":"<pasted_content id=\"72\">\nold words\n</pasted_content>\nswap it"}]}}"# + "\n" + #"{"type":"user","message":{"content":"<command-name>/clear</command-name>"}}"#
        let l = PhoneTalk.claude(s.split(separator: "\n").enumerated().map { .init(at: UInt64($0), text: $1) })
        #expect(l.count == 2 && l[0].note == "List the files" && l[0].text == "ls" && l[1].text == "old words\nswap it")
    }

    /// Pictures and a hundred commands later, what was said is still what is sent.
    @Test func theWorkNeverPushesOutTheWords() throws {
        var s = said("before all")
        for i in 0 ..< 30 { s += said("step \(i)"); for j in 0 ..< 4 { s += ran(i * 10 + j, String(repeating: "o", count: 690)) } }
        s += #"{"type":"api-request-blob","x":"\#(String(repeating: "A", count: 3_000_000))"}"# + "\n"
        let url = try file(s); defer { try? FileManager.default.removeItem(at: url) }
        let w = try #require(TalkWindow(url, codex: false)), words = w.lines.filter { $0.kind == .said }.map(\.text)
        #expect(words.suffix(24) == (6 ..< 30).map { "step \($0)" }[...] && w.lines.contains { $0.kind == .output })
        #expect(LinkProtocol.encode(MacMessage.talk(LinkTalk(session: "s", lines: w.lines))).count < 200_000)
    }

    @Test func fromItsEndAllTheWayToItsBeginning() throws {
        let all = (0 ..< 900).map { said("line \($0)") }.joined()
        let url = try file(all); defer { try? FileManager.default.removeItem(at: url) }
        let w = try #require(TalkWindow(url, codex: false))
        #expect(w.lines.last?.text == "line 899" && w.earlier > 0 && w.earlier == w.lines.first.flatMap(PhoneTalk.place))
        var got = w.lines, at: UInt64? = w.earlier, pages = 0
        let f = OldTalks.File(url: url, agent: "claude", changed: 0)
        while let a = at, a > 0, pages < 30 { let p = OldTalkPage.read(f, .init(id: "x", at: a, part: .before)); got = p.lines + got; at = p.earlier; pages += 1 }
        #expect(got.map(\.text) == (0 ..< 900).map { "line \($0)" } && pages < 8)
    }

    /// Read on, it is what reading it anew would be; half a line waits for its other half.
    @Test func whatIsAddedIsReadOnce() throws {
        let url = try file(said("one") + ran(1, "out")); defer { try? FileManager.default.removeItem(at: url) }
        let w = try #require(TalkWindow(url, codex: false))
        #expect(w.earlier == 0 && w.lines.count == 3)
        let more = #"{"type":"user","message":{"content":"two"}}"# + "\n" + ran(2, "more"), h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd(); try h.write(contentsOf: Data(more.utf8.prefix(30)))
        #expect(w.grew(url) && w.lines.count == 3)
        try h.write(contentsOf: Data(more.utf8.dropFirst(30)))
        #expect(w.grew(url) && w.lines == TalkWindow(url, codex: false)?.lines && w.lines.count == 6)
        try Data(said("anew").utf8).write(to: url)
        #expect(!w.grew(url))
    }

    @Test func theChangeCarriesWhereItBegan() throws {
        let a = LinkTalk(session: "s", lines: [.init(id: "5.0", kind: .said, text: "a")], earlier: 5), b = LinkTalk(session: "s", lines: a.lines + [.init(id: "9.0", kind: .said, text: "b")], earlier: 0)
        #expect(try #require(LinkTalkChange(from: a, to: b)).applied(to: a) == b)
    }

    @Test func aTestRunnersServerIsNobodysPage() {
        let o = AgentPorts.Owner(id: "s", pid: 10, cwd: "/p", ts: 1)
        func ports(_ name: String) -> [String: [Int]] { AgentPorts.match(listeners: [.init(pid: 20, port: 5_173, cwd: "/p", name: name)], owners: [o], parent: { $0 == 20 ? 10 : nil }) }
        #expect(ports("node") == ["s": [5_173]] && ports("swiftpm-testing-helper").isEmpty && ports("xctest").isEmpty && ports("AgentBarPackageTests").isEmpty)
    }
}

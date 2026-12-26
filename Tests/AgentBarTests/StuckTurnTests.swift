import Foundation
import Testing
@testable import AgentBar

/// Each sign of an agent going round in circles, and beside it everything that looks like
/// one and must stay silent.
@Suite struct StuckTurnTests {
    /// A transcript as Claude Code writes it, one call and its result at a time.
    private final class Script {
        var lines: [String] = [], n = 0, at: TimeInterval = 1_800_000_000
        func json(_ o: [String: Any]) { lines.append(String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)) }
        var time: String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: at)) }
        func prompt(_ s: String) { at += 1; json(["type": "user", "timestamp": time, "message": ["role": "user", "content": s]]) }
        func call(_ tool: String = "Bash", _ input: [String: Any], _ result: Any, error: Bool = false, after s: TimeInterval = 5) {
            n += 1; at += s
            json(["type": "assistant", "timestamp": time, "message": ["role": "assistant", "content": [["type": "tool_use", "id": "t\(n)", "name": tool, "input": input] as [String: Any]]] as [String: Any]])
            at += 1
            json(["type": "user", "timestamp": time, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t\(n)", "is_error": error, "content": result] as [String: Any]]] as [String: Any]])
        }
        func sh(_ c: String, _ out: String, error: Bool = false, after s: TimeInterval = 5) { call("Bash", ["command": c], out, error: error, after: s) }
        func edit(_ f: String = "/x/a.swift", ok: Bool = true) { call("Edit", ["file_path": f, "old_string": "\(n)", "new_string": "\(n + 1)"], ok ? "Updated" : "String to replace not found in file.", error: !ok) }
        var turn: StuckTurn { var t = StuckTurn(); for l in lines { t.feedClaude(Data(l.utf8)) }; return t }
        var said: String? { turn.stuck?.text }
        init() { prompt("Fix the login") }
    }
    private func red(_ name: String, _ seconds: Double) -> String {
        "✘ Test \"\(name)\" failed after \(seconds) seconds with 1 issue.\n✘ Test run with 48 tests failed after \(seconds + 1) seconds with 1 issue."
    }

    // MARK: - Speaks

    @Test func theSameTestRedInEveryRun() {
        let s = Script()
        for i in 0 ..< 4 { s.sh("swift test", red("logs in", Double(i) + 0.5), error: true); s.edit() }
        #expect(s.said == nil)
        s.sh("swift test --filter Login", red("logs in", 9.25), error: true)
        #expect(s.said == "Same test failed 5 times")
        let id = s.turn.stuck?.id
        s.edit(); s.sh("swift test", red("logs in", 3), error: true)
        #expect(s.said == "Same test failed 6 times" && s.turn.stuck?.id == id)
        s.sh("swift test", "✔ Test run with 48 tests passed after 2 seconds.")
        #expect(s.said == nil)
    }

    @Test func theSameTestReadFromLogs() {
        let s = Script()
        for i in 0 ..< 5 {
            s.sh("cat /tmp/run.log", red("logs in", Double(i) + 0.5))
            // Looked at once more: the same run.
            s.sh("tail -5 /tmp/run.log", red("logs in", Double(i) + 0.5))
            #expect(s.said == (i < 4 ? nil : "Same test failed 5 times"))
            s.edit()
        }
    }

    @Test func theSameCommandWithTheSameError() {
        let s = Script()
        for i in 0 ..< 4 { s.sh("npm run build", "error TS2304 at line \(i): Cannot find name 'x'", error: true) }
        #expect(s.said == "Same command failed 4 times" && s.turn.stuck?.kind == .command)
        s.sh("npm run build", "built")
        #expect(s.said == nil)
    }

    @Test func theSameEditThatDoesNotFit() {
        let s = Script()
        for _ in 0 ..< 4 { s.edit(ok: false) }
        #expect(s.said == "Same edit failed 4 times")
        s.edit()
        #expect(s.said == nil)
    }

    @Test func theSameFewStepsOverAndOver() {
        let s = Script()
        for _ in 0 ..< 6 { s.sh("ls src", "a.swift"); s.call("Read", ["file_path": "/x/a.swift"], "let a = 1") }
        #expect(s.said == "Same few steps, 12 times over")
        s.sh("ls src", "a.swift")
        #expect(s.said == "Same few steps, 13 times over")
        s.sh("ls lib", "b.swift")
        #expect(s.said == nil)
    }

    @Test func aSubagentSaysThatItIsOne() {
        #expect(Stuck(kind: .loop, count: 12, id: "", inside: true).text == "A subagent: same few steps, 12 times over")
    }

    @Test func codexToo() {
        var t = StuckTurn()
        func feed(_ o: [String: Any]) { t.feedCodex(try! JSONSerialization.data(withJSONObject: o)) }
        feed(["type": "event_msg", "timestamp": "2026-12-20T10:00:00Z", "payload": ["type": "task_started"]])
        for i in 0 ..< 4 {
            #expect(t.stuck == nil)
            feed(["type": "response_item", "timestamp": "2026-12-20T10:0\(i + 1):00Z",
                  "payload": ["type": "function_call", "call_id": "c\(i)", "name": "exec_command", "arguments": #"{"cmd":"make all"}"#]])
            feed(["type": "response_item", "timestamp": "2026-12-20T10:0\(i + 1):09Z",
                  "payload": ["type": "function_call_output", "call_id": "c\(i)", "output": "Wall time: \(i).2 seconds\nProcess exited with code 2\nOutput:\nld: symbol not found"]])
        }
        #expect(t.stuck?.text == "Same command failed 4 times")
    }

    // MARK: - Stays silent

    @Test func aPollThatWaitsForCI() {
        let s = Script()
        for _ in 0 ..< 30 { s.sh("gh run view 12 --json status", "in_progress"); s.sh("sleep 60; gh run list", "pending", error: true) }
        #expect(s.said == nil)
    }
    @Test func aLoopThatWaitsInTheShell() {
        let s = Script()
        for _ in 0 ..< 20 { s.sh("until grep -q DONE /tmp/log; do sleep 5; done; tail -3 /tmp/log", "still building", error: true) }
        #expect(s.said == nil)
    }
    @Test func aLongBuildOrARunInTheBackground() {
        let s = Script()
        s.sh("xcodebuild build", "** BUILD SUCCEEDED **", after: 3 * 3_600)
        for _ in 0 ..< 14 { s.call("Bash", ["command": "swift test", "run_in_background": true], "Command running in background") }
        for _ in 0 ..< 14 { s.call("BashOutput", ["bash_id": "1"], "running") }
        #expect(s.said == nil)
    }
    @Test func aWatchThatIsSlowerThanALoop() {
        let s = Script()
        for _ in 0 ..< 20 { s.sh("ls build", "a.o", after: 120) }
        #expect(s.said == nil)
    }
    @Test func subagentsAtWork() {
        let s = Script()
        for _ in 0 ..< 20 { s.call("Agent", ["prompt": "look"], "working") }
        #expect(s.said == nil)
    }
    @Test func differentTestsRedOneAfterAnother() {
        let s = Script()
        for i in 0 ..< 9 { s.sh("swift test", red("test " + String(UnicodeScalar(UInt8(97 + i))), 1), error: true); s.edit() }
        #expect(s.said == nil)
    }
    @Test func aTestThatWasGreenInBetween() {
        let s = Script()
        for i in 0 ..< 8 {
            s.sh("swift test", i == 3 ? "✔ Test run with 48 tests passed after 2 seconds." : red("logs in", 1), error: i != 3)
            s.edit()
        }
        #expect(s.said == nil)
    }
    @Test func aPersonOrAHookThatSaysNo() {
        let s = Script()
        for _ in 0 ..< 9 { s.sh("make clean", "The user doesn't want to proceed with this tool use.", error: true) }
        for _ in 0 ..< 9 { s.sh("make deploy", "PreToolUse hook error: blocked", error: true) }
        #expect(s.said == nil)
    }
    @Test func theSamePictureTakenAgain() {
        let s = Script()
        for _ in 0 ..< 20 { s.call("Read", ["file_path": "/x/shot.png"], [["type": "image", "source": ["data": "x"]] as [String: Any]]) }
        #expect(s.said == nil)
    }
    @Test func aNewPromptBeginsAnew() {
        let s = Script()
        for _ in 0 ..< 4 { s.sh("npm run build", "error", error: true) }
        #expect(s.said != nil)
        s.prompt("Try it another way")
        #expect(s.said == nil)
        for _ in 0 ..< 3 { s.sh("npm run build", "error", error: true) }
        #expect(s.said == nil)
    }
    @Test func aFailureLongBehindIt() {
        let s = Script()
        for _ in 0 ..< 4 { s.sh("npm run build", "error", error: true) }
        for i in 0 ..< 13 { s.call("Read", ["file_path": "/x/\(i)"], "\(i)") }
        #expect(s.said == nil)
    }

    // MARK: - Far more than usual

    @Test func longAndDearOnlyWhenNothingWasDone() {
        let usual = StuckWatch.Usual(seconds: 20 * 60, dollars: 2)
        let s = Script()
        for i in 0 ..< 60 { s.call("Read", ["file_path": "/x/\(i)"], "\(i)", after: 70) }
        #expect(!s.turn.didSomething)
        #expect(StuckWatch.tooLong(s.turn, spent: 3, usual: usual)?.kind == .long)
        #expect(StuckWatch.tooLong(s.turn, spent: 14.4, usual: usual)?.text == "$14 on this, nothing changed")
        // Three times this person's usual, and that is much longer.
        #expect(StuckWatch.tooLong(s.turn, spent: 9, usual: .init(seconds: 45 * 60, dollars: 4)) == nil)
        // Too little is known to call anything usual.
        #expect(StuckWatch.tooLong(s.turn, spent: 99, usual: .init()) == nil)
        s.edit()
        #expect(StuckWatch.tooLong(s.turn, spent: 99, usual: usual) == nil)
    }
}

/// The reading: only what was appended, and only for a row that works.
@Suite struct StuckWatchTests {
    private let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agentbar-stuck-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    private func session(_ state: String = "tool", id: String = "s1") throws -> Session {
        let u = dir.appendingPathComponent(id + ".json")
        let o: [String: Any] = ["agent": "claude", "state": state, "started": true, "ts": 1_000, "project": "repo", "pid": 1, "sessionId": id, "cwd": "/x"]
        try JSONSerialization.data(withJSONObject: o).write(to: u)
        return try #require(Session(fileURL: u))
    }
    private func pair(_ i: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-12-20T10:00:0\#(i % 10)Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"t\#(i)","name":"Bash","input":{"command":"make"}}]}}"# + "\n"
            + #"{"type":"user","timestamp":"2026-12-20T10:00:0\#(i % 10)Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t\#(i)","is_error":true,"content":"no rule"}]}}"# + "\n"
    }
    private func add(_ s: String, to u: URL, _ time: Double) throws {
        if !FileManager.default.fileExists(atPath: u.path) {
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: u)
        }
        let h = try FileHandle(forWritingTo: u)
        try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: u.path)
    }

    @Test func readsWhatIsNewAndIsSilentWhenItWaitsOrIsDone() throws {
        let u = dir.appendingPathComponent("s1.jsonl"), w = StuckWatch(find: { _ in u }, history: { [] })
        w.inline = true
        let s = try session()
        try add(#"{"type":"user","timestamp":"2026-12-20T10:00:00Z","message":{"role":"user","content":"go"}}"# + "\n" + pair(1) + pair(2) + pair(3), to: u, 5_000)
        #expect(w.merge(into: [s], now: 5_001)[0].stuck == nil)
        // Half a line is left for the next look.
        let half = pair(4)
        try add(String(half.prefix(90)), to: u, 5_002)
        #expect(w.merge(into: [s], now: 5_003)[0].stuck == nil)
        try add(String(half.dropFirst(90)), to: u, 5_004)
        #expect(w.merge(into: [s], now: 5_005)[0].stuck?.text == "Same command failed 4 times")
        #expect(w.merge(into: [try session("permission")], now: 5_006)[0].stuck == nil)
        #expect(w.merge(into: [try session("done")], now: 5_006)[0].stuck == nil)
    }

    @Test func aSubagentsOwnFileIsReadWhileItWrites() throws {
        let u = dir.appendingPathComponent("s1.jsonl"), sub = dir.appendingPathComponent("s1/subagents/agent-1.jsonl")
        let w = StuckWatch(find: { _ in u }, history: { [] })
        w.inline = true
        try add("{}\n", to: u, 5_000)
        try add((1 ... 5).map { pair($0) }.joined(), to: sub, 5_000)
        #expect(w.merge(into: [try session()], now: 5_010)[0].stuck?.text == "A subagent: same command failed 5 times")
        // Silent for two minutes: over, whatever it was at.
        #expect(w.merge(into: [try session()], now: 5_300)[0].stuck == nil)
    }

    @Test func usualNeedsEnoughToBeUsual() {
        let few = [HistoryStore.Record(jsonLine: #"{"agent":"claude","sessionId":"a","project":"p","cwd":"/p","startedAt":1,"endedAt":9,"state":"done","costUsd":4}"#)!]
        #expect(StuckWatch.Usual.of(few) == .init())
    }
}

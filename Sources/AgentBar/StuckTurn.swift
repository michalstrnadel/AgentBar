import Foundation

/// What an agent is going round in, in facts: how often, and what of.
struct Stuck: Equatable {
    enum Kind: String {
        /// One test, named by its runner, red in every run.
        case test
        /// A command, an edit or another call that fails the same way every time.
        case command, edit, call
        /// The same few steps with the same results.
        case loop
        /// A turn far longer, or far dearer, than this person's usual, and nothing to show.
        case long, cost
    }
    var kind: Kind
    /// How many times; minutes for `long`, whole dollars for `cost`.
    var count: Int
    /// The same trouble keeps its id, so it is said once.
    var id: String
    /// One of its subagents, not the session itself.
    var inside = false

    /// For a row. The project is on the row already; what the command was stays in the terminal.
    var text: String {
        let who = inside ? "A subagent: " : ""
        switch kind {
        case .test: return who + (inside ? "same" : "Same") + " test failed \(count) times"
        case .command: return who + (inside ? "same" : "Same") + " command failed \(count) times"
        case .edit: return who + (inside ? "same" : "Same") + " edit failed \(count) times"
        case .call: return who + (inside ? "same" : "Same") + " step failed \(count) times"
        case .loop: return who + (inside ? "same" : "Same") + " few steps, \(count) times over"
        case .long: return "\(count) min on this, nothing changed"
        case .cost: return "$\(count) on this, nothing changed"
        }
    }
}

/// Whether the turn an agent is in goes round in circles, folded out of its transcript
/// line by line. Pure; the reading is `StuckWatch`'s.
///
/// A false alarm teaches people not to look, so each signal wants the same thing with the
/// same end several times over, and everything that may be waiting is left out: a sleep, a
/// poll, a build that runs in the background, subagents. Numbers were chosen on real
/// transcripts (docs/stuck-agents.md); rather miss one than cry wolf.
struct StuckTurn {
    static let testRuns = 5
    static let sameFailure = 4
    /// This many steps in a row, no more than so many different ones among them, all
    /// within so many seconds: slower than that it is a watch, not a loop.
    static let loopSteps = 12, loopKinds = 3
    static let loopWithin: TimeInterval = 600
    /// A failure not met again for this many steps is behind it. A test is run less often
    /// than a command is repeated: there is work between two runs.
    static let forgetCall = 12, forgetTest = 40
    /// Of a result, no more than its end is looked at.
    static let resultChars = 24_000

    private struct Call { var name: String; var key: UInt64; var path: String; var waits: Bool; var runsTests: Bool; var loops: Bool }
    private struct Run { var count: Int; var at: Int }
    private var pending: [String: Call] = [:]
    private var step = 0
    private var tests: [String: Run] = [:]
    private var lines = Set<UInt64>()
    private var failures: [UInt64: Run] = [:]
    private var kinds: [UInt64: (kind: Stuck.Kind, call: UInt64)] = [:]
    private var ring: [(id: UInt64, at: TimeInterval)] = []
    private var looped = 0
    /// When this turn began; 0 when its beginning was not read.
    private(set) var began: TimeInterval = 0
    /// Time in it, without the silences.
    private(set) var worked: TimeInterval = 0
    private var last: TimeInterval = 0
    /// Something was changed, handed on or waited for, or may have been.
    private(set) var didSomething = false
    private var turn = ""

    init() {}

    /// The strongest sign in the turn as it stands now.
    var stuck: Stuck? {
        func id(_ k: Stuck.Kind, _ what: String) -> String { "\(k.rawValue)|\(what)|\(turn)" }
        if let t = tests.filter({ $0.value.count >= Self.testRuns && step - $0.value.at <= Self.forgetTest })
            .max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) }) {
            return Stuck(kind: .test, count: t.value.count, id: id(.test, String(Self.hash(t.key), radix: 36)))
        }
        if let f = failures.filter({ $0.value.count >= Self.sameFailure && step - $0.value.at <= Self.forgetCall })
            .max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) }) {
            let k = kinds[f.key]?.kind ?? .call
            return Stuck(kind: k, count: f.value.count, id: id(k, String(f.key, radix: 36)))
        }
        if looped > 0 { return Stuck(kind: .loop, count: looped, id: id(.loop, "")) }
        return nil
    }

    // MARK: - What happened

    private mutating func began(at t: TimeInterval) {
        self = StuckTurn()
        began = t; last = t; turn = String(Int(t), radix: 36)
    }

    private mutating func clock(_ t: TimeInterval) {
        guard t > 0 else { return }
        if last > 0, t > last, t - last <= WorkSpans.maxGap { worked += t - last }
        last = max(last, t)
    }

    private mutating func called(_ id: String, _ c: Call, changes: Bool) {
        if pending.count > 200 { pending.removeAll() }
        pending[id] = c
        if changes || c.waits { didSomething = true }
    }

    /// `text` is nil when there is nothing to compare: a picture, or no words at all.
    private mutating func ended(_ id: String, failed: Bool, text raw: String?, at t: TimeInterval) {
        guard let c = pending.removeValue(forKey: id) else { return }
        step += 1
        let text = raw.map { LiveFeed.stripANSI(String($0.suffix(Self.resultChars))) }
        if c.waits { ring.removeAll(); looped = 0 }
        // Turned away by a person, a hook or the harness: that is no result of the step.
        if failed, let text, Self.turnedAway(text) { ring.removeAll(); looped = 0; return }

        // A run that names its red tests is counted by them, and not as a failed command too:
        // with a fix tried between the runs, that would speak sooner than the tests may.
        let named = c.name == "Bash" && text.map { ran(tests: $0, itself: c.runsTests, failed: failed) } == true

        if !c.waits {
            if failed, !(named && c.runsTests) {
                // An edit that does not fit is tried with other words each time: the file counts.
                let edit = !c.path.isEmpty
                let key = edit ? Self.hash(c.path) : c.key &* 31 &+ Self.hash(Self.withoutNumbers(text ?? ""))
                if edit || text != nil {
                    failures[key] = Run(count: (failures[key]?.count ?? 0) + 1, at: step)
                    kinds[key] = (edit ? .edit : c.name == "Bash" ? .command : .call, c.key)
                }
            } else if !failed {
                let gone = c.path.isEmpty ? kinds.filter { $0.value.call == c.key }.map(\.key) : [Self.hash(c.path)]
                for k in gone { failures[k] = nil; kinds[k] = nil }
            }
        }

        guard !c.waits else { return }
        guard c.loops, let text, !text.isEmpty else { ring.removeAll(); looped = 0; return }
        let same = c.key &* 31 &+ Self.hash(text)
        if looped > 0 {
            if ring.contains(where: { $0.id == same }) { looped += 1 } else { looped = 0; ring.removeAll() }
        }
        ring.append((same, t))
        if ring.count > Self.loopSteps { ring.removeFirst() }
        if looped == 0, ring.count == Self.loopSteps, Set(ring.map(\.id)).count <= Self.loopKinds,
           ring[ring.count - 1].at - ring[0].at <= Self.loopWithin { looped = Self.loopSteps }
    }

    /// What an output says about tests. Agents run them in the background as well and look
    /// into the log, often several times, so a run found in a log counts by its own line, the
    /// one with the time it took: the same line again is the same run.
    /// Says whether the output names a red test.
    private mutating func ran(tests text: String, itself: Bool, failed: Bool) -> Bool {
        let red = Self.failedTests(text)
        var now: [String: Run] = [:]
        for (name, line) in red {
            var r = tests[name] ?? Run(count: 0, at: step)
            let timed = line.contains { ("0"..."9").contains($0) }
            if itself || timed, !timed || lines.insert(Self.hash(line)).inserted { r.count += 1; r.at = step }
            if r.count > 0 { now[name] = r }
        }
        if itself {
            // Not among the red ones any more, it passed or was not run: either way it is not
            // the same test failing again and again.
            if !red.isEmpty { tests = now } else if !failed { tests.removeAll() }
        } else {
            tests.merge(now) { $1 }
            for name in tests.keys where red[name] == nil && Self.passed(name, text) { tests[name] = nil }
        }
        if lines.count > 2_000 { lines.removeAll() }
        return !red.isEmpty
    }

    /// News from outside: a background task that ended, another agent's word.
    private mutating func heard() { ring.removeAll(); looped = 0 }

    // MARK: - Claude Code

    private static let toolUse = Data("\"tool_use\"".utf8), toolResult = Data("\"tool_result\"".utf8)
    private static let user = Data("\"type\":\"user\"".utf8), assistant = Data("\"type\":\"assistant\"".utf8)
    /// Longer than this it carries pictures or a whole file. It is not read, and the steps
    /// around it no longer count as following each other.
    static let longestLine = 1_500_000

    /// One line of a transcript. `subagent`: its own file, whose every line is a side chain.
    mutating func feedClaude(_ line: Data, subagent: Bool = false) {
        guard line.count <= Self.longestLine else { heard(); return }
        guard line.range(of: Self.toolUse) != nil || line.range(of: Self.user) != nil || line.range(of: Self.assistant) != nil,
              let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let m = o["message"] as? [String: Any], let type = o["type"] as? String else { return }
        // Older versions kept a subagent's steps in the session's own file.
        if !subagent, o["isSidechain"] as? Bool == true { return }
        let at = (o["timestamp"] as? String).flatMap(WeightReader.parseISO)?.timeIntervalSince1970 ?? 0
        let blocks = m["content"] as? [[String: Any]] ?? []
        if type == "user" {
            let results = blocks.filter { $0["type"] as? String == "tool_result" }
            if results.isEmpty {
                if o["isMeta"] as? Bool != true, LiveFeed.isPrompt(m["content"]) { began(at: at) } else { heard() }
                return
            }
            clock(at)
            for b in results {
                guard let id = b["tool_use_id"] as? String else { continue }
                let (text, blind) = Self.words(b["content"])
                ended(id, failed: b["is_error"] as? Bool == true, text: blind ? nil : text, at: at)
            }
        } else if type == "assistant" {
            clock(at)
            for b in blocks where b["type"] as? String == "tool_use" {
                guard let id = b["id"] as? String, let name = b["name"] as? String else { continue }
                let input = b["input"] as? [String: Any] ?? [:]
                let (c, changes) = Self.call(name, input)
                called(id, c, changes: changes)
            }
        }
    }

    private static let waitingTools: Set<String> = [
        "Monitor", "TaskOutput", "BashOutput", "ScheduleWakeup", "TaskStop", "KillShell", "SendMessage", "Agent", "Task", "Workflow",
        "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "ToolSearch", "CronCreate", "SubagentHandback",
    ]
    private static let reading: Set<String> = ["Read", "Grep", "Glob", "WebFetch", "WebSearch", "LSP"]

    private static func call(_ name: String, _ input: [String: Any]) -> (Call, changes: Bool) {
        if name == "Bash" {
            let cmd = LiveFeed.withoutCd(input["command"] as? String ?? "")
            let back = input["run_in_background"] as? Bool == true
            return shell(cmd, background: back)
        }
        let edits = WorkSpans.editTools.contains(name)
        let path = edits ? (input["file_path"] as? String ?? input["notebook_path"] as? String ?? "") : ""
        let whole = (try? JSONSerialization.data(withJSONObject: input, options: .sortedKeys)) ?? Data()
        return (Call(name: name, key: hash(name) &* 31 &+ hash(whole), path: path, waits: waitingTools.contains(name),
                     runsTests: false, loops: name == "Read" || name == "Grep" || name == "Glob"),
                changes: !reading.contains(name))
    }

    private static func shell(_ cmd: String, background: Bool) -> (Call, changes: Bool) {
        let squeezed = cmd.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (Call(name: "Bash", key: hash("Bash") &* 31 &+ hash(squeezed), path: "", waits: background || waits(cmd),
                     runsTests: runsTests(cmd), loops: true), changes: !onlyReads(cmd))
    }

    /// A result's words, and whether it also holds something that is none.
    private static func words(_ content: Any?) -> (String, blind: Bool) {
        if let s = content as? String { return (s, s.isEmpty) }
        let blocks = content as? [[String: Any]] ?? []
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        return (text, text.isEmpty || blocks.contains { $0["type"] as? String != "text" })
    }

    // MARK: - Codex

    /// One line of a rollout.
    mutating func feedCodex(_ line: Data) {
        guard line.count <= Self.longestLine else { heard(); return }
        guard line.range(of: Data("_call".utf8)) != nil || line.range(of: Data("task_started".utf8)) != nil || line.range(of: Data("user_message".utf8)) != nil,
              let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let p = o["payload"] as? [String: Any], let kind = p["type"] as? String else { return }
        let at = (o["timestamp"] as? String).flatMap(WeightReader.parseISO)?.timeIntervalSince1970 ?? 0
        if o["type"] as? String == "event_msg" {
            if kind == "task_started" { began(at: at) } else if kind == "user_message" { heard() }
            return
        }
        guard let id = p["call_id"] as? String else { return }
        clock(at)
        switch kind {
        case "function_call":
            let name = p["name"] as? String ?? "", raw = p["arguments"] as? String ?? ""
            let args = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
            guard ["shell_command", "exec_command", "shell"].contains(name) else {
                // Waiting for a cell, writing to one, talking to its agents.
                called(id, Call(name: name, key: Self.hash(raw), path: "", waits: true, runsTests: false, loops: false), changes: true); return
            }
            let cmd = args["command"] as? String ?? args["cmd"] as? String ?? (args["command"] as? [String])?.last ?? ""
            let (c, changes) = Self.shell(LiveFeed.withoutCd(cmd), background: false)
            called(id, c, changes: changes)
        case "custom_tool_call":
            // A cell of JavaScript, or a patch: the whole of it is the step.
            let input = p["input"] as? String ?? ""
            let (c, _) = Self.shell(input, background: input.contains("write_stdin"))
            called(id, c, changes: true)
        case "function_call_output", "custom_tool_call_output":
            let (text, blind) = p["output"] is String ? (p["output"] as? String ?? "", false)
                : ((p["output"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n"),
                   (p["output"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "input_image" })
            // The header has the time it took in it, so only what follows is compared.
            let body = text.range(of: "Output:\n").map { String(text[$0.upperBound...]) } ?? text
            if text.hasPrefix("Script running") { pending[id]?.waits = true }
            ended(id, failed: Self.codexFailed(text), text: blind || body.isEmpty ? nil : body, at: at)
        default: break
        }
    }

    static func codexFailed(_ text: String) -> Bool {
        let head = text.prefix(400)
        if head.hasPrefix("Script failed") || head.hasPrefix("exec_command failed") { return true }
        for mark in ["Exit code: ", "exited with code "] {
            if let r = head.range(of: mark) { return head[r.upperBound...].first.map { $0 != "0" } ?? false }
        }
        return false
    }

    // MARK: - Reading a command

    /// Its parts, each beginning with the word that runs.
    static func parts(_ cmd: String) -> [Substring] {
        cmd.split(whereSeparator: { "|;&\n(){}".contains($0) }).compactMap { p in
            var words = p.split(whereSeparator: \.isWhitespace)
            while let w = words.first, w.contains("=") || ["nice", "time", "env", "exec", "command", "sudo", "nohup", "do", "then", "else", "if", "!"].contains(w) { words.removeFirst() }
            return words.first.map { p[$0.startIndex...] }
        }
    }
    private static func program(_ part: Substring) -> String {
        String(part.prefix { !$0.isWhitespace }.split(separator: "/").last ?? "")
    }

    private static let waiters: Set<String> = [
        "sleep", "wait", "watch", "until", "while", "for", "pgrep", "ps", "curl", "wget", "nc", "ping", "lsof", "jobs", "uptime", "date", "kubectl", "docker",
    ]
    /// A poll, a watcher or a pause: the same step again is the point of it.
    static func waits(_ cmd: String) -> Bool {
        parts(cmd).contains { p in
            let name = program(p)
            return waiters.contains(name) || name == "gh" || name == "tail" && p.contains(" -f")
                || p.contains("status") || p.contains("--watch") || p.contains("logs")
        }
    }

    private static let readers: Set<String> = [
        "ls", "cat", "grep", "rg", "find", "head", "tail", "wc", "echo", "printf", "pwd", "which", "file", "stat", "du", "df", "sort", "uniq", "cut", "tr", "jq", "less",
        "diff", "cmp", "basename", "dirname", "realpath", "tree", "nl", "true", "test", "[",
    ]
    /// Certain to have changed nothing. Whatever is not known may have.
    static func onlyReads(_ cmd: String) -> Bool {
        let quiet = cmd.replacingOccurrences(of: "2>&1", with: "").replacingOccurrences(of: "2>/dev/null", with: "").replacingOccurrences(of: ">/dev/null", with: "")
        guard !quiet.contains(">"), !quiet.contains("-exec"), !quiet.contains("-delete") else { return false }
        return parts(quiet).allSatisfy { p in
            let name = program(p)
            if name == "sed" { return !p.contains(" -i") }
            if name == "git" { return ["log", "diff", "show", "blame", "grep", "ls-files", "rev-parse"].contains { p.contains("git \($0)") } }
            return readers.contains(name)
        }
    }

    private static let runner = try! NSRegularExpression(pattern:
        #"^(\S*/)?((swift|xcodebuild|npm|pnpm|yarn|bun|npx|deno|cargo|go|make|gradle|gradlew|mvn|dotnet|mix|rake|bundle|python3?|uv|poetry|node|php|bash|sh|zsh|nice)\b.*\b(test|tests|pytest|vitest|jest|rspec|phpunit)\b|(pytest|vitest|jest|rspec|phpunit|ctest)\b|\S*tests?\S*\.sh\b)"#)
    /// It runs tests itself. Reading the log of a run is not one more run.
    static func runsTests(_ cmd: String) -> Bool {
        guard cmd.contains("test") || cmd.contains("jest") || cmd.contains("rspec") || cmd.contains("phpunit") else { return false }
        return parts(cmd).contains { p in
            let s = String(p.prefix(400))
            return runner.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
        }
    }

    private static let red: [NSRegularExpression] = [
        #"Test Case '-\[([^\]]+)\]' failed"#,                                  // XCTest
        #"✘ Test "?([^"\n(]+?)"?(?:\([^)\n]*\))? failed after"#,               // Swift Testing
        #"^FAILED (\S+::[^\n]+?)(?: - .*)?$"#,                                 // pytest
        #"^\s*[✕×✗] (.{3,120}?)(?: \(?\d+ ?ms\)?)?$"#,                         // Jest, Vitest, Mocha
        #"^\s*--- FAIL: (\S+)"#,                                               // Go
        #"^test (\S+) \.\.\. FAILED"#,                                         // Cargo
        #"^\s*not ok \d+ -? ?(.+)$"#,                                          // TAP, node --test
    ].map { try! NSRegularExpression(pattern: $0, options: .anchorsMatchLines) }

    /// The tests a runner says are red: by name, without times and counts, and the whole line.
    static func failedTests(_ text: String) -> [String: String] {
        guard ["ailed", "FAIL", "✕", "×", "✗", "not ok"].contains(where: text.contains) else { return [:] }
        let ns = text as NSString
        var out: [String: String] = [:]
        for r in red {
            for m in r.matches(in: text, range: NSRange(location: 0, length: ns.length)).suffix(60) {
                let n = withoutNumbers(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces))
                if !n.hasPrefix("run with"), !n.isEmpty { out[n] = ns.substring(with: ns.lineRange(for: m.range)) }
            }
        }
        return out
    }

    private static func passed(_ name: String, _ text: String) -> Bool {
        text.contains("passed") && withoutNumbers(text).split(separator: "\n").contains { $0.contains(name) && $0.contains("passed") }
    }

    // MARK: - Comparing

    private static let away = ["message for you came first", "doesn't want to", "does not want to", "ancelled", "nterrupted", "denied", "hook", "has not been read", "modified since", "AgentBar"]
    static func turnedAway(_ text: String) -> Bool { let t = text.suffix(1_200); return away.contains { t.contains($0) } }

    /// Times, line numbers and addresses differ between two runs that ended the same.
    static func withoutNumbers(_ s: String) -> String {
        var out = "", digits = false
        for c in s.unicodeScalars {
            if ("0"..."9").contains(c) { if !digits { out.append("#"); digits = true } } else { digits = false; out.unicodeScalars.append(c) }
        }
        return out
    }

    /// FNV-1a: the same in every launch, unlike `Hasher`.
    static func hash<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        bytes.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
    static func hash(_ s: String) -> UInt64 { hash(s.utf8) }
}

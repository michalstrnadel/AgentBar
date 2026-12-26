import Darwin
import Foundation

/// Reads what a session finished out of its own transcript: the artifacts it published and
/// the documents it wrote. A transcript may be hundreds of megabytes and only ever grows, so
/// it is read once and after that only what came since; a line is taken apart only when its
/// bytes say it is about one of these. One per session, on one queue.
///
/// Only what a tool **gave back** counts, and only a tool that publishes or writes. A link in
/// the agent's words, in a page it read or in a list it asked for says nothing about who made it.
final class WorkReader {
    struct Published: Equatable { var title: String; var ts: Double }

    private(set) var artifacts: [String: Published] = [:]
    /// Paths as the agent spelled them, made absolute, and when it was made.
    private(set) var made: [String: Double] = [:]
    /// What was published out of a file: that file is the artifact's, not one more document.
    private(set) var published: Set<String> = []

    private struct Call {
        enum What { case write(String), publish(title: String?, files: [String], ours: Bool), run }
        var what: What
        var ts: Double
        var cwd: String
        /// Where a command was, and the documents it names.
        var places: [String] = []
        var names: [String] = []
    }
    private var calls: [String: Call] = [:]
    private var offsets: [String: UInt64] = [:]
    private let home: String
    static let longestLine = 32 << 20

    init(home: String = NSHomeDirectory()) { self.home = home }

    /// The rest of this transcript. False when there was nothing new.
    @discardableResult
    func read(_ url: URL, codex: Bool, cwd: String) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return false }
        var from = offsets[url.path] ?? 0
        // Written anew: what it said before still happened.
        if UInt64(s.st_size) < from { from = 0 }
        guard UInt64(s.st_size) > from else { return false }
        offsets[url.path] = Self.lines(fd, from: from) { p, n in codex ? self.codex(p, n, cwd) : self.claude(p, n, cwd) }
        return true
    }

    /// Every whole line from there on, and where the next one will begin.
    private static func lines(_ fd: Int32, from: UInt64, _ line: (UnsafePointer<UInt8>, Int) -> Void) -> UInt64 {
        var room = 2 << 20, buf = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
        defer { buf.deallocate() }
        var kept = 0, base = from, skipping = false
        while true {
            if room - kept < 1 << 20 {
                let more = UnsafeMutablePointer<UInt8>.allocate(capacity: room * 2)
                memcpy(more, buf, kept); buf.deallocate(); buf = more; room *= 2
            }
            let got = pread(fd, buf + kept, 1 << 20, off_t(base) + off_t(kept))
            if got < 0, errno == EINTR { continue }
            // Without its end a line is still being written.
            guard got > 0 else { return base }
            let there = kept + got
            var start = 0, look = kept
            while look < there, let nl = memchr(buf + look, 10, there - look) {
                let end = UnsafeRawPointer(buf).distance(to: UnsafeRawPointer(nl))
                if skipping { skipping = false } else if end > start { autoreleasepool { line(buf + start, end - start) } }
                start = end + 1; look = start
            }
            kept = there - start
            if kept > longestLine || skipping { skipping = true; start = there; kept = 0 }
            if kept > 0, start > 0 { memmove(buf, buf + start, kept) }
            base += UInt64(start)
        }
    }

    private static func has(_ s: StaticString, _ p: UnsafePointer<UInt8>, _ n: Int) -> Bool { memmem(p, n, s.utf8Start, s.utf8CodeUnitCount) != nil }
    private static let finished: [StaticString] = [".pdf", ".PDF", ".doc", ".xls", ".ppt", ".numbers", ".pages", ".rtf", ".od"]
    /// The call this line answers; one line answers one.
    private static func answered(_ p: UnsafePointer<UInt8>, _ n: Int) -> String? {
        let mark: StaticString = "\"tool_use_id\":\""
        guard let at = memmem(p, n, mark.utf8Start, mark.utf8CodeUnitCount) else { return nil }
        let from = UnsafeRawPointer(p).distance(to: UnsafeRawPointer(at)) + mark.utf8CodeUnitCount
        guard let end = memchr(p + from, 34, min(200, n - from)) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: p + from, count: UnsafeRawPointer(p + from).distance(to: UnsafeRawPointer(end))), as: UTF8.self)
    }
    private static func object(_ p: UnsafePointer<UInt8>, _ n: Int) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: p), count: n, deallocator: .none))) as? [String: Any]
    }
    private static func object(_ s: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }
    private static func time(_ o: [String: Any]) -> Double? { (o["timestamp"] as? String).flatMap(WeightReader.parseISO)?.timeIntervalSince1970 }

    // MARK: - Claude Code

    /// The tools that publish, by the names Claude Code gives them.
    static let publishers: Set<String> = [
        "Artifact", "mcp__claude-artifacts__publish_files", "mcp__claude-artifacts__publish_version", "mcp__claude-artifacts__edit_version",
        "mcp__claude-artifacts__create_from_type", "mcp__claude_ai_Claude_Docs__batch", "mcp__claude_ai_Claude_Docs__create",
    ]

    private func claude(_ p: UnsafePointer<UInt8>, _ n: Int, _ cwd: String) {
        guard Self.has("\"tool_use", p, n) else { return }
        if Self.has("\"tool_use_id\":\"", p, n) {
            // Most results are of tools nobody waits for here, or of commands that name no document.
            guard let id = Self.answered(p, n), let c = calls[id] else { return }
            if case .run = c.what, c.names.isEmpty, !Self.finished.contains(where: { Self.has($0, p, n) }) { calls[id] = nil; return }
            guard let o = Self.object(p, n) else { return }
            for b in Self.blocks(o) where b["type"] as? String == "tool_result" {
                guard let id = b["tool_use_id"] as? String, let c = calls.removeValue(forKey: id) else { continue }
                guard b["is_error"] as? Bool != true, let ts = Self.time(o) else { continue }
                // One result to a line, so what the tool said beside it is about this one.
                came(c, Self.text(b["content"]), o["toolUseResult"] as? [String: Any], ts)
            }
            return
        }
        guard Self.has("\"name\":\"Write\"", p, n) || Self.has("\"name\":\"Bash\"", p, n) || Self.has("\"name\":\"Artifact\"", p, n) || Self.has("\"name\":\"mcp__claude", p, n),
              let o = Self.object(p, n), let ts = Self.time(o) else { return }
        let at = o["cwd"] as? String ?? cwd
        for b in Self.blocks(o) where b["type"] as? String == "tool_use" {
            guard let id = b["id"] as? String, let name = b["name"] as? String, let i = b["input"] as? [String: Any] else { continue }
            if name == "Write", let path = i["file_path"] as? String, WorkRules.kind(path) != nil {
                calls[id] = Call(what: .write(WorkRules.absolute(path, in: at, home: home)), ts: ts, cwd: at)
            } else if name == "Bash", let c = i["command"] as? String {
                calls[id] = run(c, ts, at)
            } else if Self.publishers.contains(name), let c = Self.publishing(name, i, home: home, cwd: at) {
                calls[id] = Call(what: c, ts: ts, cwd: at)
            }
        }
        // Calls without an answer are of a turn that was broken off.
        if calls.count > 400 { for (k, _) in calls.sorted(by: { $0.value.ts < $1.value.ts }).prefix(200) { calls[k] = nil } }
    }

    /// What a call would publish, or nil when it only opens, reads or lists.
    private static func publishing(_ name: String, _ i: [String: Any], home: String, cwd: String) -> Call.What? {
        var files: [String] = []
        switch name {
        case "Artifact":
            // Without an action it publishes the file it names.
            guard let f = i["file_path"] as? String, i["action"] == nil || i["action"] as? String == "publish" else { return nil }
            files = [f]
        case "mcp__claude-artifacts__publish_files": files = (i["files"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
        case "mcp__claude_ai_Claude_Docs__batch", "mcp__claude_ai_Claude_Docs__create":
            let c = i["container"] as? [String: Any], new = c?["create"] as? [String: Any]
            // Anything else touches a doc that may be somebody else's: it counts once this session made it.
            return .publish(title: new?["name"] as? String, files: [], ours: new == nil)
        default: break
        }
        return .publish(title: i["title"] as? String, files: files.map { WorkRules.absolute($0, in: cwd, home: home) }, ours: false)
    }

    private static func blocks(_ o: [String: Any]) -> [[String: Any]] { (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] }
    private static func text(_ v: Any?) -> String { (v as? String) ?? (v as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n") }

    private func came(_ c: Call, _ text: String, _ told: [String: Any]?, _ ts: Double) {
        switch c.what {
        case .write(let path):
            // Its first writing. One that was there before is a file the agent changed.
            let new = (told?["type"] as? String).map { $0 == "create" } ?? text.hasPrefix("File created successfully")
            if new || made[path] != nil { made[path] = ts }
        case .publish(let title, let files, let ours):
            guard let (url, name) = Self.link(text, told) else { return }
            if ours, artifacts[url] == nil { return }
            published.formUnion(files)
            let was = artifacts[url]?.title
            let title = [title, name, was].compactMap { $0.map { PhoneSnapshot.plain($0).trimmingCharacters(in: .whitespaces) } }.first { !$0.isEmpty } ?? ""
            artifacts[url] = Published(title: String(title.prefix(200)), ts: ts)
        case .run: ran(c, text, ts)
        }
    }

    /// Where it was published, as the tool says: its own field, its JSON, or the end of its
    /// sentence. Never a link that merely stands somewhere in the text.
    static func link(_ text: String, _ told: [String: Any]?) -> (url: String, title: String?)? {
        func good(_ s: Any?) -> String? { (s as? String).flatMap { LinkWorks.artifact($0) == nil ? nil : $0 } }
        if let told, told["opened"] == nil, told["version"] != nil, let u = good(told["url"]) { return (u, told["title"] as? String) }
        if text.hasPrefix("{"), let o = leading(text) {
            let frame = o["frame"] as? [String: Any]
            if let u = good(o["url"]) ?? good(frame?["artifactUrl"]) ?? good(frame?["url"]) { return (u, o["title"] as? String) }
            return nil
        }
        // "Published /a/path.html at https://… (seq 1, …": a path may hold anything, so the last one.
        guard text.hasPrefix("Published "), let line = text.split(separator: "\n", maxSplits: 1).first, let at = line.range(of: " at https://", options: .backwards) else { return nil }
        let u = String(line[line.index(at.lowerBound, offsetBy: 4)...].prefix { !$0.isWhitespace && $0 != "," })
        return good(u).map { ($0, nil) }
    }

    /// The JSON a result begins with; a note to the agent may follow it.
    private static func leading(_ s: String) -> [String: Any]? {
        var deep = 0, quoted = false, escaped = false, n = 0
        for b in s.utf8 {
            n += 1
            if escaped { escaped = false; continue }
            if quoted { if b == 92 { escaped = true } else if b == 34 { quoted = false }; continue }
            if b == 34 { quoted = true } else if b == 123 { deep += 1 } else if b == 125 { deep -= 1; if deep == 0 { break } }
        }
        return object(String(decoding: s.utf8.prefix(n), as: UTF8.self))
    }

    // MARK: - Commands

    private func run(_ command: String, _ ts: Double, _ cwd: String) -> Call {
        // A file typed out in a command names whatever it likes; its beginning says where it goes.
        let c = String(command.prefix(20_000))
        return Call(what: .run, ts: ts, cwd: cwd, places: WorkRules.places(c, cwd: cwd, home: home), names: WorkRules.names(in: c, printed: false))
    }

    /// A command says neither what it wrote nor whether. The disk does: a document it names
    /// came to be, or was last written, while it ran.
    private func ran(_ c: Call, _ printed: String, _ ts: Double) {
        let names = c.names + WorkRules.names(in: String(printed.suffix(20_000)), printed: true)
        for name in names {
            for place in c.places {
                let path = WorkRules.absolute(name, in: place, home: home)
                var s = stat()
                guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { continue }
                func within(_ t: timespec) -> Bool { let t = Double(t.tv_sec) + Double(t.tv_nsec) / 1e9; return t >= c.ts - 1 && t <= ts + 1 }
                let finished = WorkRules.kind(path).map(WorkRules.isFinished) == true
                if within(s.st_birthtimespec) || finished && within(s.st_mtimespec) || made[path] != nil { made[path] = ts }
                break
            }
        }
    }

    // MARK: - Codex

    private func codex(_ p: UnsafePointer<UInt8>, _ n: Int, _ cwd: String) {
        guard Self.has("\"type\":\"response_item\"", p, n), Self.has("_call", p, min(n, 4_096)),
              let o = Self.object(p, n), let ts = Self.time(o), let b = o["payload"] as? [String: Any], let id = b["call_id"] as? String else { return }
        switch b["type"] as? String {
        case "custom_tool_call":
            let input = b["input"] as? String ?? "", name = b["name"] as? String
            if name == "apply_patch" || input.contains("tools.apply_patch(") {
                for f in Self.added(input) where WorkRules.kind(f) != nil { made[WorkRules.absolute(f, in: cwd, home: home)] = ts }
            }
            // A cell of JavaScript: the commands are strings in it.
            if name == "exec" { calls[id] = run(input.replacingOccurrences(of: #"\""#, with: "\"").replacingOccurrences(of: #"\n"#, with: "\n"), ts, cwd) }
        case "function_call":
            guard let a = (b["arguments"] as? String).flatMap(Self.object) else { return }
            let c = a["command"] as? String ?? a["cmd"] as? String ?? (a["command"] as? [String])?.last
            if let c { calls[id] = run(c, ts, a["workdir"] as? String ?? cwd) }
        case "function_call_output", "custom_tool_call_output":
            if let c = calls.removeValue(forKey: id) { ran(c, Self.text(b["output"]), ts) }
        default: break
        }
    }

    private static let adds = try! NSRegularExpression(pattern: #"\*\*\* Add File: ([^\n\\"]+)"#)
    private static func added(_ patch: String) -> [String] {
        let t = patch as NSString
        return adds.matches(in: patch, range: NSRange(location: 0, length: t.length)).map { t.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces) }
    }
}

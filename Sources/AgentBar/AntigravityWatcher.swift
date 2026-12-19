import Cocoa

/// Liveness for Google Antigravity beyond its sparse hooks: the desktop engine
/// (2.3.x) fires only PostToolUse, and the `agy` CLI (2.x) loads hooks.json but
/// never runs the handlers at all — so chat-only turns, and CLI sessions
/// entirely, emit no hook events. The per-conversation turn transcript under
/// brain/<id>/ is appended to only while the agent actually generates — a fresh
/// mtime is the "working" signal. (The conversation .db files are NOT usable for
/// this: the app also touches them during background housekeeping, which kept
/// sessions "working" forever.) The watcher upserts state files on the same
/// ~/.agentbar/state.d protocol the hooks use (hooks stay authoritative: a newer
/// hook write wins), and SessionStore's decay turns quiet sessions to done.
final class AntigravityWatcher {
    /// One Antigravity install root. Each product keeps its own brain/ tree under
    /// ~/.gemini and they run side by side, so all of them have to be scanned.
    private struct Root {
        let brain: URL
        /// "antigravity-app" -> row clicks focus the app; "cli" -> the terminal.
        let entrypoint: String
        /// CLI only: JSONL of user prompts, the one place a conversation id is
        /// tied to its workspace path.
        let history: URL?
    }

    private static let gemini = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini", isDirectory: true)

    private static func root(_ dir: String, entrypoint: String, history: Bool = false) -> Root {
        let base = gemini.appendingPathComponent(dir, isDirectory: true)
        return Root(brain: base.appendingPathComponent("brain", isDirectory: true),
                    entrypoint: entrypoint,
                    history: history ? base.appendingPathComponent("history.jsonl") : nil)
    }

    private static let roots = [
        root("antigravity", entrypoint: "antigravity-app"),
        root("antigravity-cli", entrypoint: "cli", history: true),
    ]

    private var timer: Timer?
    /// conversation id -> workspace path, rebuilt when history.jsonl changes.
    private var workspaces: [String: String] = [:]
    private var historyStamp: Date?
    /// conversation id -> hosting `agy` process, resolved once per session.
    private var hosts: [String: (pid: Int32, term: String)] = [:]
    private var resolving: Set<String> = []
    /// The desktop app's pid, refreshed each tick — the liveness handle for
    /// `antigravity-app` sessions (the protocol asks watchers to stamp a pid
    /// that dies with the session, the way CoworkWatcher stamps Claude's).
    private var appPid: Int32?
    /// Conversations last published as waiting on the human. Past the window this
    /// watcher stops reading a transcript, so a prompt abandoned there would say
    /// "approve?" for the rest of the day; these get one `done` on the way out.
    private var waiting: Set<String> = []
    /// Conversations whose finished turn is being kept open by background work.
    private var heldByBackground: Set<String> = []

    func start() {
        let fm = FileManager.default
        guard Self.roots.contains(where: { fm.fileExists(atPath: $0.brain.path) }) else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.scan()
        }
    }

    private func scan() {
        let fm = FileManager.default
        let now = Date().timeIntervalSince1970
        // Matched by the same name `AgentActions.open` targets (`Agents.swift`,
        // `open -a "Antigravity"`). Nil when the app isn't running — rows then
        // keep falling back to the 24h ts prune, same as before pids existed.
        appPid = NSWorkspace.shared.runningApplications
            .first { $0.localizedName == "Antigravity" }?.processIdentifier
        for r in Self.roots {
            loadHistory(r)
            let dirs = (try? fm.contentsOfDirectory(at: r.brain, includingPropertiesForKeys: nil)) ?? []
            for dir in dirs {
                let transcript = dir.appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
                guard let mtime = (try? fm.attributesOfItem(atPath: transcript.path))?[.modificationDate]
                        as? Date else { continue }
                let ts = mtime.timeIntervalSince1970
                let age = now - ts
                let id = dir.lastPathComponent
                if age >= 900 {
                    heldByBackground.remove(id)
                    if waiting.remove(id) != nil { upsert(id: id, root: r, ts: ts, state: "done") }
                    continue
                }
                let entries = Self.recentEntries(transcript)
                let last = entries.last
                let hasBackground = !Self.activeBackgroundTasks(in: entries).isEmpty
                if hasBackground { heldByBackground.insert(id) }
                if age < 6 {
                    // Live turn. A final MODEL …_RESPONSE without tool_calls means the
                    // agent has answered — flip to done immediately, unless a background
                    // task launched in this conversation is still running.
                    let finished = !hasBackground && Self.isFinalResponse(last)
                    if finished { heldByBackground.remove(id) }
                    upsert(id: id, root: r, ts: ts, state: finished ? "done" : "thinking")
                    waiting.remove(id)
                } else if let tool = Self.pendingToolCall(last) {
                    // Quiet with an unexecuted tool request as the last entry: the agent
                    // is sitting on its own approval prompt (auto-allowed tools append
                    // their result within moments).
                    // ask_permission is the prompt itself, not a tool worth naming
                    upsert(id: id, root: r, ts: ts, state: "permission",
                           label: tool == "ask_permission" ? "" : tool)
                    waiting.insert(id)
                } else if hasBackground {
                    // Waiting on a background command or subagent: keep the session
                    // working so SessionStore's 90s decay doesn't fire a premature done.
                    upsert(id: id, root: r, ts: now, state: "thinking", minRefreshInterval: 25)
                    waiting.remove(id)
                } else if heldByBackground.contains(id), Self.isFinalResponse(last) {
                    // The background work holding a finished turn open ended without a
                    // transcript write (a timer past due): finish it now rather than let
                    // the decay swallow the completion.
                    heldByBackground.remove(id)
                    upsert(id: id, root: r, ts: now, state: "done", onlyFromWorking: true)
                    waiting.remove(id)
                }
            }
        }
    }

    /// The CLI appends one line per user prompt, carrying `conversationId` and
    /// `workspace` — the only cheap source for a CLI session's project name.
    private func loadHistory(_ r: Root) {
        guard let history = r.history,
              let stamp = (try? FileManager.default.attributesOfItem(atPath: history.path))?[.modificationDate]
                as? Date, stamp != historyStamp
        else { return }
        historyStamp = stamp
        guard let text = try? String(contentsOf: history, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let id = o["conversationId"] as? String, let ws = o["workspace"] as? String
            else { continue }
            workspaces[id] = ws
        }
    }

    /// The `agy` process serving a conversation holds files under its brain/<id>
    /// open, and its environment names the hosting terminal. Resolved off the main
    /// thread once per session; the answer lands on a later tick.
    private func host(for id: String) -> (pid: Int32, term: String)? {
        if let h = hosts[id] { return h }
        guard !resolving.contains(id) else { return nil }
        resolving.insert(id)
        // Weak on the OUTER closure, which is the one that outlives the call: an
        // inner `[weak self]` under a closure that already captured self strongly
        // is a promise the outer capture has already broken, and the compiler says
        // so. A watcher that went away while lsof ran wants the update dropped.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = Self.findHost(conversation: id)
            DispatchQueue.main.async {
                self?.resolving.remove(id)
                if let found { self?.hosts[id] = found }
            }
        }
        return nil
    }

    private static func findHost(conversation id: String) -> (pid: Int32, term: String)? {
        // lsof -F prints one field per line: "p<pid>" opens a process block, "n<path>"
        // is a name inside it.
        guard let out = run("/usr/sbin/lsof", ["-c", "agy", "-Fpn"]) else { return nil }
        var pid: Int32 = 0
        for line in out.split(separator: "\n") {
            switch line.first {
            case "p": pid = Int32(line.dropFirst()) ?? 0
            case "n" where pid > 0 && line.contains("/brain/" + id + "/"):
                let env = run("/bin/ps", ["-Eww", "-p", String(pid)]) ?? ""
                let term = env.split(whereSeparator: { $0 == " " || $0 == "\n" })
                    .first { $0.hasPrefix("TERM_PROGRAM=") }
                    .map { String($0.dropFirst("TERM_PROGRAM=".count)) } ?? ""
                return (pid, term)
            default: break
            }
        }
        return nil
    }

    /// With a deadline: `lsof` is known to hang on a stale network mount, and this
    /// runs on a shared utility queue.
    private static func run(_ path: String, _ args: [String]) -> String? {
        WorkDiff.run(path, args, in: "/", timeout: 5, anyExit: true)
    }

    private static let transcriptTailBytes: UInt64 = 131_072

    static func recentEntries(_ url: URL) -> [[String: Any]] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let offset = size - min(size, transcriptTailBytes)
        try? fh.seek(toOffset: offset)
        guard let data = try? fh.readToEnd(), !data.isEmpty else { return [] }
        // Lossy UTF-8 decoding survives seeking into the middle of a multi-byte character;
        // the truncated leading line is dropped immediately below.
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if offset > 0, !lines.isEmpty {
            // Seeking mid-file usually starts inside an earlier JSON line; drop it.
            lines.removeFirst()
        }
        return lines.compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any]
        }
    }

    static func startedBackgroundTaskID(in content: String) -> String? {
        guard let range = content.range(of: "with task id:", options: .caseInsensitive) else {
            return nil
        }
        let tail = content[range.upperBound...].drop(while: { $0 == " " || $0 == "\t" })
        let token = tail.prefix(while: {
            !$0.isWhitespace && $0 != "\"" && $0 != "'" && $0 != ","
        })
        return token.isEmpty ? nil : String(token)
    }

    private static func endedTaskIDs(in entry: [String: Any], active: Set<String>) -> Set<String> {
        guard !active.isEmpty, let content = entry["content"] as? String else { return [] }
        var ended: Set<String> = []
        let type = entry["type"] as? String
        let source = entry["source"] as? String
        if type == "SYSTEM_MESSAGE" || source == "SYSTEM" {
            for tid in active {
                let e = NSRegularExpression.escapedPattern(for: tid)
                let pattern = "Task id\\s+\"\(e)\"\\s+(finished|was canceled|was cancelled|was killed|terminated|failed|exited)\\s+with result:"
                if content.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                    ended.insert(tid)
                }
            }
            return ended
        }
        let stripped = content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let t = line.trimmingCharacters(in: .whitespaces).lowercased()
                return !t.hasPrefix("created at:") && !t.hasPrefix("completed at:")
            }
            .joined(separator: "\n")
        if let taskRange = stripped.range(of: "(?im)^Task:\\s*(\\S+)\\s*$", options: .regularExpression),
           let statusRange = stripped.range(of: "(?im)^Status:\\s*([A-Z]+)\\b", options: .regularExpression) {
            let tid = String(stripped[taskRange])
                .replacingOccurrences(of: "(?im)^Task:\\s*", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let status = String(stripped[statusRange])
                .replacingOccurrences(of: "(?im)^Status:\\s*", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            if status == "RUNNING" { return [] }
            let terminal: Set<String> = ["DONE", "KILLED", "FAILED", "CANCELLED", "CANCELED", "EXITED", "TERMINATED"]
            if active.contains(tid), terminal.contains(status) {
                return [tid]
            }
        }
        for tid in active {
            let e = NSRegularExpression.escapedPattern(for: tid)
            let pattern = "Killed background task\\s+\(e)(?:[.\\s]|$)"
                + "|Task\\s+\"\(e)\"\\s+(cancelled|canceled|killed)\\b"
                + "|Wait cancelled \\(task\\s+\(e)\\s+has already finished"
                + "|cannot kill task\\s+\"\(e)\""
            if stripped.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                ended.insert(tid)
            }
        }
        return ended
    }

    static func taskDescription(in content: String) -> String? {
        guard let range = content.range(of: "(?m)^Task Description:[ \\t]*.*$", options: .regularExpression)
        else { return nil }
        return String(content[range].dropFirst("Task Description:".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `Timer: 3m, Prompt: …` -> 180. Nil for anything that is not a timer.
    static func timerDuration(from description: String) -> TimeInterval? {
        guard let range = description.range(of: "^Timer:\\s*(\\d+(\\.\\d+)?[hms]\\s*)+", options: .regularExpression)
        else { return nil }
        let spec = description[range].dropFirst("Timer:".count)
        let units: [Character: TimeInterval] = ["h": 3600, "m": 60, "s": 1]
        var total: TimeInterval = 0
        var number = ""
        for ch in spec where !ch.isWhitespace {
            if let unit = units[ch] {
                total += (TimeInterval(number) ?? 0) * unit
                number = ""
            } else {
                number.append(ch)
            }
        }
        return total
    }

    private static func isDaemon(_ description: String?, among commands: [String]) -> Bool {
        guard let description, !description.isEmpty else { return false }
        return commands.contains { command in
            let firstLine = command.split(separator: "\n", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return command.hasPrefix(description) || (!firstLine.isEmpty && description.hasPrefix(firstLine))
        }
    }

    /// Both shapes, like the hook's `Date.parse`: a timestamp with fractional seconds
    /// would otherwise lose its deadline and hold the turn open for 15 minutes.
    private static let isoPlain = ISO8601DateFormatter()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func createdAt(_ entry: [String: Any]) -> Date? {
        guard let s = entry["created_at"] as? String else { return nil }
        return isoPlain.date(from: s) ?? isoFractional.date(from: s)
    }

    /// A timer that fires wakes the agent with a message whose sender is the task id
    /// and whose content is the timer's prompt — no `finished with result:` line.
    private static func firedTimers(in entry: [String: Any], timers: Set<String>) -> Set<String> {
        guard !timers.isEmpty, entry["type"] as? String == "SYSTEM_MESSAGE" || entry["source"] as? String == "SYSTEM",
              let content = entry["content"] as? String else { return [] }
        return timers.filter { tid in
            let pattern = "sender=\(NSRegularExpression.escapedPattern(for: tid))(\\s|$)"
            return content.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// Grace past a timer's due time before it is presumed gone: a timer with a
    /// TimerCondition can be cancelled without leaving any trace in the transcript.
    private static let timerGrace: TimeInterval = 60

    /// Background tasks started in the transcript tail that have not yet emitted a
    /// completion/cancellation message. Antigravity's transcript is append-only, so
    /// a task's original `status: "RUNNING"` line is never updated in place; completion
    /// arrives later as a SYSTEM_MESSAGE (or manage_task result) naming the same task id.
    /// Daemons are left out: the agent will not be woken by them, so the turn is over.
    static func activeBackgroundTasks(in entries: [[String: Any]], now: Date = Date()) -> Set<String> {
        var active: Set<String> = []
        var timers: Set<String> = []
        var timerDeadlines: [String: Date] = [:]
        var daemonCommands: [String] = []
        for entry in entries {
            if let calls = entry["tool_calls"] as? [[String: Any]] {
                daemonCommands = calls.compactMap { call in
                    guard let args = call["args"] as? [String: Any],
                          args["IsDaemon"] as? Bool == true else { return nil }
                    return args["CommandLine"] as? String
                }
            }
            guard let content = entry["content"] as? String else { continue }
            if entry["status"] as? String == "RUNNING",
               let id = startedBackgroundTaskID(in: content) {
                let description = taskDescription(in: content)
                if isDaemon(description, among: daemonCommands) { continue }
                active.insert(id)
                if let duration = description.flatMap(timerDuration(from:)) {
                    timers.insert(id)
                    if let start = createdAt(entry) {
                        timerDeadlines[id] = start.addingTimeInterval(duration + timerGrace)
                    }
                }
                continue
            }
            active.subtract(endedTaskIDs(in: entry, active: active))
            active.subtract(firedTimers(in: entry, timers: timers.intersection(active)))
        }
        return active.filter { timerDeadlines[$0].map { $0 > now } ?? true }
    }

    static func isFinalResponse(_ o: [String: Any]?) -> Bool {
        guard let o else { return false }
        return o["source"] as? String == "MODEL"
            && o["status"] as? String == "DONE"
            && (o["type"] as? String ?? "").hasSuffix("RESPONSE")
            && o["tool_calls"] == nil
    }

    static func pendingToolCall(_ o: [String: Any]?) -> String? {
        guard let o, o["source"] as? String == "MODEL",
              let calls = o["tool_calls"] as? [[String: Any]], let first = calls.first
        else { return nil }
        return first["name"] as? String ?? "tool"
    }

    private func upsert(id: String, root r: Root, ts: TimeInterval, state: String,
                        label: String? = nil, minRefreshInterval: TimeInterval = 0,
                        onlyFromWorking: Bool = false) {
        let safe = String(id.filter { $0.isLetter || $0.isNumber || "-_.".contains($0) }.prefix(64))
        guard !safe.isEmpty else { return }
        let url = SessionStore.stateDir.appendingPathComponent(safe + ".json")
        var o = ((try? Data(contentsOf: url))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
        guard (o["agent"] as? String ?? "antigravity") == "antigravity" else { return }
        // A hook write with a newer ts is authoritative; a same-ts state change
        // (thinking → permission after the quiet threshold) must still land.
        let prevTs = o["ts"] as? Double ?? 0
        let prevState = o["state"] as? String
        if minRefreshInterval > 0, state == prevState, ts - prevTs < minRefreshInterval { return }
        if onlyFromWorking, prevState != "thinking", prevState != "tool" { return }
        guard ts > prevTs || (ts >= prevTs && state != prevState) else { return }
        o["agent"] = "antigravity"
        o["state"] = state
        o["started"] = true
        if let label { o["label"] = label }
        // Set once; elapsed in the frontends depends on it never moving.
        if o["started_at"] == nil { o["started_at"] = Int(ts) }
        o["ts"] = Int(ts)
        o["sessionId"] = safe
        o["entrypoint"] = r.entrypoint
        if r.entrypoint == "cli" {
            if let cwd = workspaces[id] {
                o["cwd"] = cwd
                o["project"] = URL(fileURLWithPath: cwd).lastPathComponent
            }
            // Terminal identity and pid come from the live `agy` process. Without them
            // the row still shows; it just falls back to the preferred terminal and to
            // the 24h staleness prune instead of dying with the process.
            if let h = host(for: id) {
                o["term_program"] = h.term
                o["pid"] = Int(h.pid)
            }
        } else {
            // Desktop sessions belong to the app — row clicks must focus it, not a
            // terminal (an early bridge version misdetected "cli" here).
            o["term_program"] = ""
            // Liveness: without a pid the row only dies via the 24h ts prune, long
            // after the app quit. Fill the gap only — a hook write's pid (the app's
            // language server, equally mortal) stays authoritative.
            if o["pid"] == nil, let appPid { o["pid"] = Int(appPid) }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: o) else { return }
        try? FileManager.default.createDirectory(at: SessionStore.stateDir,
                                                 withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

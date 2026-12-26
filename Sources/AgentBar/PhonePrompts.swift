import Foundation

/// Hands a prompt typed on the paired iPhone to a Claude Code session, through the mod
/// running inside it (`prompts.d/`, `Scripts/mods/claude`). Never through a terminal:
/// a keystroke needs the right tab in front and an unlocked screen, and aimed wrong it
/// is a command in somebody's shell. The mod is in the session, so the text can reach
/// that session's prompt and nothing else.
enum PhonePrompts {
    static let limit = 4_000
    /// One at a time per session: they share a file.
    private(set) static var sending: Set<String> = []
    static func url(_ session: String) -> URL { AgentBarHome.url("prompts.d", isDirectory: true).appendingPathComponent(session + ".json") }

    /// Why a prompt cannot go to this session, nil when it can.
    static func block(for s: Session) -> String? {
        guard s.entrypoint != "cloud" else { return "This one runs in the cloud" }
        guard PhoneHub.Prefs.prompts else { return "Turn on prompts on the Mac: Settings ▸ iPhone App" }
        if Desks.shared.desk(of: s) != nil { return DeskHub.block(for: s) }
        guard s.agentID == "claude" else { return "Start it in the background to type to it from here" }
        guard s.takesPrompts else {
            return "Needs AgentBar's Claude Code mod in this session"
        }
        return nil
    }

    static func sidecar(_ session: String) -> [String: Any]? {
        guard safe(session), let d = try? Data(contentsOf: AgentBarHome.url("mods.d", isDirectory: true)
            .appendingPathComponent(session + ".json")) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }

    private static func row(_ session: String) -> [String: Any]? {
        (try? Data(contentsOf: AgentBarHome.url("state.d", isDirectory: true).appendingPathComponent(session + ".json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// The text as it may be sent, or nil: whole, readable, and not a line Claude
    /// Code's composer would run as a shell or slash command. The mod checks again.
    static func clean(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= limit, !isShell(t), t.unicodeScalars.first != "/",
              t.unicodeScalars.allSatisfy({ $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return t
    }

    /// A line an agent's composer runs in a shell, asking nobody. Looked at scalar by
    /// scalar: a mark behind the ! makes another character of it and changes nothing.
    static func isShell(_ s: String) -> Bool { s.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) } == "!" }

    /// A session id is a file name here.
    static func safe(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }
            && !id.hasPrefix(".")
    }

    /// Writes the prompt and waits for the mod to say it took it; then, or when nobody
    /// did in time, the file goes. `done` on the main queue.
    static func send(_ text: String, to session: String, id: String, done: @escaping (Bool) -> Void) {
        if DeskHub.prompt(text, session: session, done: done) { return }
        hand(["text": text], to: session, id: id, done: done)
    }

    /// One request for the mod in that session, a prompt or a control (`AgentControls`):
    /// the same file, the same receipt. OpenCode's plugin takes controls only, and gives
    /// its receipt in the session's row.
    static func hand(_ what: [String: Any], to session: String, id: String, done: @escaping (Bool) -> Void) {
        guard safe(session), !sending.contains(session) else { done(false); return }
        let target = url(session), fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let body = what.merging(["id": id, "session": session, "ts": Int(Date().timeIntervalSince1970)]) { $1 }
        let tmp = target.appendingPathExtension("tmp")
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, target.path) == 0 else { done(false); return }
        sending.insert(session)
        let deadline = Date().addingTimeInterval(20)
        Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { t in
            let taken = sidecar(session)?["prompt_ack"] as? String == id || row(session)?["control_ack"] as? String == id
            guard taken || Date() > deadline else { return }
            t.invalidate()
            sending.remove(session)
            try? fm.removeItem(at: target)
            done(taken)
        }
    }
}

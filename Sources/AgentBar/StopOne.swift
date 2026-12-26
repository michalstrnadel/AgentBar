import Cocoa

/// Stop just this one: a brake for a single session, where `PauseSwitch` is the one for all.
/// The truth is a file, `stops.d/<session>.json` (docs/protocol.md, "stops.d"). That
/// session's hook reads it, refuses its next command and ends its turn, and takes the file
/// away when the person writes to it again. Nothing else lifts it: no button, no link, no
/// timer, and never this app by itself.
///
/// Offered only where it was seen to work: the session's row has to say that its hook knows
/// the file (`stops`). At a desk, Claude and Gemini are interrupted with one Escape too, so
/// there it is at once; anywhere else the command that already runs is left to finish.
enum StopOne {
    static let didChange = Notification.Name("StopOne.didChange")
    static let folder = AgentBarHome.url("stops.d", isDirectory: true)
    /// The label its hook writes, which a frontend shows as the state's name.
    static let stopped = "Stopped"
    static let stopping = "Stopping…"
    /// One Escape ends their turn; Copilot wants two, and Codex's was not to be tried.
    private static let escapes: Set<String> = ["claude", "gemini"]
    /// How long a hook gets to say that the turn ended, before an interrupted one is taken
    /// to be over: Claude Code says nothing after an Escape.
    static let settle: TimeInterval = 3

    struct Mark: Equatable {
        var since: TimeInterval
        /// It was interrupted at its desk as well.
        var now = false
    }

    // MARK: - Offering it

    /// When a stop would take effect, in a person's words; nil where none is offered.
    static func offer(_ s: Session, desks: Desks = .shared, paused: Bool = PauseSwitch.shared.isPaused) -> String? {
        guard s.state.isWorking, s.takesStop, !s.stopping, !paused, s.entrypoint != "cloud", PhonePrompts.safe(s.id) else { return nil }
        return escapes(s, desks) == nil ? "After the command it is on" : "Right away"
    }

    /// The desk to press Escape at: only where nobody but this session would feel it.
    private static func escapes(_ s: Session, _ desks: Desks) -> Desks.Desk? {
        guard escapes.contains(s.agentID), let d = desks.desk(of: s), desks.isAlone(d) else { return nil }
        return d
    }

    /// What the phone is shown of it, onto a snapshot.
    static func annotate(_ l: inout LinkSnapshot, _ sessions: [Session]) {
        let all = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in l.sessions.indices { l.sessions[i].stop = all[l.sessions[i].id].flatMap { offer($0) } }
    }

    // MARK: - Doing it

    /// Exactly the session named, or nothing. `via` is "app" or "phone", for the ledger.
    static func stop(_ id: String, among sessions: [Session], via: String, desks: Desks = .shared, folder: URL = folder,
                     paused: Bool = PauseSwitch.shared.isPaused, record: ([String: Any]) -> Void, done: @escaping (Bool, String) -> Void) {
        guard let s = sessions.first(where: { $0.id == id }) else { done(false, "That session has ended"); return }
        guard s.state.isWorking else { done(false, "\(s.agent.name) is not working right now"); return }
        guard !s.stopping else { done(true, "It is stopping already"); return }
        guard offer(s, desks: desks, paused: paused) != nil else {
            done(false, paused ? "Everything is stopped already" : "This session cannot be stopped by itself. Stop all works"); return
        }
        let at = Date().timeIntervalSince1970, desk = escapes(s, desks)
        // The file first: whatever comes of the key, its next command is refused.
        guard write(id, Mark(since: at), via: via, folder: folder) else { done(false, "Could not stop it"); return }
        record(["kind": "stop", "session": s.id, "agent": s.agentID, "top": s.cwd])
        NotificationCenter.default.post(name: didChange, object: nil)
        let later = "\(s.agent.name) stops after the command it is on"
        guard let desk else { done(true, later); return }
        desks.type(desk, text: "", key: .escape) { ok in
            // Written to meanwhile, it works again, and the mark is gone for good.
            if ok, read(id, folder: folder) != nil {
                _ = write(id, Mark(since: at, now: true), via: via, folder: folder)
                NotificationCenter.default.post(name: didChange, object: nil)
            }
            done(true, ok ? "\(s.agent.name) is stopped" : later)
        }
    }

    private static func write(_ id: String, _ m: Mark, via: String, folder: URL) -> Bool {
        let fm = FileManager.default, target = folder.appendingPathComponent(id + ".json"), tmp = folder.appendingPathComponent(".\(id).tmp")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let body: [String: Any] = ["since": Int(m.since * 1000), "via": via, "now": m.now]
        guard let d = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys),
              fm.createFile(atPath: tmp.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return false }
        return rename(tmp.path, target.path) == 0
    }

    // MARK: - Reading it

    static func read(_ id: String, folder: URL = folder) -> Mark? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(id + ".json")) else { return nil }
        // An empty or broken file stops it all the same, as it does for the hook.
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        return Mark(since: ((o?["since"] as? NSNumber)?.doubleValue ?? 0) / 1000, now: o?["now"] as? Bool ?? false)
    }

    /// The marks there are, without those of sessions that are gone.
    static func marks(in folder: URL, rows: Set<String>) -> [String: Mark] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [:] }
        var out: [String: Mark] = [:]
        for n in names where n.hasSuffix(".json") && !n.hasPrefix(".") {
            let id = String(n.dropLast(5))
            if rows.contains(id) { out[id] = read(id, folder: folder) } else { unlink(folder.appendingPathComponent(n).path) }
        }
        return out
    }

    /// A working row under a stop says that it is stopping; one that was interrupted, and
    /// whose hook has said nothing since, is stopped.
    static func settle(_ s: Session, _ m: Mark?, now: TimeInterval = Date().timeIntervalSince1970) -> Session {
        guard let m, s.state.isWorking, s.takesStop else { return s }
        var s = s
        if m.now, s.ts <= m.since, now - m.since >= settle {
            s.state = .idle; s.label = stopped; s.decayed = true
        } else {
            // A command's label is shown as it is; "thinking" has words of its own.
            s.state = .tool; s.label = stopping; s.stopping = true
        }
        return s
    }
}

/// **Stop This Session** on a working row's right-click menu.
final class StopMenu: NSObject {
    static let shared = StopMenu()

    func item(for s: Session, desks: Desks = .shared, paused: Bool = PauseSwitch.shared.isPaused) -> NSMenuItem? {
        guard let when = StopOne.offer(s, desks: desks, paused: paused) else { return nil }
        let item = NSMenuItem(title: "Stop This Session", action: #selector(clicked(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = s.id
        item.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: nil)
        item.toolTip = when + ". The others go on. Write to it when you want it to carry on."
        return item
    }

    /// `menu` with the item appended, after a separator when it already has items.
    func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard let item = item(for: s) else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.addItem(.separator()) }
        out.addItem(item)
        return out
    }

    @objc private func clicked(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { stop(id) }
    }

    func stop(_ id: String) {
        // The sessions as they are at the click, not as they were when the menu opened.
        StopOne.stop(id, among: PhoneHub.shared.sessions(), via: "app", record: { PhoneHub.record($0, id: UUID().uuidString, via: "app") }) { ok, _ in
            if !ok { NSSound.beep() }
        }
    }
}

import Foundation

/// The big red button, app side. The truth is one file, `<root>/paused`
/// (docs/protocol.md, "paused"): every pre-tool hook refuses while it exists, so the
/// CLI's `agentbar stop` and a click here are the same act. This watches the file so
/// a stop from a terminal reaches the island too, and shells out to
/// `hooks/stop.js` (the one implementation) to stop and resume, so the processes a
/// hard stop froze are thawed by the same code that froze them.
///
/// A stop is a refusal, never an answer: rule 3 is untouched. Stopping takes one
/// click, because a brake that asks first is late; resuming is held, because
/// letting a dozen agents loose again is the act worth a second of thought.
/// No `agentbar://` link reaches either.
final class PauseSwitch {
    static let shared = PauseSwitch()
    static let didChange = Notification.Name("PauseSwitch.didChange")

    struct State: Equatable {
        var paused = false
        var since: Date?
        var frozen = 0
        /// Who stopped it: `app`, `cli`, or `tripwire:<wire>`.
        var via = ""
    }

    private(set) var state = State()
    private var timer: Timer?
    private let queue = DispatchQueue(label: "agentbar.pause", qos: .userInitiated)

    var isPaused: Bool { state.paused }
    var file: URL { AgentBarHome.url("paused") }
    private var engine: URL { HookInstaller.installedHooks.appendingPathComponent("stop.js") }

    /// One stat a second: the file is the protocol, and a stop from a terminal must
    /// show within the second, without an FSEvents stream for a single path.
    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let next = Self.read(file)
        guard next != state else { return }
        state = next
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    static func read(_ url: URL) -> State {
        guard FileManager.default.fileExists(atPath: url.path) else { return State() }
        // An empty or broken file still stops everything, as it does for the hooks.
        var s = State(paused: true)
        if let data = try? Data(contentsOf: url),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let ms = o["since"] as? Double { s.since = Date(timeIntervalSince1970: ms / 1000) }
            s.frozen = (o["frozen"] as? [Any])?.count ?? 0
            s.via = o["via"] as? String ?? ""
        }
        return s
    }

    /// Stop everything: refuse every agent's next tool call, and freeze the shell
    /// commands running under command-line agents. The file is written here first,
    /// synchronously, so the refusal holds even if the engine cannot be run; the
    /// engine then adds the freeze and the ledger fact.
    /// `via` is who asked, for the ledger: "app", or "phone" from the paired iPhone.
    func stop(via: String = "app") {
        if !FileManager.default.fileExists(atPath: file.path) {
            let since = Int(Date().timeIntervalSince1970 * 1000)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? Data("{\"since\":\(since),\"via\":\"\(via)\",\"frozen\":[],\"fresh\":true}\n".utf8).write(to: file, options: .atomic)
        }
        refresh()
        run(["stop", "--via=\(via)"])
    }

    /// Thaw what was frozen and let tool calls through again. Without the engine the
    /// frozen processes would stay frozen, so the file is only removed by hand when
    /// nothing was frozen.
    func resume(via: String = "app") {
        let file = self.file, frozen = state.frozen
        run(["resume", "--via=\(via)"]) { ok in
            if !ok, frozen == 0 { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// The engine off the main thread; `then` runs on main with whether it answered,
    /// and the state is re-read after either way.
    private func run(_ args: [String], then: ((Bool) -> Void)? = nil) {
        let engine = self.engine
        let node = HookInstaller.resolvedNode
        queue.async {
            var ok = false
            if let node, FileManager.default.fileExists(atPath: engine.path) {
                ok = WorkDiff.run(node, [engine.path] + args, in: NSHomeDirectory(), timeout: 10) != nil
            }
            DispatchQueue.main.async {
                then?(ok)
                PauseSwitch.shared.refresh()
            }
        }
    }

    /// What a tripwire's stop says in place of the plain one; nil for a person's stop.
    static func tripped(_ via: String) -> String? {
        switch via {
        case "tripwire:loop":   return "A command repeated past your loop limit"
        case "tripwire:burn":   return "Spending passed your hourly limit"
        case "tripwire:canary": return "A decoy secret showed up in a tool's output"
        default: return via.hasPrefix("tripwire:") ? "A tripwire fired" : nil
        }
    }

    /// "Stopped · 3 agents" and what the second line says, for the island.
    static func headline(agents: Int) -> String {
        agents == 1 ? "Stopped · 1 agent" : "Stopped · \(agents) agents"
    }

    static func detail(_ s: State, now: Date = Date()) -> String {
        var parts = [tripped(s.via) ?? "Every tool call is refused"]
        if s.frozen > 0 { parts.append("\(s.frozen) running command\(s.frozen == 1 ? "" : "s") frozen") }
        if let since = s.since { parts.append("since \(Rewind.ago(since, now: now))") }
        return parts.joined(separator: " · ")
    }
}

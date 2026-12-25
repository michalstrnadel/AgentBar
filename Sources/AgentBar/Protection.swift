import Foundation

/// What protects each agent on this Mac, and where that protection gives way in
/// silence — Settings ▸ Protection and `agentbar doctor --protection`.
///
/// Diagnostics asks "why isn't this agent showing up?". This asks the question after
/// it: once it shows up, what happens when you press stop, when it loops, when a
/// decoy secret turns up in its output — and in which of those cases does the agent
/// carry on as if nothing were there. A hook that times out, a hook nobody accepted,
/// a settings file the agent itself may edit: each of those *fails open*, and none of
/// them says so.
///
/// The same rules as Diagnostics: one row is one `Diagnostics.Check`, the ids are the
/// contract (`docs/diagnostics.md`, "Protection"), the per-agent facts come from
/// `Diagnostics.integrations` (`Guards`) and not from a table of their own, and
/// nothing here writes anything. The one thing it reports that nobody else does —
/// AgentBar's hooks changed underneath it — is `HookTamper`'s, which the installer
/// keeps.
enum Protection {
    typealias Check = Diagnostics.Check

    /// Where Claude Code reads settings no user file can override.
    static let claudeManagedSettings = "/Library/Application Support/ClaudeCode/managed-settings.json"
    /// Where Grok Build keeps its configuration, if it is here at all. Not wired by
    /// AgentBar: it gets a row only to say what a hook wired into it by hand needs.
    static let grokPresence = ".grok"
    static let grokConfigs = [".grok/settings.json", ".grok/hooks.json", ".grok/config.json"]

    static func run(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                    base: URL? = nil,
                    managedSettings: String = claudeManagedSettings,
                    gitPath: String? = "/usr/bin/git") -> [Check] {
        let base = base ?? AgentBarHome.root(home: home)
        let off = WiringPrefs.effectiveDisabled(disabled: WiringPrefs.load(home: home),
                                                enabled: WiringPrefs.loadEnabled(home: home))
        let baseline = HookTamper.load(base: base)
        var out = shared(base: base, gitPath: gitPath)
        for i in Diagnostics.integrations where !Diagnostics.nonAgentIntegrations.contains(i.id) {
            out += agent(i, home: home, off: off, baseline: baseline, managedSettings: managedSettings)
        }
        out += grok(home: home)
        return out
    }

    // MARK: - What every agent shares

    static func shared(base: URL, gitPath: String?) -> [Check] {
        let fm = FileManager.default
        var out: [Check] = []

        let paused = base.appendingPathComponent("paused")
        if fm.fileExists(atPath: paused.path) {
            let o = readJSON(paused)
            let via = o?["via"] as? String
            out.append(Check(id: "protect.stop", title: "The stop", status: .warn,
                             detail: "Stopped" + (via.map { " (\($0))" } ?? "")
                                + " — every agent below refuses its next tool call.",
                             fix: "Resume from the island's footer or the menu, or `agentbar resume`."))
        } else {
            out.append(Check(id: "protect.stop", title: "The stop", status: .ok,
                             detail: "Ready. Pressed, each agent below refuses at the event its row names."))
        }

        if fm.fileExists(atPath: base.appendingPathComponent("rewind-off").path) {
            out.append(Check(id: "protect.snapshots", title: "Rewind points", status: .warn,
                             detail: "Switched off — no points and no tape are being kept.",
                             fix: "`agentbar rewind on`, or the Rewind switch in the menu."))
        } else if let gitPath, !fm.isExecutableFile(atPath: gitPath) {
            out.append(Check(id: "protect.snapshots", title: "Rewind points", status: .fail,
                             detail: "No git at \(gitPath), and every point is a commit in a shadow repository.",
                             fix: "Install the command line tools: `xcode-select --install`."))
        } else {
            out.append(Check(id: "protect.snapshots", title: "Rewind points", status: .ok,
                             detail: "On — a point when a turn starts and before a shell command that "
                                + "changes files in place. The project's own .git is never written." + Rewind.takes(base: base)))
        }

        let wires = readJSON(base.appendingPathComponent("tripwires.json")) ?? [:]
        let loop = (wires["loop"] as? NSNumber)?.intValue ?? 0
        let burn = (wires["burn"] as? NSNumber)?.doubleValue ?? 0
        let loopText = loop > 0 ? "the same command \(loop)× in a row stops everyone" : "loop wire off"
        let burnText = burn > 0 ? "over $\(String(format: "%g", burn)) an hour stops everyone"
                                : "burn wire off"
        out.append(Check(id: "protect.tripwires", title: "Tripwires", status: .ok,
                         detail: "A repo's .agentbar/policy.yml refuses what it names, wherever one exists; "
                            + "\(loopText); \(burnText)."))

        let decoys = ((readJSON(base.appendingPathComponent("canaries.json"))?["values"] as? [[String: Any]]) ?? [])
            .compactMap { $0["where"] as? String }
        let places = decoys.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        out.append(places.isEmpty
            ? Check(id: "protect.canaries", title: "Decoy secrets", status: .skipped,
                    detail: "Not armed. `agentbar canary arm` plants decoys; one seen in a tool's output stops everyone.")
            : Check(id: "protect.canaries", title: "Decoy secrets", status: .ok,
                    detail: "Armed: \(places.joined(separator: ", ")). Not caught: a command that sends a file "
                        + "without printing it."))
        return out
    }

    // MARK: - Per agent

    static func agent(_ i: Diagnostics.Integration, home: URL, off: Set<String>,
                      baseline: [String: HookTamper.Entry], managedSettings: String) -> [Check] {
        guard i.isPresent(home: home) else {
            return [Check(id: "protect.\(i.id)", title: i.name, status: .skipped, detail: "Not installed on this Mac.")]
        }
        guard !off.contains(i.id) else {
            return [Check(id: "protect.\(i.id)", title: i.name, status: .skipped,
                          detail: "\(Diagnostics.turnedOff) — nothing of AgentBar's runs in it, so nothing here protects it.")]
        }
        // The best verdict across its configs, the way Diagnostics' wired row reads it.
        var best: (verdict: HookWiring.Verdict, rel: String, text: String)?
        for rel in i.configs {
            guard let text = try? String(contentsOf: home.appendingPathComponent(rel), encoding: .utf8) else { continue }
            let v = Diagnostics.wiring(i, text: text)
            if best.map({ rank(v) > rank($0.verdict) }) ?? true { best = (v, rel, text) }
        }
        guard let best, best.verdict.status != .fail else {
            // Hooks that were there and are gone say so beside it: that is the row
            // that answers "how did it get unwired?".
            return [Check(id: "protect.\(i.id)", title: i.name, status: .fail,
                          detail: "AgentBar's hooks are not wired, so a stop, a tripwire or a decoy never reaches it.",
                          fix: "Re-install hooks, then start a new \(i.name) session.",
                          repair: .reinstallHooks)] + tamper(i, home: home, baseline: baseline)
        }

        var out: [Check] = []
        let stopWired = i.guards.stopAt.map { at in
            HookWiring.agents[i.id] == nil || !best.verdict.missing.contains(at)
        } ?? false
        var on: [String] = []
        var uncovered: [String] = []
        if let at = i.guards.stopAt, stopWired { on.append("refuses at \(at) while stopped") }
        else { uncovered.append("the stop") }
        if i.guards.snapshots { on.append("rewind points") } else { uncovered.append("rewind") }
        if i.guards.tripwires { on.append("repo policy and the loop wire") } else { uncovered.append("tripwires") }
        switch i.guards.canary {
        case .none: uncovered.append("decoys")
        case .stops: on.append("a decoy stops everyone")
        case .blocks: on.append("a decoy stops everyone and its output is withheld")
        case .masks: on.append("a decoy stops everyone and is masked before the model reads it")
        }
        let detail = on.joined(separator: " · ").capitalizingFirst + "."
            + (uncovered.isEmpty ? "" : " Not covered: \(uncovered.joined(separator: ", ")).")
        let partial = best.verdict.status == .warn
        out.append(Check(id: "protect.\(i.id)", title: i.name, status: partial ? .warn : .ok,
                         detail: detail + (partial ? " Some of its hooks are missing, so some of this may not fire." : ""),
                         fix: partial ? "Re-install hooks, then start a new \(i.name) session." : nil,
                         repair: partial ? .reinstallHooks : nil))

        out += failOpen(i, home: home, text: best.text, managedSettings: managedSettings)
        out += tamper(i, home: home, baseline: baseline)
        return out
    }

    private static func rank(_ v: HookWiring.Verdict) -> Int {
        switch v.status { case .ok: return 2; case .warn: return 1; case .fail: return 0 }
    }

    /// Where this agent lets a call through when its hook does not answer. Only
    /// the holes that are known and checkable; an agent without one gets no row.
    static func failOpen(_ i: Diagnostics.Integration, home: URL, text: String,
                         managedSettings: String) -> [Check] {
        let id = "protect.\(i.id).failopen"
        switch i.id {
        case "claude":
            if let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               o["disableAllHooks"] as? Bool == true {
                return [Check(id: id, title: "Claude Code runs its hooks", status: .fail,
                              detail: "disableAllHooks is on in ~/.claude/settings.json: no hook runs, AgentBar's included.",
                              fix: "Take disableAllHooks out of ~/.claude/settings.json, then start a new session.")]
            }
            let managedText = try? String(contentsOfFile: managedSettings, encoding: .utf8)
            let managed = managedText.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            if managed?["allowManagedHooksOnly"] as? Bool == true {
                let ours = managedText.map { Diagnostics.unescapingSlashes($0).contains(HookWiring.hooksPathMarker) } ?? false
                return ours
                    ? [Check(id: id, title: "Claude Code's hooks are locked", status: .ok,
                             detail: "allowManagedHooksOnly is on and AgentBar's hooks are in the managed settings: "
                                + "an agent cannot edit them away.")]
                    : [Check(id: id, title: "Claude Code's hooks are locked", status: .fail,
                             detail: "allowManagedHooksOnly is on in \(managedSettings), so the hooks in "
                                + "~/.claude/settings.json — AgentBar's — never run.",
                             fix: "Put AgentBar's hooks into the managed settings too, or ask whoever manages this Mac "
                                + "to turn allowManagedHooksOnly off.")]
            }
            return [Check(id: id, title: "Claude Code's hooks are locked", status: .warn,
                          detail: "An agent may edit ~/.claude/settings.json and take AgentBar's hooks out. "
                            + "AgentBar notices when they change, after the fact.",
                          fix: "To lock them, an administrator copies AgentBar's hooks into \(managedSettings) "
                            + "with \"allowManagedHooksOnly\": true.")]
        case "codex":
            let trusted = Diagnostics.codexTrustCheck(home: home).first?.status
            guard let trusted else { return [] }
            return trusted == .ok
                ? [Check(id: id, title: "Codex runs AgentBar's hooks", status: .ok,
                         detail: "Accepted in Codex, so they run in every session, auto mode included.")]
                : [Check(id: id, title: "Codex runs AgentBar's hooks", status: .warn,
                         detail: "Not accepted yet. Codex skips a hook nobody accepted, so a stop or a tripwire "
                            + "lets every call through.",
                         fix: "Start a Codex session and accept the hooks it asks about (/hooks).")]
        case "copilot":
            let secs = HookWiring.copilot.first { $0.event == "PreToolUse" }?.timeout ?? 5
            return [Check(id: id, title: "Copilot waits for the hook", status: .warn,
                          detail: "Copilot lets a tool call through when a pre-tool hook runs past its timeout "
                            + "(\(secs) s here), so a stop on a busy Mac can miss a call.",
                          fix: "Nothing to switch: it fails open by design. If it happens, raise timeoutSec on "
                            + "PreToolUse in ~/.copilot/hooks/agentbar.json.")]
        default:
            return []
        }
    }

    /// AgentBar's hooks in this agent's configs, against what the installer last wrote.
    static func tamper(_ i: Diagnostics.Integration, home: URL, baseline: [String: HookTamper.Entry]) -> [Check] {
        let id = "protect.\(i.id).tamper"
        let known = i.configs.compactMap { rel in baseline[HookTamper.key(rel)].map { (rel, $0) } }
        guard !known.isEmpty else { return [] }
        var changed: [(rel: String, change: String)] = []
        for (rel, entry) in known {
            let now = HookTamper.fingerprint(agent: i.id, text: try? String(contentsOf: home.appendingPathComponent(rel),
                                                                            encoding: .utf8))
            // Unreadable or unparseable is Diagnostics' to report, not a change of ours.
            guard let now, now != entry.hash else { continue }
            changed.append((rel, now.isEmpty ? "removed from" : "edited in"))
        }
        let when = known.map(\.1.ts).max().map(LedgerVerify.day) ?? "an unknown day"
        guard !changed.isEmpty else {
            return [Check(id: id, title: "\(i.name)'s hooks are as AgentBar left them", status: .ok,
                          detail: "Unchanged since AgentBar wrote them on \(when).")]
        }
        let what = changed.map { "\($0.change) ~/\($0.rel)" }.joined(separator: "; ")
        return [Check(id: id, title: "\(i.name)'s hooks are as AgentBar left them", status: .warn,
                      detail: "AgentBar's hooks were \(what) since it wrote them on \(when), by something other "
                        + "than AgentBar.",
                      fix: "If that was not you, an agent may have edited its own settings: look at the file, "
                        + "then Re-install hooks.",
                      repair: .reinstallHooks)]
    }

    /// Grok Build, when it is here: AgentBar does not wire it, and a hook somebody
    /// wires into it by hand fails open unless it says otherwise.
    static func grok(home: URL) -> [Check] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: home.appendingPathComponent(grokPresence).path) else { return [] }
        let closed = grokConfigs.contains { rel in
            guard let t = try? String(contentsOf: home.appendingPathComponent(rel), encoding: .utf8) else { return false }
            return t.range(of: #""failClosed"\s*:\s*true"#, options: .regularExpression) != nil
        }
        return [closed
            ? Check(id: "protect.grok", title: "Grok Build", status: .ok,
                    detail: "Not wired by AgentBar; a hook in its config sets failClosed, so a hook that fails refuses.")
            : Check(id: "protect.grok", title: "Grok Build", status: .warn,
                    detail: "Not wired by AgentBar. A hook wired into it by hand fails open unless it sets failClosed.",
                    fix: "Set \"failClosed\": true on any hook you wire into Grok Build.")]
    }

    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

private extension String {
    var capitalizingFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// AgentBar's hooks in each agent's config, as the installer last wrote them, and
/// what changed since (`docs/protocol.md`, "hooks.baseline.json").
///
/// A fingerprint covers AgentBar's entries only — the event, the script and its
/// arguments — never the interpreter in front (it moves on every node upgrade and
/// the installer follows it) and never anything of the person's. The installer
/// records one after every pass and checks before it, so a pass that puts removed
/// hooks back still says they were removed. A change is written once to `events.d`
/// as a `tamper` fact and sealed into the ledger like any other.
enum HookTamper {
    static let fileName = "hooks.baseline.json"

    /// Between install passes, a look once a minute, off the main queue: a few small
    /// config files read, nothing written unless something changed.
    private static var timer: Timer?
    private static let queue = DispatchQueue(label: "agentbar.hook-tamper", qos: .utility)

    static func startWatching(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            queue.async { sweep(home: home, base: AgentBarHome.root(home: home)) }
        }
    }

    /// The installer's pass, on the same queue as the watch so the two never
    /// overlap: changes before it are reported, and what it writes — AgentBar's
    /// own — becomes the baseline.
    static func duringPass(home: URL, base: URL, _ body: () -> Void) {
        queue.sync {
            sweep(home: home, base: base)
            body()
            record(home: home, base: base)
        }
    }

    struct Entry: Equatable {
        var agent: String
        /// `fingerprint`'s answer when the installer last wrote the file.
        var hash: String
        var ts: TimeInterval
        /// The fingerprint a `tamper` event was last written for, so one change is
        /// one row however often it is checked.
        var reported: String?
    }

    struct Change: Equatable {
        var file: String
        var agent: String
        /// `removed` (nothing of AgentBar's left) or `edited`.
        var change: String
    }

    /// The baseline's key for a config: the path from the home folder, as `~/…`.
    static func key(_ rel: String) -> String { "~/" + rel }

    /// The fingerprint of AgentBar's entries in a config: "" when there are none,
    /// nil when the file cannot be read as the agent's config at all.
    static func fingerprint(agent: String, text: String?) -> String? {
        guard let text else { return "" }
        let lines: [String]
        if HookWiring.agents[agent] != nil {
            var entries: [HookWiring.Entry]
            var extra: [String] = []
            if agent == "codex" {
                entries = HookWiring.codexEntries(text)
                if HookWiring.codexNotifyIsOurs(text) { extra.append("notify") }
            } else {
                guard let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
                else { return nil }
                entries = HookWiring.jsonEntries(root, agent: agent)
            }
            lines = entries.compactMap(line) + extra
        } else {
            // A file AgentBar owns outright (the OpenCode plugin): all of it.
            lines = Diagnostics.unescapingSlashes(text).contains("agentbar") ? ["file\t" + LedgerSeal.hash(Data(text.utf8))] : []
        }
        guard !lines.isEmpty else { return "" }
        return LedgerSeal.hash(Data(lines.sorted().joined(separator: "\n").utf8))
    }

    /// `<event>\t<script> <args…>` for an entry that runs one of AgentBar's scripts.
    static func line(_ e: HookWiring.Entry) -> String? {
        guard let i = e.words.firstIndex(where: { $0.contains(HookWiring.hooksPathMarker) }),
              let r = e.words[i].range(of: HookWiring.hooksPathMarker) else { return nil }
        let script = String(e.words[i][r.upperBound...])
        return e.event + "\t" + ([script] + e.words[(i + 1)...]).joined(separator: " ")
    }

    /// Every config of every agent with a fingerprint worth keeping: present, readable.
    static func current(home: URL) -> [String: (agent: String, hash: String)] {
        var out: [String: (agent: String, hash: String)] = [:]
        for i in Diagnostics.integrations where !Diagnostics.nonAgentIntegrations.contains(i.id) {
            guard i.isPresent(home: home) else { continue }
            for rel in i.configs {
                let text = try? String(contentsOf: home.appendingPathComponent(rel), encoding: .utf8)
                if let h = fingerprint(agent: i.id, text: text) { out[key(rel)] = (i.id, h) }
            }
        }
        return out
    }

    static func load(base: URL) -> [String: Entry] {
        guard let data = try? Data(contentsOf: base.appendingPathComponent(fileName)),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let files = o["files"] as? [String: Any] else { return [:] }
        var out: [String: Entry] = [:]
        for (k, v) in files {
            guard let e = v as? [String: Any], let hash = e["hash"] as? String else { continue }
            out[k] = Entry(agent: e["agent"] as? String ?? "", hash: hash,
                           ts: (e["ts"] as? NSNumber)?.doubleValue ?? 0, reported: e["reported"] as? String)
        }
        return out
    }

    static func save(_ entries: [String: Entry], base: URL) {
        var files: [String: Any] = [:]
        for (k, e) in entries {
            var o: [String: Any] = ["agent": e.agent, "hash": e.hash, "ts": Int(e.ts)]
            if let r = e.reported { o["reported"] = r }
            files[k] = o
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["v": 1, "files": files],
                                                     options: [.sortedKeys, .prettyPrinted]) else { return }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent(fileName)
        let tmp = url.appendingPathExtension("\(getpid()).tmp")
        guard (try? data.write(to: tmp)) != nil else { return }
        if rename(tmp.path, url.path) != 0 { try? FileManager.default.removeItem(at: tmp) }
    }

    /// What the installer just wrote becomes the baseline. Called after a real pass.
    static func record(home: URL, base: URL, now: TimeInterval = Date().timeIntervalSince1970) {
        var entries: [String: Entry] = [:]
        for (k, v) in current(home: home) { entries[k] = Entry(agent: v.agent, hash: v.hash, ts: now) }
        save(entries, base: base)
    }

    /// The changes not yet reported, between a baseline and what is on disk now.
    static func changes(baseline: [String: Entry], current: [String: (agent: String, hash: String)]) -> [Change] {
        baseline.keys.sorted().compactMap { k in
            let e = baseline[k]!
            // A config that is gone because the agent is gone is an uninstall.
            guard let now = current[k], now.hash != e.hash, now.hash != e.reported else { return nil }
            return Change(file: k, agent: e.agent, change: now.hash.isEmpty ? "removed" : "edited")
        }
    }

    /// Compares, writes one `tamper` fact per new change to `events.d`, and marks
    /// them reported. Before an install pass and on the background check.
    @discardableResult
    static func sweep(home: URL, base: URL, now: TimeInterval = Date().timeIntervalSince1970) -> [Change] {
        var baseline = load(base: base)
        guard !baseline.isEmpty else { return [] }
        let cur = current(home: home)
        let found = changes(baseline: baseline, current: cur)
        guard !found.isEmpty else { return [] }
        let dir = base.appendingPathComponent("events.d", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (n, c) in found.enumerated() {
            let ms = Int(now * 1000)
            let fact: [String: Any] = ["ts": ms, "kind": "tamper", "via": "app", "file": c.file,
                                       "agent": c.agent, "change": c.change]
            if let data = try? JSONSerialization.data(withJSONObject: fact, options: [.sortedKeys]) {
                let url = dir.appendingPathComponent("\(ms)-\(getpid())-tamper-\(n).json")
                let tmp = url.appendingPathExtension("tmp")
                if (try? data.write(to: tmp)) != nil, rename(tmp.path, url.path) != 0 {
                    try? FileManager.default.removeItem(at: tmp)
                }
            }
            baseline[c.file]?.reported = cur[c.file]?.hash
        }
        save(baseline, base: base)
        return found
    }
}

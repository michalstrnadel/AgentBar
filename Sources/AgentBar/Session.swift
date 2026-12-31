import Foundation

/// One live agent session, decoded from a `~/.agentbar/state.d/*.json` file
/// written by the hook scripts in `Scripts/hooks/`.
struct Session {
    enum State: String {
        case idle, thinking, tool, permission, question, done, error

        var isWorking: Bool { self == .thinking || self == .tool }
        /// An approval or a question is sitting in front of the human.
        var waitsOnHuman: Bool { self == .permission || self == .question }
        /// The turn is over either way; only `done` earned the celebration.
        var isFinished: Bool { self == .done || self == .error || self == .idle }
    }

    let id: String
    let agentID: String
    /// What a writer outside the known agents calls itself (`agent_name`), already
    /// cleaned for display; "" for every agent AgentBar ships with.
    let agentName: String
    var state: State
    /// True when `state` was synthesized by a frontend watchdog (Antigravity's
    /// 90s quiet decay), not reported by the agent — celebrations should skip it.
    var decayed = false
    /// Its turn ended on a used-up plan limit (`failure: "limit"`), not on a breakage.
    var hitLimit = false
    /// What went wrong, once `OldFailure` has let a failed row go quiet; nil otherwise.
    var failure: String?
    /// Its last turn failed, whether or not the row still leads with it.
    var failed: Bool { state == .error || failure != nil }
    // `var` for one reason: a call a Claude Code mod is holding (`mods.d` `held`)
    // turns a working row into a waiting one, with a label that says so.
    var label: String
    let project: String
    let cwd: String
    let entrypoint: String   // "cli", "claude-desktop", …
    let termProgram: String  // TERM_PROGRAM of the hosting terminal, for row clicks
    let pid: Int32           // the agent process; used for liveness pruning
    let started: Bool        // false until the session has real activity
    let ts: TimeInterval
    let startedAt: TimeInterval // 0 = the writer doesn't carry the field
    let prompt: String       // latest user prompt — names the task ("" ok)
    let model: String        // model name when the agent reports one ("" ok)
    let recap: String        // what the agent last said at turn end ("" ok)
    let activity: [String]   // the turn's recent tool steps, oldest → newest ([] ok)
    let url: String          // where the session lives when it isn't local ("" ok)

    // What the AgentBar Claude Code mod reports beside the row (`mods.d`), merged
    // in by `SessionStore`. Absent for every other agent, and for Claude Code
    // without the mod: nil and 0 there mean "not reported", never "empty".
    var contextPercent: Int?
    var subagents = 0
    /// The kinds of the subagents working for it, newest last (`subagentRuns`,
    /// from the hook). `subagents` above is the mod's count when it runs.
    var subagentTypes: [String] = []
    /// The agent's own task list, counted (`TaskProgress`); nil when it keeps none.
    var todo: TaskProgress?
    /// What the last turn left running in the background; nil when nothing.
    var background: BackgroundWork?
    /// What auto mode refused this turn; nil when nothing.
    var blocked: AutoModeBlock?
    /// Every refusal the row still carries, across turns, for the decision history
    /// (`refused`; Claude Code only). Nothing on screen reads it.
    var refused: [ModReport.Decision] = []
    /// A failure streak, the last test run's colour, a comeback and the files
    /// edited lately (`fails`, `tests`, `comeback`, `edits`); empty when not written.
    var signals = SessionSignals()
    /// How many subagents are working, by whichever source saw more.
    var subagentCount: Int { max(subagents, subagentTypes.count) }
    /// What the mod knows about each of them: kind, task, model, since when.
    var subagentDetails: [ModReport.Subagent] = []
    var failedSubagents = 0
    /// What the session has cost so far (the mod's `cost_usd`); nil when unknown.
    var costUsd: Double?
    /// Its mod takes prompts from the paired iPhone (`prompts.d`).
    var takesPrompts = false
    /// What its mod says of its effort, model and compaction (`AgentControls`).
    var control: ModReport.Control?
    /// Its hook ends its turn when asked to (`stops`, docs/protocol.md "stops.d"), and
    /// whether that was asked for (`StopOne`).
    var takesStop = false
    var stopping = false
    /// The files it edited lately, newest last (`edits`, a ring of 20 the Claude
    /// Code hook keeps; a Codex row's come from its rollout, `CodexRollout`):
    /// absolute paths and when. Read by `Collisions`.
    var edits: [WorkSpans.Edit] = []
    /// Another live session is editing the same file, or working in the same git
    /// tree (`Collisions`, set by `SessionStore`). A marker and a line on the row,
    /// on both surfaces, and nothing else.
    var collision: Collisions.Mark?
    /// It goes round in circles (`StuckWatch`, set by `SessionStore`): a line on the row.
    var stuck: Stuck?
    var modSeen = false
    /// The row is waiting because a mod is holding a call, not because Claude Code
    /// asked: there is no request to answer from here, only a pane in the terminal.
    var heldByMod = false
    /// What a waiting row says it wants. A held call has nothing to approve here —
    /// the person answers the mod's own pane — so it does not say "approval".
    var permissionWord: String { heldByMod ? "waiting on you" : "needs approval" }

    /// The label Claude Code's PreCompact hook writes while the session summarises
    /// its context (`Scripts/hooks/claude/update.js`). Not a state of its own: the
    /// row stays `thinking`, and the label carries the detail.
    static let compactingLabel = "Compacting…"
    var isCompacting: Bool { state.isWorking && label == Self.compactingLabel }

    /// Sort/priority weight: what the menu bar should surface first.
    var priority: Int {
        switch state {
        case .permission:      return 4
        case .question:        return 3
        case .thinking, .tool: return 2
        // Above the clean finishes so a failure can't be buried under them, but
        // below live work: an errored session must never take the hero slot (or
        // the mascot) from an agent that is still going.
        case .error:           return 1
        case .idle, .done:     return 0
        }
    }

    init?(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        id          = fileURL.deletingPathExtension().lastPathComponent
        agentID     = o["agent"] as? String ?? "claude"
        agentName   = Self.displayName(o["agent_name"])
        state       = State(rawValue: o["state"] as? String ?? "") ?? .idle
        label       = o["label"] as? String ?? ""
        project     = o["project"] as? String ?? ""
        cwd         = o["cwd"] as? String ?? ""
        entrypoint  = o["entrypoint"] as? String ?? ""
        termProgram = o["term_program"] as? String ?? ""
        // Third-party writers reach state.d too (the protocol invites them): an
        // out-of-range or negative pid must degrade to "no liveness handle",
        // never trap — the poisoned file survives on disk, so a trap here is a
        // crash loop that outlives every relaunch.
        pid         = max(0, Int32(exactly: o["pid"] as? Int ?? 0) ?? 0)
        // Only an explicit `false` hides a row (docs/protocol.md). `as? Bool` also
        // reads the NUMBER 0 as false, which the CLI never did.
        started     = (o["started"] as? NSNumber).map {
            CFGetTypeID($0) != CFBooleanGetTypeID() || $0.boolValue
        } ?? true
        ts          = Self.plausibleTime(o["ts"])
        startedAt   = Self.plausibleTime(o["started_at"])
        prompt      = o["prompt"] as? String ?? ""
        model       = o["model"] as? String ?? ""
        recap       = o["recap"] as? String ?? ""
        activity    = (o["activity"] as? [String] ?? []).prefix(5).map { String($0.prefix(40)) }
        url         = o["url"] as? String ?? ""
        todo = TaskProgress(o["todo"])
        background = BackgroundWork(o["background"], wakeups: o["wakeups"])
        blocked = AutoModeBlock(o["blocked"])
        signals = SessionSignals(o)
        if agentID == "opencode" { control = ModReport.control(o["controls"]) }
        if agentID == "claude" { refused = AutoModeBlock.refusals(o["refused"], fallbackTs: ts) }
        takesStop = o["stops"] as? Bool ?? false
        hitLimit = state == .error && o["failure"] as? String == "limit"
        edits = Self.edits(o["edits"])
        subagentTypes = (o["subagentRuns"] as? [[String: Any]] ?? []).suffix(8).compactMap {
            ($0["type"] as? String).map { String(Self.displayName($0).prefix(30)) }
        }.filter { !$0.isEmpty }
    }

    /// The `edits` ring, read the way everything in `state.d` is: anybody may write
    /// it, so only absolute paths of a sane length with a plausible time, the
    /// newest 20.
    static func edits(_ raw: Any?) -> [WorkSpans.Edit] {
        guard let rows = raw as? [[String: Any]] else { return [] }
        return rows.suffix(20).compactMap { r in
            guard let path = r["path"] as? String, path.hasPrefix("/"), path.count <= 1_024,
                  !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return nil }
            let ts = plausibleTime(r["ts"])
            return ts > 0 ? WorkSpans.Edit(ts: ts, path: path) : nil
        }
    }

    /// Who this row belongs to: a known agent, or a generic one named by the row.
    var agent: Agent { Agent.byID(agentID, name: agentName) }

    /// A writer-chosen name, fit to sit in a menu row: control characters (a
    /// newline would split the row, an escape could reach a terminal through the
    /// CLI) dropped, whitespace trimmed, and capped at 24 characters so a long
    /// one cannot push the state off the edge. Shared with `ApprovalRequest`.
    static func displayName(_ raw: Any?) -> String {
        guard let raw = raw as? String else { return "" }
        let kept = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }))
        return String(kept.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
            .trimmingCharacters(in: .whitespaces)
    }

    /// A Unix time a row may carry, or 0. `state.d` is a folder anybody may write
    /// to — the cloud poller mirrors rows from other machines into it — and every
    /// later `Int(_:)` of a time traps on a Double outside Int's range. `1e300` in
    /// one file would crash the app on every poll, and the writer rewrites it
    /// every fifteen seconds, so the crash outlives a relaunch. Checked once here,
    /// where it enters, rather than at each of the places it is converted.
    static func plausibleTime(_ raw: Any?) -> TimeInterval {
        guard let v = (raw as? NSNumber)?.doubleValue, v.isFinite, v > 0, v < 32_503_680_000
        else { return 0 }                                   // year 3000
        return v
    }

    /// "‹1m" / "28m" / "3h" / "2d" — how long the session has been going.
    /// Nil until a writer carries `started_at`, so old files render unchanged.
    var elapsed: String? {
        guard startedAt > 0 else { return nil }
        let s = Int(Date().timeIntervalSince1970 - startedAt)
        guard s >= 0 else { return nil }
        if s < 60 { return "<1m" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    /// The model, stripped of brand noise a chip has no room for:
    /// "claude-opus-5" → "opus-5". Nil when unknown.
    var modelChip: String? {
        guard !model.isEmpty else { return nil }
        var m = model.lowercased()
        for prefix in ["claude-", "anthropic/", "openai/", "google/"] where m.hasPrefix(prefix) {
            m.removeFirst(prefix.count)
        }
        return String(m.prefix(16))
    }

    /// Synthetic row for the welcome window's live preview. Never written by a
    /// hook and never reaches the stores — it exists so the preview animates the
    /// real mascot through the real driver instead of faking a picture.
    init(preview state: State, agentID: String = "claude", project: String, label: String) {
        id = "preview"
        self.agentID = agentID
        agentName = ""
        self.state = state
        self.label = label
        self.project = project
        cwd = ""
        entrypoint = ""
        termProgram = ""
        pid = 0
        started = true
        ts = Date().timeIntervalSince1970
        startedAt = 0
        prompt = ""
        model = ""
        recap = ""
        activity = []
        url = ""
        decayed = false
    }

    /// Current git branch of the session's project, read straight from `.git/HEAD`
    /// (no `git` invocation; handles worktrees via the `gitdir:` indirection).
    var gitBranch: String? { Self.gitBranch(in: cwd) }

    static func gitBranch(in cwd: String) -> String? {
        guard !cwd.isEmpty else { return nil }
        var gitPath = cwd + "/.git"
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitPath, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue { // worktree: .git is a file containing "gitdir: <path>"
            guard let s = try? String(contentsOfFile: gitPath, encoding: .utf8),
                  let dir = s.split(separator: ":").dropFirst().joined(separator: ":")
                    .trimmingCharacters(in: .whitespacesAndNewlines) as String?
            else { return nil }
            // Submodules (and worktrees made with `--relative-paths`) write the path
            // relative to the directory holding the `.git` file: `../.git/modules/x`.
            gitPath = dir.hasPrefix("/") ? dir : cwd + "/" + dir
        }
        guard let head = try? String(contentsOfFile: gitPath + "/HEAD", encoding: .utf8) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("ref: refs/heads/") {
            return String(line.dropFirst("ref: refs/heads/".count))
        }
        return String(line.prefix(7)) // detached HEAD: short SHA
    }
}

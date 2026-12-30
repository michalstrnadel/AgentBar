import Foundation

/// The welcome window's four pages, and everything they say, worked out without a
/// window so each sentence and each step can be tested. `WelcomeWindow` builds the
/// views; this decides the order, the words and the made-up data the demos show.
///
/// The pages are the same window turning over, never a new one (rule 2). Every page
/// can be left: Skip and Done close it, Esc too, and nothing on any page opens by
/// itself or answers anything.
enum WelcomePage: Int, CaseIterable {
    case appearance, agents, tryIt, more

    var title: String {
        switch self {
        case .appearance: return "Your AgentBar"
        case .agents: return "Your agents"
        case .tryIt: return "Try it"
        case .more: return "What else it does"
        }
    }

    /// The line under the title, beside the character.
    var blurb: String {
        switch self {
        case .appearance:
            return "It watches your AI coding sessions and tells you the moment one needs you. "
                + "Pick where it should show them — you can change this any time from the menu."
        case .agents:
            return "AgentBar hears from an agent through a small hook in that agent's own settings. "
                + "Here is what it found on this Mac."
        case .tryIt:
            return "Three things to try in safety. Nothing real runs, stops or goes back: "
                + "every one of these is a demo."
        case .more:
            return "A few more things it does, and where each one lives."
        }
    }

    var previous: WelcomePage? { WelcomePage(rawValue: rawValue - 1) }
    var next: WelcomePage? { WelcomePage(rawValue: rawValue + 1) }
    var isFirst: Bool { previous == nil }
    var isLast: Bool { next == nil }

    /// Plain text, no dots: "2 of 4".
    var indicator: String { "\(rawValue + 1) of \(Self.allCases.count)" }

    /// The default button: Next until the last page, then Done, which closes.
    var primaryTitle: String { isLast ? "Done" : "Next" }

    /// Skip closes from any page but the last, where Done already does.
    var showsSkip: Bool { !isLast }

    /// What a press of the default button leads to: the next page, or nil to close.
    func advanced() -> WelcomePage? { next }
    /// Back stays on the first page rather than closing.
    func retreated() -> WelcomePage { previous ?? self }
}

/// Page 2: which agents are on this Mac and whether AgentBar is wired into them.
/// Read from what Settings ▸ Agents reads (`Diagnostics.integrations`, the switches
/// in `WiringPrefs`) and what this launch's install pass reported
/// (`HookInstaller.wired`), so the two can never disagree.
enum WelcomeAgents {
    enum Status: Equatable {
        /// The install pass wired it this launch.
        case wired
        /// The person switched it off in Settings ▸ Agents.
        case off
        /// Present, not switched off, and the pass did not wire it.
        case notWired
        /// The pass has not finished yet.
        case settingUp
        /// A sandboxed copy, which wires nothing and so cannot say.
        case found
    }

    struct Row: Equatable {
        let id: String
        let name: String
        let status: Status

        /// The words beside the name.
        var line: String {
            switch status {
            case .wired: return "Wired · new sessions show up"
            case .off: return "Off · your choice in Settings ▸ Agents"
            case .notWired: return "Not wired yet"
            case .settingUp: return "Setting up…"
            case .found: return "Found"
            }
        }

        /// Whether a **Wire…** button sits beside it. It opens the same changes sheet
        /// the switch in Settings ▸ Agents opens, and writes only on its Apply.
        var offersWire: Bool { status == .off || status == .notWired }
    }

    /// The found agents, in `integrations` order, and the names of those not found.
    /// Integrations that are not agents (the Claude Code mod) are left out: they are a
    /// choice for Settings, not something the person has to know about on day one.
    static func rows(integrations: [(id: String, name: String)], present: Set<String>,
                     off: Set<String>, wired: [String], finished: Bool, sandbox: Bool = false,
                     skip: Set<String> = Diagnostics.nonAgentIntegrations)
    -> (found: [Row], missing: [String]) {
        var found: [Row] = []
        var missing: [String] = []
        for i in integrations where !skip.contains(i.id) {
            guard present.contains(i.id) else { missing.append(i.name); continue }
            let status: Status
            if sandbox {
                status = .found
            } else if wired.contains(i.id) {
                status = .wired
            } else if off.contains(i.id) {
                status = .off
            } else {
                status = finished ? .notWired : .settingUp
            }
            found.append(Row(id: i.id, name: i.name, status: status))
        }
        return (found, missing)
    }

    /// The line under the list.
    static func footnote(found: [Row], missing: [String], sandbox: Bool) -> String {
        if sandbox {
            return "This copy runs on a state folder of its own, so it wires no agent."
        }
        if found.isEmpty {
            return "No supported agent found yet. Install Claude Code, Codex, Gemini CLI or another "
                + "one and relaunch AgentBar; Settings ▸ Diagnostics shows what it looked for."
        }
        var s = "Sessions that were already open started before the hooks; new ones show up."
        if !missing.isEmpty {
            s += " Not on this Mac: " + missing.joined(separator: ", ") + "."
        }
        return s
    }
}

/// Page 4: one sentence each, and where it lives. Every place named here is checked
/// against the code it names (see `WelcomeTourTests`): a menu row's title, a Settings
/// page, a footer button.
enum WelcomeFeatures {
    struct Row: Equatable {
        let title: String
        let sentence: String
        let place: String
        /// The Settings page a button beside the row opens, when there is one. A click
        /// opening Settings is all it does.
        let settings: SettingsWindow.Page?
    }

    static let rows: [Row] = [
        Row(title: "Your Day",
            sentence: "Your day, week or month with your agents, on one card to keep or share.",
            place: "AgentBar's menu ▸ Your Day…", settings: nil),
        Row(title: "Rules",
            sentence: "Write down answers you would give anyway. New rules only watch until you trust them.",
            place: "Settings ▸ Rules", settings: .rules),
        Row(title: "AgentBar on your iPhone",
            sentence: "See, answer and stop your agents while you are away from the Mac. Off until you turn it on.",
            place: "Settings ▸ iPhone App", settings: .phoneApp),
        Row(title: "Keep Mac Awake",
            sentence: "Keep the Mac from sleeping while agents work, for a while or until you say.",
            place: "The cup in the island's footer, or the menu", settings: .keepAwake),
        Row(title: "Protection",
            sentence: "Rewind points, tripwires and decoys that stop every agent when something reaches too far.",
            place: "Settings ▸ Protection", settings: .protection),
        Row(title: "Replay, Rewind and details",
            sentence: "Watch a session's last turn again, put its project back, or read it at length.",
            place: "Right-click a session in the island", settings: nil),
    ]
}

/// Page 3's Stop and Rewind demos. Made up and kept in memory only, the way
/// `DemoApproval` keeps its request: no file is read or written, `PauseSwitch` is
/// never asked, and no snapshot engine is run. Ending a demo forgets it.
final class TourDemo {
    enum Kind: Equatable { case stop, rewind }

    private(set) var active: Kind?
    /// What the stopped island shows: one made-up agent, stopped from here just now.
    private(set) var stopState = PauseSwitch.State()
    /// Which made-up point is chosen, and whether the held button went through.
    private(set) var chosenPoint = 0
    private(set) var rewound = false

    /// Told whenever something changed, so the stage redraws.
    var onChange: () -> Void = {}

    static let project = "Try AgentBar"

    // MARK: Stop

    func stop(now: Date = Date()) {
        active = .stop
        rewound = false
        stopState = Self.stoppedState(now: now)
        onChange()
    }

    /// The held **resume**: the demo ends. Nothing was stopped, so nothing resumes.
    func resume() {
        guard active == .stop else { return }
        active = nil
        stopState = PauseSwitch.State()
        onChange()
    }

    static func stoppedState(now: Date) -> PauseSwitch.State {
        PauseSwitch.State(paused: true, since: now, frozen: 0, via: "demo")
    }

    // MARK: Rewind

    func showRewind() {
        active = .rewind
        rewound = false
        chosenPoint = Self.defaultPoint
        onChange()
    }

    func choose(_ index: Int, points: Int = TourDemo.pointCount) {
        guard active == .rewind, (0..<points).contains(index), !rewound else { return }
        chosenPoint = index
        onChange()
    }

    /// The held **rewind**: says what it would have done. No file moves.
    func commitRewind() {
        guard active == .rewind, !rewound else { return }
        rewound = true
        onChange()
    }

    func end() {
        guard active != nil else { return }
        active = nil
        rewound = false
        stopState = PauseSwitch.State()
        onChange()
    }

    static let pointCount = 5
    /// The newest "Turn started": the natural "undo what this turn did".
    static let defaultPoint = 3

    /// Five points over the last forty minutes, oldest first — what the Rewind page's
    /// line holds, made up.
    static func points(now: Date) -> [Rewind.Point] {
        let made: [(ago: TimeInterval, reason: String, cmd: String, files: Int, added: Int, removed: Int)] = [
            (41 * 60, "turn", "", 2, 40, 6),
            (33 * 60, "pre-shell", "sed -i '' 's/v1/v2/' api.ts", 1, 3, 3),
            (19 * 60, "turn", "", 3, 120, 18),
            (11 * 60, "turn", "", 4, 210, 64),
            (3 * 60, "pre-shell", "rm -rf build", 6, 0, 300),
        ]
        return made.enumerated().map { i, p in
            Rewind.Point(id: "demo-\(i)", date: now.addingTimeInterval(-p.ago), reason: p.reason,
                         session: "agentbar-demo", agent: "claude", cmd: p.cmd,
                         files: p.files, added: p.added, removed: p.removed)
        }
    }

    /// What going back to point `index` would do, in the Rewind page's words.
    static func summary(index: Int, rewound: Bool) -> String {
        let later = max(0, pointCount - 1 - index)
        let files = 2 + later * 2
        if rewound {
            return "Rewound · \(files) files. That is all a rewind takes; this one was a demo, "
                + "so no file moved."
        }
        if later == 0 {
            return "Going back puts back the \(files) files the last command was about to delete."
        }
        return "Going back puts back \(files) files and removes 1 added since. "
            + "Your work as it is now is saved first, so it can be undone."
    }
}

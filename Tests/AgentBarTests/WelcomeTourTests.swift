import AppKit
import Testing
@testable import AgentBar

/// The welcome window's four pages: their order and buttons, what the agents page
/// says, where the "what else" rows send people, and that the Stop and Rewind demos
/// touch nothing real.
@MainActor
@Suite(.serialized) struct WelcomeTourTests {
    // MARK: Pages

    @Test func thePagesComeInOrderAndEndOnDone() {
        #expect(WelcomePage.allCases == [.appearance, .agents, .tryIt, .more])
        #expect(WelcomePage.allCases.map(\.indicator) == ["1 of 4", "2 of 4", "3 of 4", "4 of 4"])
        #expect(WelcomePage.allCases.map(\.primaryTitle) == ["Next", "Next", "Next", "Done"])
        // Skip closes from every page but the last, where Done already does.
        #expect(WelcomePage.allCases.map(\.showsSkip) == [true, true, true, false])
        for p in WelcomePage.allCases {
            #expect(!p.title.hasSuffix("."), "\(p.title)")
            #expect(!p.blurb.isEmpty)
        }
    }

    @Test func nextAndBackStayInBounds() {
        var p = WelcomePage.appearance
        #expect(p.retreated() == .appearance)   // Back on the first page stays put
        var seen = [p]
        while let next = p.advanced() { p = next; seen.append(p) }
        #expect(seen == WelcomePage.allCases)
        #expect(p.advanced() == nil)            // Done closes
        #expect(p.retreated() == .tryIt)
        #expect(WelcomePage.appearance.isFirst && !WelcomePage.agents.isFirst)
        #expect(WelcomePage.more.isLast && !WelcomePage.tryIt.isLast)
    }

    /// Shown once on a fresh install, then only on request — unchanged by the pages.
    @Test func shownOnceIsUnchanged() {
        let name = "welcome-tour-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        #expect(WelcomeWindow.showsOnLaunch(arguments: ["AgentBar"], defaults: d))
        d.set(true, forKey: "welcomeShownOnce")
        #expect(!WelcomeWindow.showsOnLaunch(arguments: ["AgentBar"], defaults: d))
        d.set(true, forKey: "showWelcomeOnLaunch")
        #expect(WelcomeWindow.showsOnLaunch(arguments: ["AgentBar"], defaults: d))
        #expect(!WelcomeWindow.showsOnLaunch(arguments: ["AgentBar", "--background"], defaults: d))
    }

    // MARK: Agents

    private let integrations: [(id: String, name: String)] = [
        ("claude", "Claude Code"), ("codex", "Codex CLI"), ("cursor", "Cursor CLI"),
        ("gemini", "Gemini CLI"), ("claude-mod", "Claude Code mod"),
    ]

    @Test func theAgentsPageSaysWhatIsWiredAndWhatIsNot() {
        let r = WelcomeAgents.rows(integrations: integrations,
                                   present: ["claude", "codex", "cursor", "claude-mod"],
                                   off: ["cursor", "claude-mod"], wired: ["claude"], finished: true,
                                   skip: ["claude-mod"])
        #expect(r.found.map(\.id) == ["claude", "codex", "cursor"])
        #expect(r.found.map(\.status) == [.wired, .notWired, .off])
        #expect(r.found.map(\.offersWire) == [false, true, true])
        #expect(r.missing == ["Gemini CLI"])
        // Before the install pass reports, nothing is called unwired.
        let early = WelcomeAgents.rows(integrations: integrations, present: ["claude", "codex"],
                                       off: [], wired: [], finished: false, skip: ["claude-mod"])
        #expect(early.found.map(\.status) == [.settingUp, .settingUp])
        // A sandbox wires nothing, so it neither claims a wiring nor offers one.
        let sandbox = WelcomeAgents.rows(integrations: integrations, present: ["claude", "codex"],
                                         off: ["codex"], wired: [], finished: true, sandbox: true,
                                         skip: ["claude-mod"])
        #expect(sandbox.found.map(\.status) == [.found, .found])
        #expect(!sandbox.found.contains { $0.offersWire })
        #expect(!early.found.contains { $0.offersWire })
    }

    @Test func theModIsNotAnAgentOnDayOne() {
        let r = WelcomeAgents.rows(integrations: integrations, present: ["claude", "claude-mod"],
                                   off: [], wired: [], finished: true)
        #expect(!r.found.map(\.id).contains("claude-mod"))
        #expect(!r.missing.contains("Claude Code mod"))
    }

    @Test func theFootnoteIsHonestAboutASandboxAndAnEmptyMac() {
        #expect(WelcomeAgents.footnote(found: [], missing: [], sandbox: true).contains("wires no agent"))
        #expect(WelcomeAgents.footnote(found: [], missing: ["Codex CLI"], sandbox: false)
            .hasPrefix("No supported agent found yet."))
        let one = [WelcomeAgents.Row(id: "claude", name: "Claude Code", status: .wired)]
        #expect(WelcomeAgents.footnote(found: one, missing: ["Codex CLI", "Gemini CLI"], sandbox: false)
            .hasSuffix("Not on this Mac: Codex CLI, Gemini CLI."))
    }

    // MARK: What else

    /// Every place named on page 4 is checked against the thing it names.
    @Test func theWhatElseRowsPointAtRealPlaces() throws {
        let rows = WelcomeFeatures.rows
        #expect(rows.count == 6)
        for r in rows {
            #expect(r.sentence.hasSuffix("."), "\(r.title)")
            #expect(!r.title.hasSuffix("."))
            if r.place.hasPrefix("Settings ▸ ") {
                #expect(r.settings?.title == String(r.place.dropFirst("Settings ▸ ".count)), "\(r.place)")
            }
        }
        let day = rows.first { $0.title == "Your Day" }!
        #expect(day.place.hasSuffix(MenuBuilder.yourDayRow().title))
        #expect(rows.first { $0.title == "Keep Mac Awake" }?.settings == .keepAwake)
        // The right-click row: Replay, Rewind and Session Details are each on a row's menu.
        let withCwd = try #require(session(cwd: "/tmp/p"))
        #expect(RewindMenu.shared.item(for: withCwd)?.title == "Rewind…")
        #expect(SessionMenu.adding(to: nil, for: withCwd)?.items.contains { $0.title == "Session Details…" } == true)
    }

    /// A local session with a working directory, through the real decoder.
    private func session(cwd: String) -> Session? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("welcome-tour-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("tour-session.json")
        let obj: [String: Any] = ["agent": "claude", "state": "done", "started": true,
                                  "ts": Int(Date().timeIntervalSince1970), "project": "p", "cwd": cwd,
                                  "sessionId": "tour-session"]
        guard let data = try? JSONSerialization.data(withJSONObject: obj), (try? data.write(to: url)) != nil
        else { return nil }
        return Session(fileURL: url)
    }

    // MARK: Demos

    /// What the demos could touch if they were real: the stop file, the snapshot
    /// store, and the live switch.
    private func realState() -> (paused: Bool, snapshots: [String], switchPaused: Bool) {
        let fm = FileManager.default
        let snaps = (try? fm.contentsOfDirectory(atPath: AgentBarHome.url("snapshots", isDirectory: true).path)) ?? []
        return (fm.fileExists(atPath: AgentBarHome.url("paused").path), snaps.sorted(),
                PauseSwitch.shared.isPaused)
    }

    @Test func theStopDemoTouchesNothingReal() {
        let before = realState()
        let demo = TourDemo()
        var changes = 0
        demo.onChange = { changes += 1 }
        demo.stop()
        #expect(demo.active == .stop)
        #expect(demo.stopState.paused)
        // Says it is a stop, not a tripwire.
        #expect(PauseSwitch.detail(demo.stopState).hasPrefix("Every tool call is refused"))
        #expect(realState() == before)
        demo.resume()
        #expect(demo.active == nil && !demo.stopState.paused)
        #expect(realState() == before)
        #expect(changes == 2)
    }

    @Test func theRewindDemoTouchesNothingReal() {
        let before = realState()
        let demo = TourDemo()
        demo.showRewind()
        #expect(demo.chosenPoint == TourDemo.defaultPoint)
        demo.choose(99)                        // out of range: ignored
        #expect(demo.chosenPoint == TourDemo.defaultPoint)
        demo.choose(1)
        #expect(demo.chosenPoint == 1)
        demo.commitRewind()
        #expect(demo.rewound)
        demo.choose(2)                         // after the hold, the point stays
        #expect(demo.chosenPoint == 1)
        #expect(TourDemo.summary(index: 1, rewound: true).contains("no file moved"))
        demo.end()
        #expect(demo.active == nil)
        #expect(realState() == before)
    }

    @Test func theMadeUpPointsReadLikeRealOnes() {
        let now = Date()
        let pts = TourDemo.points(now: now)
        #expect(pts.count == TourDemo.pointCount)
        #expect(zip(pts, pts.dropFirst()).allSatisfy { $0.date < $1.date })   // oldest first
        #expect(pts[TourDemo.defaultPoint].reason == "turn")
        #expect(pts.allSatisfy { $0.date <= now })
    }

    // MARK: Layout

    /// Every page clears a 13-inch display (900 points less a menu bar and a Dock).
    @Test(arguments: WelcomePage.allCases)
    func everyPageFitsASmallDisplay(_ page: WelcomePage) throws {
        _ = NSApplication.shared
        let image = try #require(WelcomeWindow.shared.renderPage(page))
        #expect(image.size.height <= 750, "\(page): \(image.size.height)")
        #expect(image.size.width == 520)
    }
}

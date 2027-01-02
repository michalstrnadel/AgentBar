import Cocoa
import UserNotifications

// AgentBar — menu bar status for AI coding agents.
// Copyright (c) 2026 Michal Strnadel. MIT licensed.

// The same binary under its other name holds a background session, or shows one in a
// terminal (`DeskTool`). Before anything of the app: it must never be a second copy.
if let code = DeskTool.run(CommandLine.arguments) { exit(code) }

/// App wiring. Owns the two stores and the mascot so every surface reads one poll
/// and one animation timer, then fans each change out to whichever surfaces the
/// chosen presentation has on screen.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = SessionStore()
    private let requestStore = RequestStore()
    private let mascot = MascotDriver()
    /// AgentBar's own face, shown by both surfaces while no agent works or waits.
    private let character = CharacterDriver()
    /// What AgentBar does, as the character's face (`CharacterCues`): it reacts, never acts.
    private var cues: CharacterCues?
    private let history = HistoryStore()

    private lazy var controller = StatusItemController(store: store, requestStore: requestStore,
                                                       mascot: mascot, character: character)
    /// One per place the island sits (`IslandPlacement.chosen`), in that order; none
    /// while the menu bar is the whole surface.
    private var islands: [IslandController] = []
    private let antigravityWatcher = AntigravityWatcher()
    private let coworkWatcher = CoworkWatcher()

    private var sessions: [Session] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // First, before any surface exists: an update staged before the last quit
        // installs now, while a relaunch is invisible. True means we are leaving.
        if UpdateChecker.shared.resumeAtLaunch() { return }
        // Which release notes are unread, worked out before anything is drawn so
        // the menu and Settings agree from the first frame. Announces nothing.
        ReleaseNotes.noteLaunch(current: AppMenuModel.appVersion,
                                existingInstall: ReleaseNotes.looksLikeExistingInstall(),
                                releases: ReleaseNotes.bundled)
        NtfyGone.shared.clear()
        // What a quiet moment is measured against, from the live stores.
        UpdateChecker.shared.pendingRequests = { [weak self] in self?.requestStore.requests.count ?? 1 }
        UpdateChecker.shared.waitingSessions = { [weak self] in
            self?.sessions.filter { $0.state.waitsOnHuman }.count ?? 1
        }
        AgentActions.currentSessions = { [weak self] in self?.sessions ?? [] }
        WrapWindow.shared.moreItems = { ReplayMenu.shared.items(for: $0) + [MenuBuilder.awayReportRow()] }
        // When the person last left the Mac, for the report's "Since you left".
        AwaySpans.shared.start()

        URLCommands.sessions = { [weak self] in self?.sessions ?? [] }
        store.onChange = { [weak self] sessions in
            guard let self else { return }
            self.sessions = sessions
            // A link that launched the app waited for this: before the first poll
            // there is no session for `agentbar://focus` to find.
            defer { URLCommands.storesReady() }
            self.mascot.update(sessions: DemoApproval.shared.merged(sessions), systemColor: IconColor.system)
            self.character.update(sessions: DemoApproval.shared.merged(sessions))
            LookingAt.shared.update(sessions)
            SessionTimeline.shared.observe(sessions)
            ContextTrend.shared.observe(sessions)
            SoundCenter.shared.observe(sessions)
            // Takes the git baseline a session's record is later measured against.
            // A session that appears and ends inside one tick gets none, which is
            // correct: there is no span there to measure.
            WorkDiff.shared.observe(sessions)
            self.history.observe(sessions)
            Notifier.shared.observe(sessions)
            BurnWire.shared.observe(sessions)
            UsageAttribution.shared.observe(sessions)
            // The real sessions, before any demo is merged: a made-up request must
            // never hold the Mac awake.
            KeepAwake.shared.observe(sessions)
            // Which row is which background session, before anything asks.
            Desks.shared.observe(sessions, self.requestStore.requests)
            // Then what the person lined up: something may be over, and the next may go.
            TaskQueue.shared.observe()
            PhoneHub.shared.changed()
            // Which dev servers the sessions started; scans only while there are any.
            AgentPortsCache.shared.observe(sessions)
            // The real sessions too: a widget is a glance at what is actually waiting.
            WidgetFeedWriter.shared.sessionsChanged(sessions)
            self.controller.apply(DemoApproval.shared.merged(sessions))
            let requests = DemoApproval.shared.merged(self.requestStore.requests)
            self.islands.forEach { $0.apply(sessions: DemoApproval.shared.merged(sessions), requests: requests) }
        }
        // "Try an approval": the demo reaches the surfaces and nothing else — not
        // the history, the ledger or the notifications above (`DemoApproval`).
        DemoApproval.shared.onChange = { [weak self] in
            guard let self else { return }
            let sessions = DemoApproval.shared.merged(self.sessions)
            self.mascot.update(sessions: sessions, systemColor: IconColor.system)
            self.character.update(sessions: sessions)
            self.controller.apply(sessions)
            self.controller.requestsChanged()
            let requests = DemoApproval.shared.merged(self.requestStore.requests)
            self.islands.forEach { $0.apply(sessions: sessions, requests: requests) }
        }
        // The launcher reads the same poll every other surface does, rather than
        // going to disk for a session list of its own.
        LauncherPanel.sessions = { [weak self] in self?.sessions ?? [] }
        LauncherPanel.requests = { [weak self] in self?.requestStore.requests ?? [] }
        AgentPortsCache.shared.sessions = { [weak self] in self?.sessions ?? [] }
        AgentPortsCache.shared.start()
        TodayStripView.onChange = { [weak self] in
            self?.islands.forEach { $0.settingsChanged() }
        }
        IconColor.onChange = { [weak self] system in
            guard let self else { return }
            self.mascot.update(sessions: self.sessions, systemColor: system)
        }
        // The character's colour: the same repaint, which redraws whichever mark is up.
        CharacterColor.onChange = { [weak self] in
            guard let self else { return }
            self.mascot.update(sessions: self.sessions, systemColor: IconColor.system)
            self.islands.forEach { $0.conductorRecolour() }
        }
        // Before a pending request reaches any surface: a rule the human wrote may
        // already have an answer for it. The store publishes what is left, so a
        // rule-answered request never flashes on screen as a question nobody asked.
        requestStore.answeredElsewhere = { [weak self] request in
            RuleEngine.shared.handle(request,
                                     session: self?.sessions.first { $0.id == request.sessionId })
        }
        requestStore.onChange = { [weak self] in
            guard let self else { return }
            self.controller.requestsChanged()
            Notifier.shared.requestsChanged(self.requestStore.requests, sessions: self.sessions)
            Desks.shared.observe(self.sessions, self.requestStore.requests)
            PhoneHub.shared.changed()
            let requests = DemoApproval.shared.merged(self.requestStore.requests)
            self.islands.forEach { $0.apply(sessions: DemoApproval.shared.merged(self.sessions), requests: requests) }
        }

        // Before anything can be posted: the delegate is what receives button taps,
        // and it must be in place from launch even with notifications switched off —
        // a banner can outlive the setting that created it. Asks for nothing.
        Notifier.shared.requests = { [weak self] in self?.requestStore.requests ?? [] }
        Notifier.shared.sessions = { [weak self] in self?.sessions ?? [] }
        Notifier.shared.start()
        // The real requests only: the demo must never reach a phone.
        PhoneHub.shared.requests = { [weak self] in self?.requestStore.requests ?? [] }
        PhoneHub.shared.sessions = { [weak self] in self?.sessions ?? [] }
        // The iPhone in the footer goes with the first pairing and comes back with the last one's end.
        PhoneInvite.onChange = { [weak self] in self?.islands.forEach { $0.usageChanged() } }
        PhoneHub.shared.start()
        // `agentbar show`: kept and offered, never opened. And an end to whatever a crash left shared.
        ShowInbox.shared.start()
        PageShare.shared.start()
        // The background sessions that ran on while AgentBar was gone.
        Desks.shared.onChange = { PhoneHub.shared.changed() }
        Desks.shared.start()
        // The tasks lined up for the agents, after the sessions they may already run in.
        TaskQueue.shared.onChange = { PhoneHub.shared.changed() }
        TaskQueue.shared.start()
        // One-use computers: closes what outlived its use, and answers `agentbar computer`.
        Computers.shared.onChange = { [weak self] in
            self?.controller.computersChanged()
            ComputerSettings.shared.reload()
            PhoneHub.shared.changed()
        }
        ComputerSettings.shared.begin()

        // Keep Mac Awake reaches both surfaces the way a setting does.
        KeepAwake.shared.onChange = { [weak self] in
            guard let self else { return }
            self.controller.settingsChanged()
            self.islands.forEach { $0.usageChanged() }
            SettingsWindow.shared.refreshIfVisible()
            self.cues?.keepAwakeChanged()
            PhoneHub.shared.changed()
        }
        KeepAwake.shared.start()

        controller.start()
        LookingAt.shared.start()
        store.start()
        requestStore.start()
        SoundCenter.shared.start()
        // Rewind: facts from hooks and the CLI sealed into the ledger, and the daily
        // prune of old points. Neither shows anything.
        EventsIngest.shared.start()
        HookTamper.startWatching()
        RewindHousekeeping.start()
        PauseSwitch.shared.start()
        UsageCenter.shared.onChange = { [weak self] in
            self?.islands.forEach { $0.usageChanged() } // re-render the footer's usage line
            Notifier.shared.usageChanged(UsageCenter.shared.readings)
            PhoneHub.shared.push.usageChanged(UsageCenter.shared.readings)
            NotificationCenter.default.post(name: UsagePane.changed, object: nil)
            WidgetFeedWriter.shared.usageChanged()
        }
        ProviderStatus.shared.onChange = {
            NotificationCenter.default.post(name: UsagePane.changed, object: nil)
        }
        ProviderStatus.shared.sync()
        UsageCenter.shared.start()
        cues = CharacterCues(driver: character)
        // What the logs say was spent, day by day. Local files only; the first pass
        // reads weeks of transcripts on a background queue and is remembered.
        CostLedger.shared.onChange = {
            NotificationCenter.default.post(name: UsagePane.changed, object: nil)
            WidgetFeedWriter.shared.costChanged()
        }
        CostLedger.shared.start()
        // The desktop widgets' one file. Shows nothing by itself: a widget is there
        // only if the person added it.
        WidgetFeedWriter.shared.start()

        // Settings changes fan out from here — the surfaces never reach into
        // each other. (One closure, single-assignment: this is the only owner.)
        SettingsWindow.shared.onChange = { [weak self] in
            guard let self else { return }
            self.controller.settingsChanged()
            self.islands.forEach { $0.settingsChanged() }
        }

        HookInstaller.onFinish = {
            WelcomeWindow.shared.refreshWired()
            // Only now: running the checks before the installer has finished would
            // report a machine as unwired while the install that wires it is still
            // in flight.
            Diagnostics.runInBackground()
        }
        Diagnostics.onVerdict = { [weak self] in self?.controller.apply(self?.sessions ?? []) }
        HookInstaller.installIfNeeded()
        // Off the main queue: it reads and may rewrite a file that has had a month
        // to grow, and nothing on screen is waiting for it.
        // The ledger's seal key is loaded here, before the prune that re-seals what
        // it keeps, and never on the approval path (`LedgerSeal`). The check after
        // it leaves its verdict for `agentbar ledger verify`, which has no key.
        DispatchQueue.global(qos: .utility).async {
            LedgerSeal.shared.warm()
            // The year's day lines first, from the journals the prune is about to
            // shorten (`DayLog`).
            CommitLog.refresh(days: DayLog.refresh())
            HistoryStore.prune()
            DecisionLedger.prune()
            Archive.trim()
            LedgerSeal.shared.verifyAndRecord(url: DecisionLedger.fileURL)
            // Last, since it may read for minutes: the days from before AgentBar.
            if PastWork.bringIn() { CommitLog.refresh(days: DayLog.read()) }
        }
        // And again every six hours: a menu bar app runs for weeks, and the Claude
        // Code mod writes a ledger row per tool call, so the ceilings only held
        // across a restart.
        Timer.scheduledTimer(withTimeInterval: 6 * 3_600, repeats: true) { _ in
            DispatchQueue.global(qos: .utility).async {
                CommitLog.refresh(days: DayLog.refresh())
                HistoryStore.prune()
                DecisionLedger.prune()
                Archive.trim()
                LedgerSeal.shared.verifyAndRecord(url: DecisionLedger.fileURL)
            }
        }
        antigravityWatcher.start()
        coworkWatcher.start()

        Presentation.onChange = { [weak self] in self?.applyPresentation() }
        // Pinning the island to another display moves it now, not next launch.
        IslandScreen.onChange = { [weak self] in self?.applyPresentation() }
        IslandPlacement.onChange = { [weak self] in self?.applyPresentation() }
        applyPresentation()

        if WelcomeWindow.showsOnLaunch() {
            WelcomeWindow.shared.show(firstRun: true)
            WelcomeWindow.markShownOnce()
        }
        // Layout work on Settings otherwise means clicking through the menu bar on
        // every rebuild, which is how a window ships unlooked-at. CONTRIBUTING lists
        // it next to islandExpandDebug.
        if UserDefaults.standard.bool(forKey: "settingsOnLaunchDebug") {
            // `settingsPageDebug` names the page (`SettingsWindow.Page`'s raw value).
            let page = UserDefaults.standard.string(forKey: "settingsPageDebug")
                .flatMap(SettingsWindow.Page.init(rawValue:))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { SettingsWindow.shared.show(page: page) }
        }
        // Same reason, for the launcher: it is a panel that closes the instant it
        // loses focus, which is exactly what happens when you go to look at it.
        if UserDefaults.standard.bool(forKey: "launcherOnLaunchDebug") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { LauncherPanel.shared.show() }
        }
    }

    /// `agentbar://` links, from Shortcuts, Raycast, a script — or any web page,
    /// which is why everything a link can do is decided in `URLCommands` and none
    /// of it answers, writes or runs anything. AppKit routes the `kAEGetURL` event
    /// here once `CFBundleURLTypes` declares the scheme (see `Scripts/build.sh`),
    /// including the one that launched the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        URLCommands.handle(urls)
    }

    /// Only ever from iCloud, for the mailbox (`PhoneMail`): it says that something came, and
    /// nothing in it is read but which zone. What another Mac left for the iPhone is told to every
    /// device of the account, this one too, where nobody asked for it: taken off again.
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        if let zone = CloudMail.zone(in: userInfo), LinkCloud.isNotes(zone) {
            let c = UNUserNotificationCenter.current()
            c.getDeliveredNotifications { all in
                c.removeDeliveredNotifications(withIdentifiers: all.filter { CloudMail.zone(in: $0.request.content.userInfo) == zone }.map(\.request.identifier))
            }
            return
        }
        PhoneHub.shared.mail.pushed()
    }

    private func applyPresentation() {
        controller.applyPresentation()
        let wanted = Presentation.current.showsIsland ? IslandPlacement.chosen : []
        guard wanted != islands.map(\.placement) else { return }
        // One that stays is left alone: ticking a second place must not close the first.
        for gone in islands where !wanted.contains(gone.placement) { gone.stop() }
        let sessions = DemoApproval.shared.merged(self.sessions)
        let requests = DemoApproval.shared.merged(requestStore.requests)
        islands = wanted.map { place in
            if let running = islands.first(where: { $0.placement == place }) { return running }
            let island = IslandController(mascot: mascot, placement: place, character: character)
            island.start()
            island.apply(sessions: sessions, requests: requests)
            return island
        }
        controller.openQueue = islands.isEmpty ? nil : { [weak self] file in
            self?.islands.first?.beginQueue(selecting: file)
        }
    }
}

// The recap, every slide as a still and the share cards, drawn to files. `--demo`
// draws the made-up day in `WrapDemo`; otherwise this Mac's own history.
// `--frames` also writes mid-animation frames, for checking the motion; `--receipt`
// the Trust Receipt and its shared twin. `week` or `month` picks the range.
if let i = CommandLine.arguments.firstIndex(of: "--render-wrap"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    let args = CommandLine.arguments
    let range: DayWrap.Range = args.contains("month") ? .month : args.contains("week") ? .week : .today
    exit(WrapExport.renderForVerification(to: URL(fileURLWithPath: args[i + 1]), range: range,
                                          demo: args.contains("--demo"),
                                          frames: args.contains("--frames"),
                                          video: args.contains("--video"),
                                          receipt: args.contains("--receipt")) ? 0 : 1)
}

// AgentBar Wrapped: every slide as a still, the summary card, the Agent Arena card,
// and with --video the GIF and the MP4. `--demo` draws the made-up year in
// `WrapDemo` (what the README shows); otherwise this Mac's own, without project
// names — which brings `days.jsonl` up to date, so run it under AGENTBAR_HOME.
if let i = CommandLine.arguments.firstIndex(of: "--render-wrapped"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    exit(WrappedExport.renderForVerification(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]),
                                             demo: CommandLine.arguments.contains("--demo"),
                                             video: CommandLine.arguments.contains("--video")) ? 0 : 1)
}

// A replay of a made-up turn: frames, both shapes, a GIF (and an MP4 with
// --video), and the window's replay pane. Offscreen; only --demo exists, since a
// real turn's words are not something to leave in a folder by accident.
if let i = CommandLine.arguments.firstIndex(of: "--render-replay"),
   CommandLine.arguments.indices.contains(i + 1), CommandLine.arguments.contains("--demo") {
    _ = NSApplication.shared
    exit(ReplayExport.renderForVerification(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]),
                                            video: CommandLine.arguments.contains("--video")) ? 0 : 1)
}

// Silent verification of the synthesized cues (offline render, writes WAVs and
// asserts audibility/headroom). MUST run before the kill-other-copies loop below,
// or checking the sounds would terminate the user's live AgentBar.
if let i = CommandLine.arguments.firstIndex(of: "--render-sounds"),
   CommandLine.arguments.indices.contains(i + 1) {
    exit(SoundCenter.renderAllForVerification(
        to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
}

// The same idea for the one drawn surface in the menu: render the usage meters to
// a PNG so they can be looked at without opening a menu and losing it to the
// screenshot. See UsageMeterView.renderForVerification.
if let i = CommandLine.arguments.firstIndex(of: "--render-usage"),
   CommandLine.arguments.indices.contains(i + 1) {
    exit(UsageMeterView.renderForVerification(
        to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
}

// Session rows as the menu draws them, every state, light and dark. See
// SessionRowView.renderForVerification.
if let i = CommandLine.arguments.firstIndex(of: "--render-break-game"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    exit(BreakGameView.renderForVerification(
        to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-hunt-game"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    exit(HuntGameView.renderForVerification(
        to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-dirt-loop"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    exit(DirtLoopView.renderForVerification(
        to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
}

// The edge island, every stage on both sides and its motion frame by frame, over a
// light and a dark window. See EdgeRender.
if let i = CommandLine.arguments.firstIndex(of: "--render-edge"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    exit(EdgeRender.renderForVerification(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-menu-rows"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    exit(SessionRowView.renderForVerification(
        to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) ? 0 : 1)
}

// The settings sheet as a picture, every section at once. See
// SettingsWindow.renderForVerification.
if let i = CommandLine.arguments.firstIndex(of: "--render-settings"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    // A page name after the path renders that one page at its true size; the
    // six-up sheet is for the overview and too small to read a caption in.
    if CommandLine.arguments.indices.contains(i + 2),
       let page = SettingsWindow.Page.named(CommandLine.arguments[i + 2]) {
        exit(SettingsWindow.shared.renderPageForVerification(page, to: url) ? 0 : 1)
    }
    exit(SettingsWindow.shared.renderForVerification(to: url) ? 0 : 1)
}

// The rule sheet, drawn to a file. Same purpose as --render-settings: the things
// that can be wrong about that window are its layout and its wording.
if let i = CommandLine.arguments.firstIndex(of: "--render-rule-sheet"),
   CommandLine.arguments.indices.contains(i + 1) {
    _ = NSApplication.shared
    let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    var prefill = RuleSheet.Prefill(
        decision: "allow", shape: "bash:git push",
        cwd: FileManager.default.currentDirectoryPath,
        display: "Bash: git push origin main")
    if CommandLine.arguments.indices.contains(i + 2) { prefill.shape = CommandLine.arguments[i + 2] }
    let trying = CommandLine.arguments.indices.contains(i + 3) ? CommandLine.arguments[i + 3] : ""
    exit(RuleSheet.renderForVerification(to: url, prefill: prefill, trying: trying) ? 0 : 1)
}

// Whether Claude's quota can be read at all, in one line, without the menu and
// without the app running: the same call the timer makes, the same status
// sentence Settings shows. It has to be the *bundle's* binary to mean anything —
// macOS decides Keychain access on the code signature, so
// `/Applications/AgentBar.app/Contents/MacOS/AgentBar --quota-status` answers for
// the installed app and a bare `.build/debug/AgentBar` answers only for itself.
// Prints no token, ever; there is nothing here that could.
if CommandLine.arguments.contains("--quota-status") {
    let was = ClaudeQuota.enabled
    ClaudeQuota.enabled = true
    let done = DispatchSemaphore(value: 0)
    ClaudeQuota.shared.checkNow { }
    // The fetch is asynchronous and this process has nothing else to do; poll the
    // status until it stops saying "asking", or give up out loud.
    DispatchQueue.global().async {
        for _ in 0..<40 {
            if case .asking = ClaudeQuota.shared.status { Thread.sleep(forTimeInterval: 0.5) }
            else { break }
        }
        done.signal()
    }
    done.wait()
    let status = ClaudeQuota.shared.status
    print(ClaudeQuota.sentence(for: status))
    for line in ClaudeQuota.candidates() { print("  " + line) }
    if let snap = ClaudeQuota.shared.latest() {
        for w in snap.windows {
            print("  \(w.name): \(Int(w.usedPercent.rounded()))% used, \(UsageCenter.short(w))")
        }
    }
    ClaudeQuota.enabled = was
    if case .ok = status { exit(0) }
    exit(1)
}

// Two copies running at once — a dev build next to the /Applications install —
// fight over the same island: each draws its own panel in the same spot and
// whichever window is stacked on top wins, so fixes appear and disappear at
// random. The copy the user just launched is the one they mean; every other
// running AgentBar is told to quit. One exception: hooks auto-launch the app by
// bundle ID, which LaunchServices may resolve to an OLDER installed copy — that
// stale launch must bow out instead of stomping the newer running one (and
// downgrading the installed hook scripts with it). A sandbox (`AgentBarHome`)
// stays out of it both ways: it exists to run next to the installed copy.
if let bundleID = Bundle.main.bundleIdentifier, !AgentBarHome.isSandbox {
    let me = ProcessInfo.processInfo.processIdentifier
    let myVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    for other in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        where other.processIdentifier != me {
        let otherVersion = other.bundleURL
            .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
            ?? "0"
        if otherVersion.compare(myVersion, options: .numeric) == .orderedDescending {
            exit(0) // a newer copy is already running — it wins
        }
        other.terminate()
    }
}

// Before anything below writes a preference, while an empty domain still means a
// copy that has never run here (`MascotPersonality.Prefs`).
if let bundleID = Bundle.main.bundleIdentifier {
    let domain = UserDefaults.standard.persistentDomain(forName: bundleID)
    MascotPersonality.Prefs.seedForNewInstall(domain: domain)
    WelcomeWindow.seedForExistingInstall(domain: domain)
}

let app = NSApplication.shared
// Menu bar only: no dock icon. This is also the ONLY place that may say so —
// `LSUIElement` in Info.plist does the same job, but macOS then refuses
// notification authorization to the bundle outright: no prompt, and no entry in
// System Settings ▸ Notifications to turn on. Setting the policy here, before
// `run()`, keeps the icon away without making the app ineligible.
app.setActivationPolicy(.accessory)
KeyEquivalentsMenu.install()
let delegate = AppDelegate()
app.delegate = delegate
app.run()

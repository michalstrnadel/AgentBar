import Cocoa

/// The open panel's pinned footer: the quota meters, the optional day strip,
/// and the ⋯ button that opens the menu.
extension IslandController {
    /// In Island-only mode the menu bar mark is gone, so the panel carries the way
    /// into Settings, updates and Quit itself. The provider quota line rides
    /// along on the left — a glance, not a dashboard.
    func footer() -> NSView {
        let row = footerRow()
        guard let strip = todayStrip() else { return row }
        // A vertical pair rather than a taller single row: `setFooter` measures what
        // it is handed (`fittingSize`) and `contentHeight` already carries the result,
        // so the panel grows by exactly the strip and nothing else moves.
        let stack = NSStackView(views: [strip, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func todayStrip() -> TodayStripView? {
        // Both halves off unless asked for in Appearance — the panel's whole argument
        // is that it stays small, and the same numbers are a click away under ⋯ and in
        // `agentbar history`. See TodayStripView for why they switch on separately.
        guard TodayStripView.enabled else { todayStripCache = nil; return nil }
        let (summary, entries) = HistoryDigest.today(HistoryStore.cached())
        guard !summary.isEmpty else { todayStripCache = nil; return nil }
        let signature = TodayStripView.signature(summary, entries)
        if let cache = todayStripCache, cache.signature == signature {
            // A view can only live in one place: `setRows`/`setFooter` tear the old
            // hierarchy down, so the cached one has to be lifted out before reuse.
            cache.view.removeFromSuperview()
            return cache.view
        }
        let view = TodayStripView(summary: summary, entries: entries,
                                  width: Self.expandedWidth - IslandContentView.hPad * 2)
        todayStripCache = (signature, view)
        return view
    }

    /// Take a break, one click from the corner — beside ⋯, as quiet as it is. In the
    /// accent colour while a game is put aside, so the way back is visible.
    private func breakButton() -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: "gamecontroller",
                                        accessibilityDescription: "Take a break")!,
                         target: self, action: #selector(breakClicked(_:)))
        b.isBordered = false
        b.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        let resumable = breakGame != nil
        b.contentTintColor = resumable ? .controlAccentColor : NSColor.white.withAlphaComponent(0.55)
        b.toolTip = resumable
            ? (breakChoice ?? .spaceBugs).backTitle(score: breakGame?.score ?? 0)
            : "Take a break — Space Bugs, Bug Hunt, Dirt Loop or the Office, set aside the moment an agent needs you"
        b.setAccessibilityLabel(b.toolTip)
        return b
    }

    @objc func usageClicked() {
        // A control-click is the right-click: the menu, not the report as well.
        guard !NSEvent.modifierFlags.contains(.control) else { return }
        WrapWindow.shared.showUsage()
    }

    /// The meters' right-click: the details, the way the cup's right-click gives its modes.
    private func showUsageMenu(from view: NSView) {
        let menu = UsageMenu.make(readings: UsageCenter.shared.readings,
                                  buckets: CostLedger.shared.snapshot,
                                  trouble: ProviderStatus.shared.trouble,
                                  target: self, openReport: #selector(usageClicked))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    @objc func stopClicked(_ sender: Any?) {
        PauseSwitch.shared.stop()
    }

    /// Keep Mac Awake, one click from the corner like Take a break. The tooltip
    /// says what is happening and how to reach the other modes; whenever it will
    /// stop by itself, the time left counts down beside the cup.
    private func keepAwakeButton() -> NSView {
        let k = KeepAwake.shared
        let choice = KeepAwakePrefs.lastChoice().title(untilMinutes: KeepAwakePrefs.untilMinutes(),
                                                       customMinutes: KeepAwakePrefs.customMinutes())
        let hint = k.isOn
            ? "\(k.decision.reason) — click to stop · right-click or hold for options"
            : "Keep Mac awake \(choice.lowercased())"
              + " — click to start · right-click or hold for options"
        let b = KeepAwakeButton(on: k.isOn, paused: k.decision.paused != nil, toolTip: hint,
                                countdownTo: k.statusLine.endsAt)
        b.onClick = { KeepAwake.shared.toggle() }
        b.onMenu = { [weak self] view in self?.showKeepAwakeMenu(from: view) }
        return b
    }

    /// The same mode list the shared menu's "Keep Mac Awake ▸" shows, rendered
    /// from the same entries, so the two can never offer different modes.
    private func showKeepAwakeMenu(from view: NSView) {
        // No "Keep Mac Awake" header: the status row is one, and it counts.
        let menu = NSMenu()
        let entry = AppMenuModel.keepAwakeEntry(.current)
        for item in AppMenuRenderer.items(entry.children, target: self, action: Self.appMenuAction) {
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    @objc func phoneInviteClicked(_ sender: Any?) {
        // A control-click is the right-click: the menu, not Settings as well.
        guard !NSEvent.modifierFlags.contains(.control) else { return }
        SettingsWindow.shared.show(page: .phoneApp)
    }

    @objc func hidePhoneInvite(_ sender: Any?) { PhoneInvite.hide() }

    /// What it is drawn from comes in only for the tests.
    func footerRow(readings all: [UsageCenter.Reading] = UsageCenter.shared.readings,
                   screenshot: URL? = ScreenshotShelf.current(), phoneInvite: Bool = PhoneInvite.isShown) -> NSView {
        let dots = NSButton(title: "⋯", target: self, action: #selector(showMenu(_:)))
        dots.isBordered = false
        dots.font = .systemFont(ofSize: 15, weight: .semibold)
        dots.contentTintColor = NSColor.white.withAlphaComponent(0.55)
        dots.toolTip = "AgentBar menu — Today, Your Day, New task, Extras, Settings, updates, Quit"
        dots.setAccessibilityLabel("AgentBar menu")

        var views: [NSView] = []
        var meterView: NSView?
        // The same line the footer always spent on quota, drawn instead of
        // written: a meter reads at a glance and a sentence does not, and at this
        // size they cost the same height. The full numbers stay one tooltip and
        // one ⋯ away — which is also what makes it fair to show only the
        // providers actually in use here. See `UsageCenter.relevant`.
        let active = Set(sessions.compactMap { UsageCenter.provider(forAgent: $0.agentID) })
        let shown = UsageCenter.relevant(all, active: active,
                                         lastUsed: active.isEmpty ? lastUsedProvider() : nil)
        if let meters = UsageMeterView(readings: shown, style: .islandFooter,
                                       tooltipReadings: all) {
            meters.translatesAutoresizingMaskIntoConstraints = false
            meters.heightAnchor.constraint(equalToConstant: meters.frame.height).isActive = true
            // Exactly its own width, and the spacer takes the rest. Both used to
            // hug at the same priority, which left the solver free to decide
            // between them — and when it decided against the line, the line got
            // no width and the quota vanished off the island.
            meters.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            // It must never squeeze the ⋯ button out; it truncates instead.
            meters.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            // A click on the meters opens the report: the depth one click away.
            meters.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(usageClicked)))
            meters.onMenu = { [weak self] view in self?.showUsageMenu(from: view) }
            meterView = meters
        }
        // The meters sit in the slot that says what a glyph does while the pointer
        // is on it; the slot also takes the room the spacer used to.
        let slot = FooterHintSlot(resting: meterView)
        views.append(slot)
        let hint: (NSView, String) -> Void = { [weak slot] glyph, text in
            HoverReporter.attach(to: glyph) { inside, animated in
                slot?.show(inside ? text : nil, animated: animated)
            }
        }
        if let shot = screenshot {
            let chip = ScreenshotChip(url: shot)
            chip.onChoose = { [weak self] view in self?.chooseSessionForScreenshot(shot, from: view) }
            views.append(chip)
        }
        // Left of the cup and never beside the stop button, where a slip would stop every agent.
        if phoneInvite {
            let phone = PhoneInvite.button(target: self, open: #selector(phoneInviteClicked(_:)), hide: #selector(hidePhoneInvite(_:)))
            hint(phone, PhoneInvite.hint)
            views.append(phone)
        }
        let cup = keepAwakeButton()
        hint(cup, KeepAwake.shared.isOn ? "Keeping the Mac awake — click to stop"
                                        : "Keep Mac awake — right-click for options")
        views.append(cup)
        // Since v2 the corner holds the brake. Take a break and the Office live
        // under ⋯ ▸ Extras; the gamepad comes back only while a game is put aside, so the way
        // back to it stays visible. While stopped, the panel itself is the way out.
        if breakGame != nil {
            let b = breakButton()
            hint(b, b.toolTip ?? "Back to the game")
            views.append(b)
        }
        if !PauseSwitch.shared.isPaused {
            let stop = StopButton(target: self, action: #selector(stopClicked(_:)))
            hint(stop, "Stop every agent — resume by holding")
            views.append(stop)
        }
        hint(dots, "Menu — Your Day, Settings, Extras")
        views.append(dots)
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant:
            Self.expandedWidth - IslandContentView.hPad * 2).isActive = true
        return row
    }

    /// The screenshot chip's click: every session that can take a file, as a menu.
    private func chooseSessionForScreenshot(_ url: URL, from view: NSView) {
        let menu = NSMenu()
        let header = NSMenuItem(title: "Hand the screenshot to", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let targets = sessions.filter { DropToAgent.refusal(for: $0) == nil }
        for s in targets {
            let item = NSMenuItem(title: s.project.isEmpty ? s.agent.name : "\(s.agent.name) — \(s.project)",
                                  action: #selector(handScreenshot(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (url, s)
            item.image = IconRenderer.shared.sprite(for: s.agent).restingColor
            menu.addItem(item)
        }
        if targets.isEmpty {
            let none = NSMenuItem(title: "No session here can take a file", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    @objc private func handScreenshot(_ sender: NSMenuItem) {
        guard let (url, session) = sender.representedObject as? (URL, Session) else { return }
        DropToAgent.hand([url.path], to: session) { _ in }
    }

    /// The provider of the last session that ended, so the quota line has
    /// something to keep showing when nothing is running. Only asked for when
    /// nothing is — the history is memoised, but the scan is not free.
    func lastUsedProvider() -> String? {
        // One pass, not a sort: the newest record that belongs to a provider,
        // which is rarely the newest record.
        var best: (at: TimeInterval, provider: String)?
        for r in HistoryStore.cached() {
            guard let provider = UsageCenter.provider(forAgent: r.agent),
                  r.endedAt > (best?.at ?? 0) else { continue }
            best = (r.endedAt, provider)
        }
        return best?.provider
    }
}

import Cocoa

/// First-run window: says where AgentBar lives, lets the user pick the surface it
/// shows itself on, and names the agents whose hooks were wired. Shown on the
/// first launch, on later ones only if the user ticks the box, and from the menu.
final class WelcomeWindow: NSObject, NSWindowDelegate {
    static let shared = WelcomeWindow()

    private static let showKey = "showWelcomeOnLaunch"
    private static let shownKey = "welcomeShownOnce"

    /// A fresh install gets it once. After that it is the person's choice: a
    /// window that took focus on every launch — including the silent relaunch an
    /// update waits for you to step away to make — is a window unfolding over the
    /// screen on its own, which rule 2 does not allow.
    static var showOnLaunch: Bool {
        get { UserDefaults.standard.object(forKey: showKey) as? Bool
                ?? !UserDefaults.standard.bool(forKey: shownKey) }
        set { UserDefaults.standard.set(newValue, forKey: showKey) }
    }

    /// What a launch nobody made by hand passes: a hook starting AgentBar for an
    /// agent's session (Claude Code's after every `/compact` too, when the app had
    /// gone), or an update relaunching it. `showOnLaunch` is about the person
    /// opening AgentBar; an agent starting must not put a window over their work —
    /// that is a window unfolding on its own (rule 2).
    static let backgroundLaunchArgument = "--background"

    /// Whether this launch shows the window: a first run always does, however it
    /// started — that is the one time it is the point — and after that only a
    /// launch the person made, when they asked for it on every launch.
    static func showsOnLaunch(arguments: [String] = CommandLine.arguments,
                              defaults: UserDefaults = .standard) -> Bool {
        let firstRun = defaults.object(forKey: showKey) == nil && !defaults.bool(forKey: shownKey)
        if firstRun { return true }
        if arguments.contains(backgroundLaunchArgument) { return false }
        return defaults.object(forKey: showKey) as? Bool ?? !defaults.bool(forKey: shownKey)
    }

    static func markShownOnce() { UserDefaults.standard.set(true, forKey: shownKey) }

    /// An install that has run before has seen this window already. Called before
    /// anything this launch writes a preference, while an empty domain still means
    /// a copy that has never run here.
    static func seedForExistingInstall(domain: [String: Any]?) {
        guard let domain, !domain.isEmpty,
              UserDefaults.standard.object(forKey: shownKey) == nil else { return }
        markShownOnce()
    }

    private var window: NSWindow?
    private var preview: PresentationPreview!
    private var radios: [NSButton] = []
    private var colorRadios: [NSButton] = []
    private var placementRow: NSView!
    private var placementBoxes: [NSButton] = []
    private var placementCaption: NSTextField!
    private var displayRow: NSView!
    private var displayPicker: DisplayPicker!
    private var todayRow: NSView!
    private var todayTotalBox: NSButton!
    private var todayBarsBox: NSButton!
    private var todayCaption: NSTextField!
    private var displayCaption: NSTextField!
    private var modeCaption: NSTextField!
    private var wiredLabel: NSTextField!
    private var changesButton: NSButton!
    private var showBox: NSButton!
    private var headline: NSTextField!
    private var quitButton: NSButton!
    private var tryButton: NSButton!
    private var tryCaption: NSTextField!
    /// What **Try an approval** has on screen, so its directions follow the island
    /// when the island is moved while the request waits.
    private var trying: Trial?
    /// A driver of its own, fed a canned session, so the preview animates whether
    /// or not anything real is running.
    private let mascot = MascotDriver()

    /// `firstRun` is the launch that greets a new install. From the menu or a link
    /// the same window is the Appearance window, and greeting someone who has used
    /// the app for months as if they had just installed it reads as a bug.
    func show(firstRun: Bool = false) {
        if window == nil { build() }
        window?.title = firstRun ? "Welcome to AgentBar" : "AgentBar Appearance"
        headline.stringValue = firstRun ? "AgentBar is running." : "Where AgentBar shows itself"
        quitButton.isHidden = !firstRun
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        mascot.sink("welcome") { [weak self] image, word in
            self?.preview.set(image: image, word: word)
        }
        updatePreviewMascot()
    }

    private func updatePreviewMascot() {
        mascot.update(sessions: [Session(preview: .thinking, project: "AgentBar", label: "Thinking…")],
                      systemColor: IconColor.system)
    }

    // MARK: - Build

    /// Content width, and the width every row inside the margins is laid out to.
    /// Pinned rather than derived: `fittingSize` on a stack of wrapping labels and
    /// fixed-width rows resolves narrower than its children and clips them.
    private static let contentWidth: CGFloat = 520
    private static let rowWidth = contentWidth - 40

    private func build() {
        let w = EscapeClosingWindow(contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth, height: 460),
                                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Welcome to AgentBar"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()

        let stack = NSStackView(views: [header(), previewBox(), picker(), placementPicker(),
                                        displayPickerRow(), todayStripRow(), colorPicker(), footer()])
        stack.orientation = .vertical
        stack.alignment = .leading
        // Tight on purpose: with the island on this is seven groups, and all of them
        // have to clear the menu bar and the Dock of a 13-inch display.
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        w.contentView = NSView()
        w.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: w.contentView!.topAnchor),
            stack.leadingAnchor.constraint(equalTo: w.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: w.contentView!.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: w.contentView!.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        ])
        window = w
        refit()
        w.center()
    }

    /// Sizes the window to what it holds, growing down from its title bar — and back
    /// up when that would put the buttons under the Dock.
    private func refit() {
        guard let w = window, let content = w.contentView else { return }
        let top = w.frame.maxY
        w.setContentSize(NSSize(width: Self.contentWidth, height: content.fittingSize.height))
        guard let visible = w.screen?.visibleFrame else { return }
        let y = min(max(top - w.frame.height, visible.minY), visible.maxY - w.frame.height)
        w.setFrameOrigin(NSPoint(x: w.frame.minX, y: y))
    }

    private func header() -> NSView {
        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
        ])

        let title = NSTextField(labelWithString: "AgentBar is running.")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        headline = title
        let body = NSTextField(wrappingLabelWithString:
            "It watches your AI coding sessions and tells you the moment one needs "
            + "you. Pick where it should show them — you can change this any time "
            + "from the menu.")
        body.font = .systemFont(ofSize: NSFont.systemFontSize)
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = Self.rowWidth - 78 // icon + spacing

        let text = NSStackView(views: [title, body])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4

        let row = NSStackView(views: [icon, text])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 14
        return row
    }

    private func previewBox() -> NSView {
        preview = PresentationPreview()
        preview.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: Self.rowWidth),
            preview.heightAnchor.constraint(equalToConstant: 116),
        ])
        return preview
    }

    private func picker() -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 18
        for (i, mode) in Presentation.allCases.enumerated() {
            let b = NSButton(radioButtonWithTitle: mode.title, target: self, action: #selector(pickMode(_:)))
            b.tag = i
            radios.append(b)
            row.addArrangedSubview(b)
        }
        modeCaption = NSTextField(wrappingLabelWithString: " ")
        modeCaption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        modeCaption.textColor = .secondaryLabelColor
        modeCaption.preferredMaxLayoutWidth = Self.rowWidth

        let col = NSStackView(views: [row, modeCaption])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        return col
    }

    /// Which spots on the display: under the notch, an edge, or any of them together. Hidden in menu-bar
    /// mode with the display row below it, which answers the other half of "where".
    private func placementPicker() -> NSView {
        let label = NSTextField(labelWithString: "Island sits:")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let row = NSStackView(views: [label])
        row.orientation = .horizontal
        row.spacing = 18
        for (i, placement) in IslandPlacement.allCases.enumerated() {
            let b = NSButton(checkboxWithTitle: placement.title, target: self,
                             action: #selector(pickPlacement(_:)))
            b.tag = i
            placementBoxes.append(b)
            row.addArrangedSubview(b)
        }
        placementCaption = NSTextField(wrappingLabelWithString: " ")
        placementCaption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        placementCaption.textColor = .secondaryLabelColor
        placementCaption.preferredMaxLayoutWidth = Self.rowWidth

        let col = NSStackView(views: [row, placementCaption])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        placementRow = col
        return col
    }

    /// Which display the island lives on. Hidden unless it can matter — one
    /// display leaves nothing to choose, and in menu-bar mode there is no island
    /// to place. `reload()` shows and hides it as those change.
    private func displayPickerRow() -> NSView {
        let label = NSTextField(labelWithString: "Island on:")
        label.font = .systemFont(ofSize: 13, weight: .medium)

        displayPicker = DisplayPicker()
        displayPicker.availableWidth = Self.rowWidth
        displayPicker.onPick = { [weak self] in self?.reload() }

        displayCaption = NSTextField(wrappingLabelWithString: "")
        displayCaption.font = .systemFont(ofSize: 11)
        displayCaption.textColor = .secondaryLabelColor
        displayCaption.preferredMaxLayoutWidth = Self.rowWidth

        let col = NSStackView(views: [label, displayPicker, displayCaption])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 6
        col.widthAnchor.constraint(equalToConstant: Self.rowWidth).isActive = true
        displayRow = col
        return col
    }

    /// The day's account along the bottom of the island. It lives here rather than
    /// in Settings because this is the window that decides what the island *looks
    /// like* — where it sits, which display, which marks — and this is one of those,
    /// not a behaviour.
    ///
    /// Two switches, not one, because the halves cost different things: the line is a
    /// row of small text that says what happened, the strip is taller and only pays
    /// for itself on a day spread across several sessions. Both off by default, and
    /// hidden entirely in menu-bar mode along with the display picker.
    private func todayStripRow() -> NSView {
        let label = NSTextField(labelWithString: "Today, along the bottom:")
        label.font = .systemFont(ofSize: 13, weight: .medium)

        todayTotalBox = NSButton(checkboxWithTitle: "The day's total",
                                 target: self, action: #selector(toggleTodayStrip))
        todayBarsBox = NSButton(checkboxWithTitle: "A bar per session",
                                target: self, action: #selector(toggleTodayStrip))
        todayCaption = NSTextField(wrappingLabelWithString: "")
        todayCaption.font = .systemFont(ofSize: 11)
        todayCaption.textColor = .secondaryLabelColor
        todayCaption.preferredMaxLayoutWidth = Self.rowWidth

        let boxes = NSStackView(views: [todayTotalBox, todayBarsBox])
        boxes.orientation = .horizontal
        boxes.spacing = 18

        let col = NSStackView(views: [label, boxes, todayCaption])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 6
        col.widthAnchor.constraint(equalToConstant: Self.rowWidth).isActive = true
        todayRow = col
        return col
    }

    @objc private func toggleTodayStrip() {
        TodayStripView.showsTotal = todayTotalBox.state == .on
        TodayStripView.showsBars = todayBarsBox.state == .on
        reload()
    }

    /// Says what the current pair actually produces, rather than describing both and
    /// leaving the reader to work out which half they switched on.
    private func todayCaptionText() -> String {
        switch (TodayStripView.showsTotal, TodayStripView.showsBars) {
        case (true, true):
            return "\"12 sessions · 3h 40m · 4.1M tokens\", and under it a bar per "
                + "session — wider the longer it worked, red for what failed."
        case (true, false):
            return "One line: how many sessions finished, how long they worked, what "
                + "they cost and what failed."
        case (false, true):
            return "A bar per session that finished today — wider the longer it worked, "
                + "red for what failed. Point at one for its numbers."
        case (false, false):
            return "The island stays as it is. Today's account is still under its ⋯ "
                + "and in the menu."
        }
    }

    /// Colored marks or monochrome templates — the same choice both menus offer,
    /// here next to the preview that shows what it means.
    private func colorPicker() -> NSView {
        let label = NSTextField(labelWithString: "Icon color:")
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        let row = NSStackView(views: [label])
        row.orientation = .horizontal
        row.spacing = 18
        for (i, title) in ["Colorful", "Monochrome"].enumerated() {
            let b = NSButton(radioButtonWithTitle: title, target: self, action: #selector(pickColor(_:)))
            b.tag = i
            colorRadios.append(b)
            row.addArrangedSubview(b)
        }
        return row
    }

    private func footer() -> NSView {
        wiredLabel = NSTextField(wrappingLabelWithString: " ")
        wiredLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        wiredLabel.textColor = .secondaryLabelColor
        wiredLabel.preferredMaxLayoutWidth = Self.rowWidth

        // The install that just ran edited files of the user's. Saying which agents
        // it wired is half of being honest about that; the other half is one click
        // to the exact lines, and where the originals went.
        changesButton = SettingsChrome.smallButton("See what changed…", target: self,
                                                   action: #selector(showChanges))
        changesButton.isHidden = true

        // One request, answered the way every one is — through the installed hook
        // once it is in (`ApprovalSelfTest`), a made-up one before (`DemoApproval`).
        // It opens nothing: it waits where a real one would.
        tryButton = SettingsChrome.smallButton("Try an approval", target: self, action: #selector(tryApproval))
        tryCaption = NSTextField(wrappingLabelWithString: "A request to answer before any agent asks. Nothing runs.")
        tryCaption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        tryCaption.textColor = .secondaryLabelColor
        tryCaption.preferredMaxLayoutWidth = Self.rowWidth - 140
        let tryRow = NSStackView(views: [tryButton, tryCaption])
        tryRow.orientation = .horizontal
        tryRow.alignment = .firstBaseline
        tryRow.spacing = 10
        DemoApproval.shared.onFinish = { [weak self] how in self?.demoFinished(how) }

        showBox = NSButton(checkboxWithTitle: "Show this window on launch",
                           target: self, action: #selector(toggleShowOnLaunch))

        let quit = NSButton(title: "Quit", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        quit.bezelStyle = .rounded
        quitButton = quit
        let close = NSButton(title: "Close", target: self, action: #selector(closeClicked))
        close.bezelStyle = .rounded
        close.keyEquivalent = "\r"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [quit, showBox, spacer, close])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.widthAnchor.constraint(equalToConstant: Self.rowWidth).isActive = true

        let col = NSStackView(views: [wiredLabel, changesButton, tryRow, buttons])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 10
        col.setCustomSpacing(6, after: wiredLabel)
        col.setCustomSpacing(14, after: tryRow)
        return col
    }

    // MARK: - State

    private func reload() {
        let mode = Presentation.current
        for (i, b) in radios.enumerated() {
            b.state = Presentation.allCases[i] == mode ? .on : .off
        }
        for (i, b) in colorRadios.enumerated() {
            b.state = (i == 1) == IconColor.system ? .on : .off
        }
        preview.mode = mode
        modeCaption.stringValue = Self.modeCaption(mode)
        showBox.state = Self.showOnLaunch ? .on : .off
        // Same rule as the display picker: no island, nothing to decorate.
        todayRow.isHidden = !mode.showsIsland
        todayTotalBox.state = TodayStripView.showsTotal ? .on : .off
        todayBarsBox.state = TodayStripView.showsBars ? .on : .off
        todayCaption.stringValue = todayCaptionText()
        reloadPlacementRow(mode: mode, placements: IslandPlacement.chosen)
        reloadDisplayRow(mode: mode)
        if let trying { tryCaption.stringValue = Self.waitingCaption(trying) }
        refreshWired()
    }

    /// The island's own line says only what the choice is; where it sits and what
    /// pointing at it does is the row below's to say, because that depends on it.
    static func modeCaption(_ mode: Presentation) -> String {
        mode == .island ? "The island on its own, with no menu bar icon." : mode.caption
    }

    private func reloadPlacementRow(mode: Presentation, placements: [IslandPlacement]) {
        let hasNotch = IslandPlacement.screenHasNotch
        placementRow.isHidden = !mode.showsIsland
        for (i, b) in placementBoxes.enumerated() {
            let choice = IslandPlacement.allCases[i]
            b.state = placements.contains(choice) ? .on : .off
            // The last one left is how the island is reached; it cannot be unticked.
            b.isEnabled = placements != [choice]
            b.title = choice.title(hasNotch: hasNotch)
        }
        placementCaption.stringValue = IslandPlacement.caption(placements, hasNotch: hasNotch)
        preview.hasNotch = hasNotch
        preview.placements = placements
        displayPicker.placements = placements
    }

    private func reloadDisplayRow(mode: Presentation) {
        displayRow.isHidden = !mode.showsIsland
        if mode.showsIsland {
            displayPicker.rebuild()
            if IslandScreen.pinnedDisplayMissing {
                displayCaption.stringValue = "The display you picked isn't connected — "
                    + "the island follows the pointer until it's back."
            } else if DisplayPicker.singleDisplay {
                displayCaption.stringValue = "One display, so nothing to choose yet. "
                    + "Plug in a second and pin it here."
            } else if case .pinned = IslandScreen.choice {
                displayCaption.stringValue = "The island stays on this display, "
                    + "wherever the pointer goes."
            } else {
                displayCaption.stringValue = "The island appears on whichever display "
                    + "the pointer is on."
            }
        }
        // Re-fit whether the row appeared OR disappeared: skipping the hidden case
        // is what left an empty gap where the row had been.
        refit()
    }

    /// The install pass runs off the main queue and usually finishes after this
    /// window is up, so the line fills in when it reports done.
    func refreshWired() {
        guard wiredLabel != nil else { return }
        let names = HookInstaller.wired.map { Agent.byID($0).name }
        wiredLabel.stringValue = names.isEmpty
            ? (HookInstaller.finished
                ? "No agents wired yet. Install Claude Code, Codex, Gemini CLI or another supported "
                  + "agent and relaunch AgentBar; Settings ▸ Diagnostics shows what it looked for."
                : "Setting up hooks…")
            : "Hooks wired up for: " + names.joined(separator: ", ")
                + ". New sessions show up from now on; ones already open started before the hooks."
        // Only once there is something to show: a machine where every file was
        // already wired has no diff, and a button that opens an empty sheet is noise.
        changesButton.isHidden = !FileManager.default.fileExists(atPath: ConfigBackup.defaultLog.path)
        // The line can grow after the window is up (the install pass reports late),
        // so the window re-fits rather than clipping it.
        refit()
    }

    /// Settings ▸ General changed something this window shows too.
    func refreshIfVisible() {
        guard window?.isVisible == true else { return }
        reload()
    }

    @objc private func pickMode(_ sender: NSButton) {
        let mode = Presentation.allCases[sender.tag]
        Presentation.current = mode
        reload()
        SettingsWindow.shared.refreshIfVisible()
    }

    @objc private func pickPlacement(_ sender: NSButton) {
        IslandPlacement.set(IslandPlacement.allCases[sender.tag], sender.state == .on)
        reload()
        // Settings ▸ General has the same choice, and says how to call a hidden island back.
        SettingsWindow.shared.refreshIfVisible()
    }

    @objc private func pickColor(_ sender: NSButton) {
        IconColor.system = sender.tag == 1
        reload()
        updatePreviewMascot()
    }

    @objc private func toggleShowOnLaunch() {
        Self.showOnLaunch = showBox.state == .on
    }

    /// Which request **Try an approval** raised.
    enum Trial { case real, demo }

    /// Where the request is and how to reach it, on the surface that has it.
    static func waitingCaption(_ trial: Trial, mode: Presentation = .current,
                               placement: IslandPlacement = .current,
                               hasNotch: Bool = IslandPlacement.screenHasNotch) -> String {
        let place = mode.showsIsland ? placement.directions(hasNotch: hasNotch)
            : "in the menu bar — click AgentBar's icon"
        switch trial {
        case .real: return "A real request is waiting \(place) and answer."
        case .demo: return "A demo request is waiting \(place)."
        }
    }

    /// A real one when the hooks are in: the installed permission hook raises a
    /// request exactly as an agent's would, the card is the real card, and your
    /// answer goes back through the real path — to a command nobody runs. Until
    /// the hooks are in, the demo stands in, and says it is one.
    @objc private func tryApproval() {
        if HookInstaller.finished, HookInstaller.resolvedNode != nil,
           FileManager.default.fileExists(atPath: HookInstaller.installedHooks
               .appendingPathComponent("claude/permission.js").path) {
            tryButton.isEnabled = false
            trying = .real
            sayTry(Self.waitingCaption(.real))
            ApprovalSelfTest.run(timeout: 120) { [weak self] outcome in
                self?.trying = nil
                self?.tryButton?.isEnabled = true
                switch outcome {
                case .answered(let how):
                    self?.sayTry((how == "allow" ? "✓ Allowed" : "✕ Denied")
                        + " — through the same hook every agent uses. Nothing ran: the command "
                        + "had no agent behind it.")
                default:
                    self?.sayTry(outcome.line)
                }
            }
            return
        }
        DemoApproval.shared.start()
        guard DemoApproval.shared.isActive else { return }
        tryButton.isEnabled = false
        trying = .demo
        sayTry(Self.waitingCaption(.demo))
    }

    private func demoFinished(_ how: String) {
        // The window may be closed by now; the demo ended all the same.
        trying = nil
        tryButton?.isEnabled = true
        let what: String
        switch how {
        case "allow", "always": what = "✓ Allowed."
        case "deny": what = "✕ Denied."
        case "defer": what = "Handed back to the terminal."
        default: what = "The demo timed out, the way a real request does."
        }
        sayTry(how == "expired" ? what
            : what + " That's the whole thing — and nothing ran: it was a demo.")
    }

    /// The line beside the button runs to two rows once it has something to say, and
    /// the window makes room for it.
    private func sayTry(_ line: String) {
        tryCaption?.stringValue = line
        refit()
    }

    @objc private func showChanges() {
        guard let window else { return }
        ConfigChangesSheet.present(on: window)
    }

    @objc private func closeClicked() {
        window?.performClose(nil)
    }

    /// The preview's timer has no reason to run against a closed window.
    func windowWillClose(_ notification: Notification) {
        mascot.sink("welcome", nil)
        // Idle the driver too: fed a permanent "thinking" session, its animation
        // timer would keep ticking at 12.5 fps forever, rendering frames for zero
        // sinks. An empty session set stops every timer; show() re-seeds it.
        mascot.update(sessions: [], systemColor: IconColor.system)
    }
}

/// Draws what each mode looks like, using the real mascot frames from a real
/// `MascotDriver` — a preview built from the actual renderer can't drift from
/// what the user gets.
final class PresentationPreview: NSView {
    var mode: Presentation = .menuBar { didSet { needsDisplay = true } }
    var placements: [IslandPlacement] = [.top] {
        didSet {
            if onEdge, let mark { ink = ink.union(Self.inkRect(of: mark)) }
            needsDisplay = true
        }
    }
    private var onEdge: Bool { placements.contains(where: \.isEdge) }
    /// Whether the display the island is on has one, so the picture is of that display.
    var hasNotch = false { didSet { needsDisplay = true } }
    /// Sessions the picture pretends are running: enough for the edge tab to show the
    /// number it carries from two up.
    private static let sampleCount = 3
    private var mark: NSImage?
    private var word = ""
    /// What the frames so far have covered of their canvas. The union, not each
    /// frame's own: a mark centred frame by frame would jump as its arms move.
    private var ink = NSRect.zero

    func set(image: NSImage, word: String) {
        if image.size != mark?.size { ink = .zero }
        if onEdge, image !== mark { ink = ink.union(Self.inkRect(of: image)) }
        mark = image
        self.word = word
        needsDisplay = true
    }

    /// The part of the canvas anything is drawn on, in points, y-up.
    static func inkRect(of image: NSImage) -> NSRect {
        guard let tiff = image.tiffRepresentation, let bmp = NSBitmapImageRep(data: tiff) else { return .zero }
        var minX = bmp.pixelsWide, minY = bmp.pixelsHigh, maxX = -1, maxY = -1
        for y in 0..<bmp.pixelsHigh {
            for x in 0..<bmp.pixelsWide where (bmp.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.02 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return .zero }
        let scale = image.size.width / CGFloat(bmp.pixelsWide)
        let bottom = bmp.pixelsHigh - 1 - maxY
        let px = NSRect(x: minX, y: bottom, width: maxX - minX + 1, height: maxY - minY + 1)
        return NSRect(x: px.minX * scale, y: px.minY * scale,
                      width: px.width * scale, height: px.height * scale)
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let screen = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)

        // A neutral "desktop" so both a light and a dark menu bar read correctly.
        NSGradient(starting: NSColor(srgbRed: 0.29, green: 0.44, blue: 0.62, alpha: 1),
                   ending: NSColor(srgbRed: 0.51, green: 0.44, blue: 0.55, alpha: 1))?
            .draw(in: screen, angle: -60)
        NSColor.separatorColor.setStroke()
        screen.lineWidth = 1
        screen.stroke()

        NSGraphicsContext.saveGraphicsState()
        screen.addClip()

        let barH: CGFloat = 22
        let bar = NSRect(x: r.minX, y: r.maxY - barH, width: r.width, height: barH)
        NSColor.black.withAlphaComponent(0.22).setFill()
        bar.fill()

        if hasNotch {
            let notch = NSRect(x: (bar.midX - 75).rounded(), y: bar.minY, width: 150, height: barH + 8)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: notch, xRadius: 8, yRadius: 8).fill()
        }
        if mode.showsStatusItem { drawMenuBarItem(in: bar) }
        if mode.showsIsland {
            if placements.contains(.top) { drawIsland(in: r, barHeight: barH) }
            for side in placements where side.isEdge {
                drawNub(in: NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height - barH),
                        onRight: side == .right)
            }
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    /// The mark sitting among the other menu bar items, right-aligned.
    private func drawMenuBarItem(in bar: NSRect) {
        var x = bar.maxX - 14
        for _ in 0..<3 { // stand-ins for the system items to the right
            x -= 16
            NSColor.white.withAlphaComponent(0.5).setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: bar.midY - 3, width: 6, height: 6)).fill()
        }
        var label = NSAttributedString()
        if !word.isEmpty {
            label = NSAttributedString(string: " \(word)…", attributes: [
                .font: NSFont.menuFont(ofSize: 12),
                .foregroundColor: NSColor.white,
            ])
            x -= label.size().width
            label.draw(at: NSPoint(x: x, y: bar.midY - label.size().height / 2))
        }
        if let mark {
            x -= mark.size.width + 6
            draw(mark, at: NSPoint(x: x, y: bar.midY - mark.size.height / 2), tint: .white)
        }
    }

    /// The collapsed pill, centred under the notch — the resting state, which is
    /// what the island actually looks like most of the time. Same proportions the
    /// real one uses: clear of the menu bar, rounded all round, mark then text.
    private func drawIsland(in r: NSRect, barHeight: CGFloat) {
        let text = NSAttributedString(string: word.isEmpty ? "AgentBar" : "\(word)…", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.9),
        ])
        let hPad: CGFloat = 12
        let markW = mark?.size.width ?? 0
        let w = markW + 8 + text.size().width + hPad * 2
        let h: CGFloat = 26
        let panel = NSRect(x: (r.midX - w / 2).rounded(),
                           y: r.maxY - barHeight - IslandGeometry.topGap - h,
                           width: w.rounded(), height: h)
        if hasNotch {
            // Square against the notch and as black as it: the two read as one shape.
            NSColor.black.setFill()
            let shape = IslandShape.path(in: panel.size, corner: 12, ear: 0, flushTop: true)
            var place = CGAffineTransform(translationX: panel.minX, y: panel.minY)
            if let cg = NSGraphicsContext.current?.cgContext, let path = shape.copy(using: &place) {
                cg.addPath(path)
                cg.fillPath()
            }
        } else {
            NSColor.black.withAlphaComponent(0.94).setFill()
            let path = NSBezierPath(roundedRect: panel, xRadius: 12, yRadius: 12)
            path.fill()
            NSColor.white.withAlphaComponent(0.10).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        var x = panel.minX + hPad
        if let mark {
            draw(mark, at: NSPoint(x: x, y: panel.midY - mark.size.height / 2), tint: .white)
            x += markW + 8
        }
        text.draw(at: NSPoint(x: x, y: panel.midY - text.size().height / 2))
    }

    /// The edge as it looks with the pointer near it, at its real size: a tab grown
    /// out of the side of the screen, the mark in it and the session count below. At
    /// rest it is a dot, too small to tell anybody what they are choosing.
    private func drawNub(in desktop: NSRect, onRight: Bool) {
        let size = NSSize(width: 42, height: 62)
        let body = NSRect(x: onRight ? desktop.maxX - size.width : desktop.minX,
                          // A hair above the middle, so the lower fillet ends on the
                          // straight of the edge and not in the picture's round corner.
                          y: (desktop.midY - size.height / 2 + 3).rounded(),
                          width: size.width, height: size.height)
        NSColor.black.setFill()
        Self.nubPath(body, onRight: onRight).fill()

        if let mark {
            // Centred on what is drawn, not on the canvas, which leaves room on the
            // right for the working dots.
            let art = ink.isEmpty ? NSRect(origin: .zero, size: mark.size) : ink
            let k = min(1, 18 / art.height, 29 / art.width)
            draw(mark, at: NSPoint(x: body.midX - art.midX * k, y: body.midY + 11 - art.midY * k),
                 size: NSSize(width: mark.size.width * k, height: mark.size.height * k), tint: .white)
        }
        let badge = NSRect(x: body.midX - 9, y: body.midY - 24, width: 18, height: 16)
        NSColor.white.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
        let count = NSAttributedString(string: "\(Self.sampleCount)", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75),
        ])
        count.draw(at: NSPoint(x: badge.midX - count.size().width / 2,
                               y: badge.midY - count.size().height / 2))
    }

    /// Round where it faces the desktop, and flowing into the screen's edge through a
    /// concave fillet above and below, outside `body`.
    static func nubPath(_ body: NSRect, onRight: Bool, ear: CGFloat = 13,
                        corner: CGFloat = 14) -> NSBezierPath {
        let edge = onRight ? body.maxX : body.minX
        let face = onRight ? body.minX : body.maxX
        let p = NSBezierPath()
        p.move(to: NSPoint(x: edge, y: body.maxY + ear))
        p.appendArc(from: NSPoint(x: edge, y: body.maxY),
                    to: NSPoint(x: face, y: body.maxY), radius: ear)
        p.appendArc(from: NSPoint(x: face, y: body.maxY),
                    to: NSPoint(x: face, y: body.minY), radius: corner)
        p.appendArc(from: NSPoint(x: face, y: body.minY),
                    to: NSPoint(x: edge, y: body.minY), radius: corner)
        p.appendArc(from: NSPoint(x: edge, y: body.minY),
                    to: NSPoint(x: edge, y: body.minY - ear), radius: ear)
        p.close()
        return p
    }

    /// Template marks carry no colour of their own — paint them for the surface.
    /// The tint has to happen in an image context: filling `.sourceAtop` straight
    /// into the view would land on the opaque wallpaper and paint a solid block.
    private func draw(_ img: NSImage, at origin: NSPoint, size: NSSize? = nil, tint: NSColor) {
        let painted = img.isTemplate ? IconRenderer.tint(img, with: tint) : img
        painted.draw(in: NSRect(origin: origin, size: size ?? img.size))
    }
}

extension WelcomeWindow {
    /// The window as it looks in `mode`, drawn to an image without opening it and
    /// **without saving the choice** — the radios, preview and captions are set
    /// for the picture only, and neither `Presentation.current` nor
    /// `IslandPlacement.chosen` is ever written. What the
    /// demo generator (`Scripts/demo/feature-gifs.swift`) draws the appearance
    /// scene from; `radioFrames` says where each choice sits, so a pointer can land
    /// on it. Frames are in the image's own coordinates, bottom-left origin, points.
    /// `wired` stands in for what the installer reports: a process that never ran
    /// the install pass would otherwise draw "Setting up hooks…".
    func renderForVerification(mode: Presentation, mark: NSImage?, word: String,
                               wired: [String] = [],
                               placements: [IslandPlacement] = IslandPlacement.chosen)
        -> (image: NSBitmapImageRep, radioFrames: [NSRect])? {
        if window == nil { build() }
        reload()
        if !wired.isEmpty {
            wiredLabel.stringValue = "Hooks wired up for: "
                + wired.map { Agent.byID($0).name }.joined(separator: ", ")
                + ". New sessions show up from now on; ones already open started before the hooks."
        }
        for (i, b) in radios.enumerated() { b.state = Presentation.allCases[i] == mode ? .on : .off }
        preview.mode = mode
        if let mark { preview.set(image: mark, word: word) }
        modeCaption.stringValue = Self.modeCaption(mode)
        todayRow.isHidden = !mode.showsIsland
        reloadPlacementRow(mode: mode, placements: placements)
        reloadDisplayRow(mode: mode)
        guard let root = window?.contentView?.superview ?? window?.contentView else { return nil }
        root.layoutSubtreeIfNeeded()
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
        root.cacheDisplay(in: root.bounds, to: rep)
        let frames = radios.map { b -> NSRect in
            var r = b.convert(b.bounds, to: root)
            if root.isFlipped { r.origin.y = root.bounds.height - r.maxY }
            return r
        }
        return (rep, frames)
    }
}

/// Esc closes it, the way it closes every other small window: without this the key
/// beeped at a window with nothing to cancel.
private final class EscapeClosingWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

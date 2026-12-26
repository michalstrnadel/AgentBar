import Cocoa

/// Settings ▸ iPhone App. One thing at a time: the switch, then the code, and once an
/// iPhone is paired what it may do here. Merging, relay and push key (`PhonePushCard`) wait behind
/// Advanced. Nothing listens until the first switch is on, and nowhere else can switch any
/// of this on (CLAUDE.md rule 2). What works without an iPhone is `SharingPage`.
final class PhoneAppPage: NSObject {
    /// To the ntfy page, for somebody without the app.
    var onOpenPhone: (() -> Void)?

    /// What the page is about at this moment.
    enum Step: Equatable { case off, pair, code, paired }

    private var onBox: NSSwitch!, promptBox: NSSwitch!, memoryBox: NSSwitch!, previewBox: NSSwitch!, mergeBox: NSSwitch!
    private let qr = NSImageView()
    private let problem = SettingsChrome.caption("")
    private var moreButton: NSButton!
    private let push = PhonePushCard()
    private let phones = SettingsChrome.column()
    private let relay = SettingsChrome.column()
    private var listed: [String]?, anyone = false, relayed: String?
    private var withoutCard: NSView!, pairCard: NSView!, codeCard: NSView!, accessCard: NSView!, mergeCard: NSView!
    private var moreCard: NSView!, footnote: NSView!
    private var more = false
    private(set) lazy var views: [NSView] = build()

    override init() {
        super.init()
        PhoneHub.shared.onChange = { [weak self] in
            guard let self, self.onBox != nil else { return }
            self.reload()
        }
    }

    private func build() -> [NSView] {
        func toggle(_ action: Selector) -> NSSwitch { SettingsChrome.toggle(target: self, action: action) }
        func button(_ title: String, _ action: Selector) -> NSButton { SettingsChrome.smallButton(title, target: self, action: action) }
        onBox = toggle(#selector(toggleOn))
        promptBox = toggle(#selector(togglePrompts))
        memoryBox = toggle(#selector(toggleMemory))
        previewBox = toggle(#selector(togglePreview))
        mergeBox = toggle(#selector(toggleMerges))
        moreButton = button("Show", #selector(toggleMore))

        withoutCard = SettingsChrome.card([
            SettingsChrome.row("Not in the test?", "Answer requests from any phone, through the free ntfy app.",
                               control: button("Open Phone", #selector(openPhone))),
        ])
        pairCard = SettingsChrome.card([
            SettingsChrome.row("Pair your iPhone", "Open AgentBar on it and scan the code that appears here.",
                               control: button("Pair an iPhone…", #selector(pair))),
        ])
        codeCard = SettingsChrome.card([SettingsChrome.customRow(code(button))])
        accessCard = SettingsChrome.card([
            SettingsChrome.row("Prompts and tasks from the iPhone", "Tell a session what's next, start one, or search old "
                               + "conversations. Claude Code needs its mod, in Agents.", control: promptBox),
            SettingsChrome.row("Memory on the iPhone", "Read and change what your agents remember. The old text is kept here.",
                               control: memoryBox),
            SettingsChrome.row("Preview of local pages", "Open the pages your agents serve on this Mac.", control: previewBox),
        ])
        mergeCard = SettingsChrome.card([
            SettingsChrome.row("Merging from the iPhone", "One pull request at a time, held and confirmed with Face ID. Needs GitHub's gh, "
                               + "signed in, and pull requests shown, in General.", control: mergeBox),
        ])
        moreCard = SettingsChrome.card([
            SettingsChrome.row("Advanced", "A relay and notifications for when you are away, and merging.", control: moreButton),
        ])
        footnote = SettingsChrome.header("Allowing, rewinding, merging, prompts and changes ask for Face ID on the iPhone. "
                                         + "A command that reaches far can only be allowed on this Mac.")
        return [
            SettingsChrome.header("See your agents on your iPhone, answer them and stop them. It talks to this Mac "
                                  + "directly, encrypted, with no account."),
            SettingsChrome.card([
                SettingsChrome.row("Let my iPhone connect", "AgentBar for iPhone is in a closed test for now.", control: onBox),
            ]),
            problem, withoutCard, pairCard, codeCard, phones, accessCard, moreCard, relay, push.view, mergeCard, footnote,
        ]
    }

    private func code(_ button: (String, Selector) -> NSButton) -> NSView {
        qr.imageScaling = .scaleProportionallyUpOrDown
        qr.translatesAutoresizingMaskIntoConstraints = false
        qr.widthAnchor.constraint(equalToConstant: 168).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 168).isActive = true
        qr.setAccessibilityLabel("Pairing code for the AgentBar iPhone app")
        let title = NSTextField(labelWithString: "Scan this with AgentBar on your iPhone")
        title.font = .systemFont(ofSize: 13.5)
        let how = SettingsChrome.caption("It works once, for two minutes. Then compare the number on both screens.")
        SettingsChrome.fit(how, to: 240)
        let buttons = NSStackView(views: [button("Copy as Text", #selector(copyCode)), button("Cancel", #selector(cancel))])
        buttons.spacing = SettingsChrome.Space.tight
        let side = NSStackView(views: [title, how, buttons])
        side.orientation = .vertical
        side.alignment = .leading
        side.spacing = SettingsChrome.Space.tight
        side.setCustomSpacing(SettingsChrome.Space.gap, after: how)
        let all = NSStackView(views: [qr, side])
        all.alignment = .centerY
        all.spacing = SettingsChrome.Space.gap
        return all
    }

    func reload() {
        _ = views
        let hub = PhoneHub.shared, on = PhoneHub.Prefs.enabled
        // A lost phone is removed without letting it in first, so they are listed while the
        // switch is off too. The Keychain is asked only where one was ever paired.
        let paired = on || UserDefaults.standard.bool(forKey: PhonePairings.someKey) ? hub.pairings.all.map { ($0.id, $0.name, hub.connected.contains($0.id)) } : []
        onBox.state = on ? .on : .off
        draw(code: hub.offer.flatMap { PhonePage.qrImage($0.text) })
        problem.stringValue = on ? hub.problem ?? "" : ""
        list(paired, on: on)
        for (box, set) in [(promptBox!, PhoneHub.Prefs.prompts), (memoryBox!, PhoneHub.Prefs.memory), (previewBox!, PhoneHub.Prefs.preview), (mergeBox!, PhoneHub.Prefs.merges)] {
            box.state = set ? .on : .off
        }
        draw(relay: URL(string: PhoneHub.Prefs.relay)?.host)
        push.reload()
        show(!on ? .off : hub.offer != nil ? .code : paired.isEmpty ? .pair : .paired)
    }

    /// Only what this step is about. Internal for the tests.
    func show(_ step: Step, more open: Bool? = nil) {
        if let open { more = open }
        let extra = step == .paired || step == .pair
        problem.isHidden = problem.stringValue.isEmpty
        withoutCard.isHidden = step != .off
        pairCard.isHidden = step != .pair
        codeCard.isHidden = step != .code
        for v in [accessCard, footnote] { v?.isHidden = step != .paired }
        phones.isHidden = !(step == .paired || step == .off && anyone)
        moreCard.isHidden = !extra
        for v in [relay, push.view] { v.isHidden = !extra || !more }
        mergeCard.isHidden = step != .paired || !more
        moreButton.title = more ? "Hide" : "Show"
    }

    /// Internal for the picture of the page.
    func draw(code: NSImage?) { qr.image = code }

    func draw(relay host: String?) {
        let text = host.map { "Through \($0). It sees only encrypted data." } ?? "None. With Tailscale you need none."
        guard text != relayed else { return }
        relayed = text
        SettingsChrome.fill(relay, [SettingsChrome.card([
            SettingsChrome.row("Relay", text, control: SettingsChrome.smallButton("Change…", target: self, action: #selector(changeRelay))),
        ])])
    }

    /// One row for each phone. Internal for the tests.
    func list(_ all: [(id: String, name: String, connected: Bool)], on: Bool = true) {
        anyone = !all.isEmpty
        let key = ["\(on)"] + all.map { "\($0.id)\n\($0.name)\n\($0.connected)" }
        guard key != listed else { return }
        listed = key
        var rows = all.map { p -> NSView in
            let b = SettingsChrome.smallButton("Remove…", target: self, action: #selector(remove(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(p.id)
            return SettingsChrome.row(p.name, p.connected ? "Connected" : on ? "Paired, not connected right now" : "Paired, and kept out while this is off", control: b)
        }
        if on { rows.append(SettingsChrome.row("Another iPhone", control: SettingsChrome.smallButton("Pair an iPhone…", target: self, action: #selector(pair)))) }
        SettingsChrome.fill(phones, [SettingsChrome.card(rows)])
    }

    // MARK: - Clicks

    @objc private func toggleOn() { PhoneHub.Prefs.enabled = onBox.state == .on; PhoneHub.shared.apply() }
    // Memory follows the prompts until it is set, so its switch may move with theirs.
    @objc private func togglePrompts() { PhoneHub.Prefs.prompts = promptBox.state == .on; PhoneHub.shared.apply(); reload() }
    @objc private func toggleMemory() { PhoneHub.Prefs.memory = memoryBox.state == .on; PhoneHub.shared.apply() }
    @objc private func togglePreview() { PhoneHub.Prefs.preview = previewBox.state == .on; PhoneHub.shared.apply() }
    @objc private func toggleMerges() { PhoneHub.Prefs.merges = mergeBox.state == .on; PhoneHub.shared.apply() }
    @objc private func toggleMore() { more.toggle(); reload() }
    @objc private func openPhone() { onOpenPhone?() }
    @objc private func pair() { PhoneHub.shared.makeOffer() }
    @objc private func cancel() { PhoneHub.shared.cancelOffer() }

    /// For an iPhone that cannot scan: Universal Clipboard carries it over. As good as the
    /// picture, for the same two minutes, once.
    @objc private func copyCode() {
        guard let text = PhoneHub.shared.offer?.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func remove(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let phone = PhoneHub.shared.pairings.all.first(where: { $0.id == id }) else { return }
        let a = NSAlert()
        a.messageText = "Remove “\(phone.name)”?"
        a.informativeText = "It is disconnected now and has to be paired again to come back."
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn, !PhoneHub.shared.unpair(id) else { return }
        let e = NSAlert()
        e.alertStyle = .warning
        e.messageText = "It could not be removed"
        e.informativeText = "The Keychain refused. Switch off “Let my iPhone connect” and try again."
        e.runModal()
    }

    @objc private func changeRelay() {
        let a = NSAlert()
        a.messageText = "Relay address"
        a.informativeText = "The https address of the relay you use. Leave it empty for none."
        let field = NSTextField(string: PhoneHub.Prefs.relay)
        field.placeholderString = "https://"
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard text.isEmpty || RelayPipe(server: text, room: "x", role: "mac") != nil else { NSSound.beep(); return }
        PhoneHub.shared.setRelay(text)
    }
}

import Cocoa

/// Settings ▸ iPhone App. One thing at a time: where to get the app and how to pair it, then
/// the code, and once an iPhone is paired what it may do here. Merging, relay and push key (`PhonePushCard`) wait behind
/// Advanced. Nothing listens until the first switch is on, and nowhere else can switch any
/// of this on (CLAUDE.md rule 2). What works without an iPhone is `SharingPage`.
final class PhoneAppPage: NSObject {
    /// Where the iPhone app is in the App Store.
    static let appStore = "https://apps.apple.com/app/id6852015698"

    /// What the page is about at this moment.
    enum Step: Equatable { case off, pair, code, paired }

    private var onBox: NSSwitch!, awayBox: NSSwitch!, promptBox: NSSwitch!, memoryBox: NSSwitch!, previewBox: NSSwitch!, mergeBox: NSSwitch!
    private let qr = NSImageView()
    private let problem = SettingsChrome.caption("")
    private var moreButton: NSButton!
    private let push = PhonePushCard()
    private let phones = SettingsChrome.column()
    private let relay = SettingsChrome.column()
    /// Whether it may connect, and from where.
    private let door = SettingsChrome.column()
    private var anywhere = "", doored: String?
    private var listed: [String]?, anyone = false, relayed: String?
    private var getCard: NSView!, goneCard: NSView!, pairCard: NSView!, laterCard: NSView!, codeCard: NSView!, accessCard: NSView!, mergeCard: NSView!
    private var moreCard: NSView!, footnote: NSView!, intro: NSView!
    private var more = false
    private(set) lazy var views: [NSView] = build()

    private let gone: NtfyGone

    init(gone: NtfyGone = .shared) {
        self.gone = gone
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
        awayBox = toggle(#selector(toggleAway))
        promptBox = toggle(#selector(togglePrompts))
        memoryBox = toggle(#selector(toggleMemory))
        previewBox = toggle(#selector(togglePreview))
        mergeBox = toggle(#selector(toggleMerges))
        moreButton = button("Show", #selector(toggleMore))

        getCard = SettingsChrome.card([SettingsChrome.customRow(getting())])
        goneCard = SettingsChrome.card([
            SettingsChrome.row("Answering through ntfy is gone", "AgentBar for iPhone takes its place. There is nothing for Android. "
                               + "Allow needs the free week or the one purchase.",
                               control: button("Close", #selector(closeGone))),
        ])
        func pairing(_ how: String, _ ready: Bool) -> NSView {
            let b = button("Pair an iPhone…", #selector(pair))
            b.isEnabled = ready
            return SettingsChrome.card([SettingsChrome.row("2. Pair your iPhone", how, control: b)])
        }
        pairCard = pairing("Open AgentBar on it and scan the code that appears here.", true)
        laterCard = pairing("Turn on “Let my iPhone connect” first.", false)
        codeCard = SettingsChrome.card([SettingsChrome.customRow(code(button))])
        accessCard = SettingsChrome.card([
            SettingsChrome.row("Prompts and tasks from the iPhone", "Tell a session what's next, start one, or search old "
                               + "conversations. Claude Code needs its mod, in Agents.", control: promptBox),
            SettingsChrome.row("Memory on the iPhone", "Read and change what your agents remember.",
                               control: memoryBox),
            SettingsChrome.row("Preview of local pages", "Open the pages your agents serve on this Mac.", control: previewBox),
        ])
        mergeCard = SettingsChrome.card([
            SettingsChrome.row("Merging from the iPhone", "One pull request at a time, held and confirmed with Face ID. Needs GitHub's gh, "
                               + "signed in, and pull requests shown, in General.", control: mergeBox),
        ])
        moreCard = SettingsChrome.card([
            SettingsChrome.row("Advanced", "Notifications, merging, and a relay of your own.", control: moreButton),
        ])
        footnote = SettingsChrome.header("Allowing, prompts and changes ask for Face ID. Far-reaching requests stay here.")
        intro = SettingsChrome.header("See your agents on your iPhone, answer them and stop them. It talks to this Mac "
                                      + "encrypted, with no account of ours.")
        return [
            goneCard, intro, getCard, door,
            problem, pairCard, laterCard, codeCard, phones, accessCard, moreCard, relay, push.view, mergeCard, footnote,
        ]
    }

    /// Where to get the app, for the iPhone's own camera.
    private func getting() -> NSView {
        let code = NSImageView(image: QRCode.image(Self.appStore) ?? NSImage())
        code.imageScaling = .scaleProportionallyUpOrDown
        code.translatesAutoresizingMaskIntoConstraints = false
        code.widthAnchor.constraint(equalToConstant: 88).isActive = true
        code.heightAnchor.constraint(equalToConstant: 88).isActive = true
        code.setAccessibilityLabel("Code that opens the App Store on your iPhone")
        let title = NSTextField(labelWithString: "1. Get the app")
        title.font = .systemFont(ofSize: 13.5)
        let how = SettingsChrome.caption("Point your iPhone's camera at the code. It opens AgentBar in the App Store.")
        SettingsChrome.fit(how, to: 300)
        let side = NSStackView(views: [title, how])
        side.orientation = .vertical
        side.alignment = .leading
        side.spacing = SettingsChrome.Space.tight
        let all = NSStackView(views: [code, side])
        all.alignment = .centerY
        all.spacing = SettingsChrome.Space.gap
        return all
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
        if !paired.isEmpty { gone.said() }
        onBox.state = on ? .on : .off
        draw(code: hub.offer.flatMap { QRCode.image($0.text) })
        problem.stringValue = on ? hub.problem ?? "" : ""
        list(paired, on: on)
        for (box, set) in [(promptBox!, PhoneHub.Prefs.prompts), (memoryBox!, PhoneHub.Prefs.memory), (previewBox!, PhoneHub.Prefs.preview), (mergeBox!, PhoneHub.Prefs.merges)] {
            box.state = set ? .on : .off
        }
        awayBox.state = hub.offersAnywhere ? .on : .off
        awayBox.isEnabled = hub.mail.present()
        anywhere = Self.anywhere(there: hub.mail.present(), on: hub.offersAnywhere, paired: !paired.isEmpty, trouble: hub.mail.trouble, missing: hub.live.missing)
        draw(relay: URL(string: PhoneHub.Prefs.relay)?.host)
        push.reload()
        show(!on ? .off : hub.offer != nil ? .code : paired.isEmpty ? .pair : .paired)
    }

    /// Only what this step is about. Internal for the tests.
    func show(_ step: Step, more open: Bool? = nil) {
        if let open { more = open }
        let extra = step == .paired || step == .pair
        problem.isHidden = problem.stringValue.isEmpty
        goneCard.isHidden = !gone.isToSay || step == .code || step == .paired
        // The two steps, until one is paired. One paired and kept out needs neither.
        let first = step == .off && !anyone
        getCard.isHidden = !(first || step == .pair)
        pairCard.isHidden = step != .pair
        laterCard.isHidden = !first
        codeCard.isHidden = step != .code
        // Who has paired one knows what it is for.
        intro.isHidden = step == .paired
        draw(anywhere: extra ? anywhere : nil)
        for v in [accessCard, footnote] { v?.isHidden = step != .paired }
        phones.isHidden = !(step == .paired || step == .off && anyone)
        moreCard.isHidden = !extra
        for v in [relay, push.view] { v.isHidden = !extra || !more }
        mergeCard.isHidden = step != .paired || !more
        moreButton.title = more ? "Hide" : "Show"
    }

    /// Internal for the picture of the page.
    func draw(code: NSImage?) { qr.image = code }

    /// The line under the switch: what it does, or what is in the way.
    static func anywhere(there: Bool, on: Bool, paired: Bool, trouble: MailTrouble?, missing: String?) -> String {
        guard there else { return "Not in this copy of AgentBar: it was built without iCloud." }
        guard on else { return "Through your own iCloud, encrypted, when you are not on the same Wi-Fi." }
        switch paired ? trouble : nil {
        case .signedOut: return "Sign in to iCloud on this Mac, with the same Apple Account as on your iPhone."
        case .full: return "Your iCloud storage is full. Make some room there."
        case .offline, .busy, .gone: return "iCloud does not answer right now. AgentBar keeps trying."
        case .absent: return "Apple does not let this copy of AgentBar use iCloud."
        case nil: break
        }
        return missing.map { "Through your own iCloud, encrypted. For conversations and screens also: \($0)" }
            ?? "Through your own iCloud, and a short line over Cloudflare for screens. Both encrypted."
    }

    /// Internal for the tests. Nil leaves the second switch out.
    func draw(anywhere text: String?) {
        guard text ?? "" != doored else { return }
        doored = text ?? ""
        SettingsChrome.fill(door, [SettingsChrome.card(
            [SettingsChrome.row("Let my iPhone connect", "With AgentBar for iPhone, from the App Store.", control: onBox)]
            + (text.map { [SettingsChrome.row("Reach this Mac from anywhere", $0, control: awayBox)] } ?? []))])
    }

    func draw(relay host: String?) {
        let text = host.map { "Through \($0). It sees only encrypted data." } ?? "None. You need one only without iCloud and Tailscale."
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
    @objc private func toggleAway() { PhoneHub.Prefs.anywhere = awayBox.state == .on; PhoneHub.shared.apply() }
    // Memory follows the prompts until it is set, so its switch may move with theirs.
    @objc private func togglePrompts() { PhoneHub.Prefs.prompts = promptBox.state == .on; PhoneHub.shared.apply(); reload() }
    @objc private func toggleMemory() { PhoneHub.Prefs.memory = memoryBox.state == .on; PhoneHub.shared.apply() }
    @objc private func togglePreview() { PhoneHub.Prefs.preview = previewBox.state == .on; PhoneHub.shared.apply() }
    @objc private func toggleMerges() { PhoneHub.Prefs.merges = mergeBox.state == .on; PhoneHub.shared.apply() }
    @objc private func toggleMore() { more.toggle(); reload() }
    @objc private func closeGone() { gone.said(); reload() }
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

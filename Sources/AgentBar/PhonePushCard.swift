import Cocoa
import UniformTypeIdentifiers

/// Settings ▸ iPhone App, the notifications: whether they can be sent, the owner's Apple
/// push key (`ApplePushKey`), and a test. What to be told about is chosen on the phone.
final class PhonePushCard: NSObject {
    private let status = SettingsChrome.caption("")
    private let keyLabel = NSTextField(labelWithString: "")
    private lazy var testButton = SettingsChrome.smallButton("Send a Test", target: self, action: #selector(test))
    private lazy var keyButton = SettingsChrome.smallButton("Add…", target: self, action: #selector(changeKey))
    /// What the last test came to, until something else changes.
    private var tested: (said: String, about: String)?

    private(set) lazy var view: NSView = {
        SettingsChrome.fit(status, to: SettingsChrome.cardWidth - SettingsChrome.rowInset * 2 - 110)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let line = NSStackView(views: [status, spacer, testButton])
        keyLabel.font = .systemFont(ofSize: 11.5)
        keyLabel.textColor = .secondaryLabelColor
        keyLabel.alignment = .right
        keyLabel.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let key = NSStackView(views: [keyLabel, keyButton])
        key.spacing = SettingsChrome.Space.tight
        return SettingsChrome.card([
            SettingsChrome.customRow(line),
            SettingsChrome.row("Apple push key", "Only for who builds the iPhone app with their own developer account. Kept in this Mac's Keychain.", control: key),
        ])
    }()

    private var push: PhonePush { PhoneHub.shared.push }
    private var wishes: [LinkPushWish] { asking.compactMap(\.wish) }
    private var asking: [PhonePairing] { PhoneHub.shared.pairings.all.filter { $0.wish.map { !$0.token.isEmpty || $0.cloud == true } == true } }

    func reload() {
        let on = PhoneHub.Prefs.enabled, key = push.route.key
        let line = Self.line(on: on, state: push.state, paired: PhoneHub.shared.pairings.all.count, wishes: wishes)
        if tested?.about != line { tested = nil }
        status.stringValue = tested?.said ?? line
        status.fittedHeight?.constant = SettingsChrome.measure(status, width: status.preferredMaxLayoutWidth)
        testButton.isEnabled = on && (push.route.ready || push.notes.isUp) && !asking.isEmpty
        keyLabel.stringValue = key?.keyID ?? ""
        keyButton.title = key == nil ? "Add…" : "Remove…"
        keyButton.isEnabled = on
    }

    /// What happens to them right now, by what each phone has asked for and in its own words.
    static func line(on: Bool, state: LinkPushState, paired: Int, wishes: [LinkPushWish], now: Date = Date()) -> String {
        if !on { return "Notifications on the iPhone. Off with the switch above." }
        // Through iCloud a place is made when a phone asks, so before that there is nothing wrong.
        if !state.ready, state.cloud == nil || !state.problem.isEmpty { return state.problem.hasPrefix("Notifications need") ? "To send notifications, add an Apple push key." : state.problem + "." }
        if paired == 0 { return "Ready to send notifications once an iPhone is paired." }
        if wishes.isEmpty { return "Ready. Turn notifications on in the AgentBar app on your iPhone." }
        if !state.ready, !wishes.contains(where: { $0.cloud == true }) { return "Open AgentBar on your iPhone once, so that notifications can come through your iCloud." }
        let t = now.timeIntervalSince1970
        if let until = wishes.compactMap(\.mutedUntil).min(), wishes.allSatisfy({ ($0.mutedUntil ?? 0) > t }) {
            return "Muted on your iPhone until \(Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened))."
        }
        if wishes.allSatisfy(\.kinds.isEmpty) { return "Nothing is chosen on your iPhone, so nothing is sent." }
        return wishes.contains { !$0.onlyAway } ? "Notifications go to your iPhone, also while you are at this Mac."
            : "Notifications go to your iPhone while you are away from this Mac."
    }

    @objc private func test() {
        let about = Self.line(on: true, state: push.state, paired: PhoneHub.shared.pairings.all.count, wishes: wishes)
        for p in asking {
            push.test(p.id) { [weak self] wrong in
                guard let self else { return }
                self.tested = (wrong.map { $0 + "." } ?? "Apple took the test. It should be on your iPhone now.", about)
                self.reload()
            }
        }
    }

    @objc private func changeKey() {
        guard push.route.key != nil else { PhonePushKeyForm().run { [weak self] k in self?.push.use(k); self?.reload() }; return }
        let a = NSAlert()
        a.messageText = "Remove the Apple push key?"
        a.informativeText = "This Mac stops sending notifications to your iPhone. The key itself stays valid until you revoke it in your Apple developer account."
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        guard ApplePushKey.store.delete() else {
            let e = NSAlert()
            e.alertStyle = .warning
            e.messageText = "It could not be removed"
            e.informativeText = "The Keychain refused. Open Keychain Access and delete com.michalstrnadel.agentbar.apns."
            e.runModal()
            return
        }
        push.use(nil)
        reload()
    }
}

/// Asks for the .p8 file, its Key ID and the Team ID, and says what is wrong with them.
final class PhonePushKeyForm: NSObject {
    private let keyID = NSTextField(string: ""), teamID = NSTextField(string: "")
    private let fileLabel = NSTextField(labelWithString: "No file chosen")
    private var pem = ""

    static let how = """
        1. Open Certificates, Identifiers & Profiles in your Apple developer account, then Keys.
        2. Add a key with Apple Push Notifications service switched on, for Sandbox & Production.
        3. Download it. Apple lets you do that once.

        It must be the team that signed AgentBar on your iPhone. The key stays in this Mac's Keychain; Apple only ever sees signatures made with it.
        """

    private(set) lazy var view: NSView = {
        let choose = NSButton(title: "Choose File…", target: self, action: #selector(choose))
        let open = NSButton(title: "Open Apple Developer", target: self, action: #selector(site))
        for b in [choose, open] { b.controlSize = .small; b.bezelStyle = .rounded }
        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.textColor = .secondaryLabelColor
        for f in [keyID, teamID] { f.placeholderString = "Ten letters and digits"; f.widthAnchor.constraint(equalToConstant: 190).isActive = true }
        fileLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
        let file = NSStackView(views: [choose, fileLabel])
        func label(_ s: String) -> NSTextField { let l = NSTextField(labelWithString: s); l.alignment = .right; return l }
        let grid = NSGridView(views: [[label("Key file"), file], [label("Key ID"), keyID], [label("Team ID"), teamID]])
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        let stack = NSStackView(views: [open, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        stack.frame.size.width = 380
        return stack
    }()

    func run(done: (ApplePushKey) -> Void) {
        var wrong: String?
        while true {
            let a = NSAlert()
            a.messageText = "Add an Apple push key"
            a.informativeText = wrong.map { $0 + "\n\n" + Self.how } ?? Self.how
            a.accessoryView = view
            a.addButton(withTitle: "Add")
            a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = keyID
            guard a.runModal() == .alertFirstButtonReturn else { return }
            do {
                let k = try ApplePushKey(pem: pem, keyID: keyID.stringValue, teamID: teamID.stringValue)
                try k.save()
                done(k)
                return
            } catch { wrong = (error as? ApplePushKey.Problem)?.words ?? error.localizedDescription }
        }
    }

    @objc private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "p8") ?? .data]
        p.message = "Choose the AuthKey file you downloaded from Apple"
        guard p.runModal() == .OK, let url = p.url else { return }
        pem = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        fileLabel.stringValue = url.lastPathComponent
        if keyID.stringValue.isEmpty { keyID.stringValue = ApplePushKey.keyID(fromFile: url.lastPathComponent) ?? "" }
    }

    @objc private func site() { NSWorkspace.shared.open(URL(string: "https://developer.apple.com/account/resources/authkeys/list")!) }
}

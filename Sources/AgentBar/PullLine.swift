import AppKit

/// A session's pull request where the session is drawn: quiet text on the island's row, a
/// line under the menu's, and an item on the right-click menu. Each opens the page in the
/// browser and does nothing else (`PullRequests`).
final class PullLine: NSTextField {
    private let pull: LinkPull

    /// Nil when there is none, or nobody let AgentBar ask.
    static func make(for s: Session, size: CGFloat = 10) -> PullLine? {
        PullOpener.pull(for: s).map { PullLine($0, size: size) }
    }

    private init(_ p: LinkPull, size: CGFloat) {
        pull = p
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        stringValue = p.name
        font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        textColor = IslandInk.quiet
        lineBreakMode = .byClipping
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        toolTip = p.text + ". Click to open it."
        setAccessibilityRole(.link)
        setAccessibilityLabel("Open " + p.text)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Taken here, not passed to the row: a click on it is not a jump.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        PullOpener.open(pull)
    }
    override func accessibilityPerformPress() -> Bool { PullOpener.open(pull); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

final class PullOpener: NSObject {
    static let shared = PullOpener()

    /// Being drawn is what makes it worth asking about.
    static func pull(for s: Session) -> LinkPull? {
        PullRequests.shared.look(AgentActions.currentSessions())
        return PullRequests.shared.pull(for: s)
    }

    static func open(_ p: LinkPull) { if let u = p.page { NSWorkspace.shared.open(u) } }

    @objc func openPull(_ sender: NSMenuItem) { if let p = sender.representedObject as? LinkPull { Self.open(p) } }

    static func item(for s: Session) -> NSMenuItem? {
        guard let p = pull(for: s) else { return nil }
        let i = NSMenuItem(title: "Open " + p.text, action: #selector(openPull(_:)), keyEquivalent: "")
        i.target = shared
        i.representedObject = p
        i.identifier = NSUserInterfaceItemIdentifier(tag(s.id, p))
        i.toolTip = "The pull request of this session's branch. Opens in your browser."
        return i
    }
    /// What the line stands for, so an open menu can tell one it shows from one it lacks.
    static func tag(_ id: String, _ p: LinkPull) -> String { "pull:\(id):\(p.text)" }

    static func adding(to menu: NSMenu?, for s: Session) -> NSMenu? {
        guard let i = item(for: s) else { return menu }
        let out = menu ?? NSMenu()
        out.addItem(i)
        if let f = fixing(s) { out.addItem(f) }
        return out
    }

    /// What the person switched on from their iPhone can be seen here, and switched off.
    static func fixing(_ s: Session, _ itself: FixItself = .shared) -> NSMenuItem? {
        guard itself.on.contains(s.id) else { return nil }
        let i = NSMenuItem(title: "Fixes Failing Checks by Itself", action: #selector(endFixing(_:)), keyEquivalent: "")
        i.target = shared
        i.representedObject = s.id
        i.state = .on
        i.toolTip = "Switched on from your iPhone, for this session. Click to switch it off."
        return i
    }
    @objc func endFixing(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        FixItself.shared.set(false, id, among: PhoneHub.shared.sessions(), via: "app") { _, _ in }
    }
}

/// Its switch, in Settings ▸ General beside the one about two sessions on one file.
final class PullSwitch: NSObject {
    static let shared = PullSwitch()
    private lazy var box = SettingsChrome.toggle(target: self, action: #selector(flip))

    func row() -> NSView {
        box.state = PullRequests.isOn ? .on : .off
        return SettingsChrome.row("Show each branch's pull request",
                                  "Its number and how it goes, on the row and on a paired iPhone. AgentBar asks GitHub through your "
                                  + "own gh, only while the row is on screen.", control: box)
    }
    @objc private func flip() { PullRequests.isOn = box.state == .on }
}

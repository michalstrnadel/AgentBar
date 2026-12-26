import Cocoa

/// The words around a line that says an agent goes round in circles (`StuckWatch`).
extension Stuck {
    static let glyph = "arrow.triangle.2.circlepath"
    var help: String {
        let what: String
        switch kind {
        case .test: what = "The same test keeps failing in this turn"
        case .command, .edit, .call: what = "It keeps doing the same thing, and it keeps failing the same way"
        case .loop: what = "It repeats the same few steps and gets the same back"
        case .long: what = "Far longer than your turns usually take, and it has changed nothing"
        case .cost: what = "Far more than your turns usually cost, and it has changed nothing"
        }
        return what + ". Click to look, and write to it there. AgentBar does not stop it by itself."
    }
}

/// The line under such a row in the island: "Same test failed 6 times", and **Stop** at its
/// end. A click on the words brings its terminal forward, where one looks and writes; it
/// answers nothing. Island surface only; the menu has its own (`MenuBuilder.stuckItem`).
final class IslandStuckNote: NSView {
    private let session: Session
    private let onClick: () -> Void
    private let label: NSTextField
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { label.textColor = NSColor.white.withAlphaComponent(hovered ? 0.92 : 0.7) } }
    private static let mark: NSImage? = NSImage(systemSymbolName: Stuck.glyph, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
        .map { IconRenderer.tint($0, with: IconRenderer.legibleOnDark(IconRenderer.amberDot)) }

    /// `stop` is nil where this one session cannot be stopped (`StopOne.offer`).
    init(session: Session, stuck: Stuck, stop: NSMenuItem?, onClick: @escaping () -> Void) {
        self.session = session
        self.onClick = onClick
        label = NSTextField(labelWithString: stuck.text)
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 11)
        label.textColor = NSColor.white.withAlphaComponent(0.7)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityElement(false)
        addSubview(label)
        var end = trailingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 10)
        if let stop {
            let b = NSButton(title: "Stop", target: self, action: #selector(stopIt))
            b.isBordered = false
            b.attributedTitle = NSAttributedString(string: "Stop", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.92)])
            b.toolTip = stop.toolTip
            b.setAccessibilityLabel("Stop this session")
            b.translatesAutoresizingMaskIntoConstraints = false
            addSubview(b)
            NSLayoutConstraint.activate([
                b.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                b.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            ])
            end = b.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 10)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: IslandCollisionNote.textInset),
            end,
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        toolTip = stuck.help
        // A group, so that VoiceOver reaches the words and the button both.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(session.agent.name): \(stuck.text)")
        setAccessibilityHelp("Press to bring its terminal forward")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard let m = Self.mark else { return }
        m.draw(in: NSRect(x: IslandCollisionNote.textInset - 5 - m.size.width, y: (label.frame.midY - m.size.height / 2).rounded(),
                          width: m.size.width, height: m.size.height))
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func menu(for event: NSEvent) -> NSMenu? { StopMenu.shared.adding(to: nil, for: session) }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }

    @objc private func stopIt() { StopMenu.shared.stop(session.id) }
}

extension MenuBuilder {
    /// The same line in the menu. Its action is the row's own look at the terminal; stopping
    /// it is the line after (`StopMenu`). Menu surface only.
    static func stuckItem(for s: Session, controller: StatusItemController?) -> NSMenuItem? {
        guard let stuck = s.stuck else { return nil }
        let item = NSMenuItem(title: "", action: #selector(StatusItemController.collisionNoteClicked(_:)), keyEquivalent: "")
        item.target = controller
        item.representedObject = CollisionTarget(sessionID: s.id)
        item.attributedTitle = NSAttributedString(string: stuck.text, attributes: [
            .font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        item.image = inMarkColumn(Stuck.glyph, for: s)
        item.toolTip = stuck.help
        item.setAccessibilityLabel("\(s.agent.name): \(stuck.text)")
        return item
    }

    static func stuckStopItem(for s: Session) -> NSMenuItem? {
        guard s.stuck != nil, let item = StopMenu.shared.item(for: s) else { return nil }
        item.attributedTitle = NSAttributedString(string: item.title, attributes: [
            .font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        item.image = inMarkColumn("stop.circle", for: s)
        return item
    }

    private static func inMarkColumn(_ symbol: String, for s: Session) -> NSImage? {
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular)) else { return nil }
        let img = NSImage(size: NSSize(width: menuMark(for: s.agent).size.width, height: glyph.size.height), flipped: false) { r in
            glyph.draw(in: NSRect(x: r.maxX - glyph.size.width, y: 0, width: glyph.size.width, height: glyph.size.height))
            return true
        }
        img.isTemplate = true
        return img
    }
}

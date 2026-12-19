import Cocoa

/// The note under a colliding row in the island: marker, then "also editing
/// auth.ts: Codex · AgentBar". A click brings the other session forward
/// (`AgentActions.bringForward`) — it never answers or pauses either one. A
/// right-click offers to move the row's own session to a worktree (`LaneMenu`).
/// Island surface only; the menu draws its own (`MenuBuilder.collisionItem`).
final class IslandCollisionNote: NSView {
    private let mark: Collisions.Mark
    private let session: Session?
    private let onClick: () -> Void
    private let label: NSTextField
    private var tracking: NSTrackingArea?
    private var hovered = false {
        didSet { label.textColor = hovered ? NSColor.white.withAlphaComponent(0.92) : textColor }
    }
    /// Quieter than the rows: the marker carries the colour, the words stay grey.
    private var textColor: NSColor {
        mark.kind == .file ? NSColor.white.withAlphaComponent(0.7) : IslandInk.quiet
    }

    /// Text starts at the rows' text column: leading 10 + mark box 20 + gap 10.
    static let textInset: CGFloat = 10 + IslandRowView.markBox + 10

    init(mark: Collisions.Mark, session: Session? = nil, onClick: @escaping () -> Void) {
        self.mark = mark
        self.session = session
        self.onClick = onClick
        label = NSTextField(labelWithString: mark.note)
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 11)
        label.textColor = textColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        toolTip = mark.tooltip(now: Date().timeIntervalSince1970)
            + (session.map(Lanes.canMove) == true ? "\nRight-click to move this session to its own worktree." : "")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(mark.spoken)
        setAccessibilityHelp("Brings \(mark.others[0].who)'s terminal forward")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        // Beside the label's line, just left of the text column.
        let s = CollisionMarker.size
        let r = NSRect(x: Self.textInset - 7 - s, y: (label.frame.midY - s / 2).rounded(), width: s, height: s)
        CollisionMarker.draw(mark.kind, in: r, color: CollisionMarker.islandColor(mark.kind))
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate],
                               owner: self, userInfo: nil)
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
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick()
    }
    /// Right-click: the click's own action named, then the lane.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let session, let lane = LaneMenu.shared.item(for: session) else { return nil }
        let menu = NSMenu()
        let forward = NSMenuItem(title: "Bring \(mark.others[0].who) Forward", action: #selector(bringForward),
                                 keyEquivalent: "")
        forward.target = self
        menu.addItem(forward)
        menu.addItem(.separator())
        menu.addItem(lane)
        return menu
    }

    @objc private func bringForward() { onClick() }

    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}

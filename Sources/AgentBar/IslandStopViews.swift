import AppKit

/// The footer's stop button: the island's brake, where the gamepad was. Quiet at
/// rest like every footer glyph; red only under the pointer, because red is kept for
/// stop and trips and nothing else. One click stops — a brake that asks first is
/// late — and the stopped island says plainly how to undo it.
final class StopButton: NSButton {
    private var tracking: NSTrackingArea?

    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: "Stop all agents")
        self.target = target
        self.action = action
        isBordered = false
        imagePosition = .imageOnly
        symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        contentTintColor = NSColor.white.withAlphaComponent(0.55)
        toolTip = "Stop all agents — every next tool call is refused and running commands freeze. Resume by holding."
        setAccessibilityLabel("Stop all agents")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with event: NSEvent) { contentTintColor = .systemRed }
    override func mouseExited(with event: NSEvent) { contentTintColor = NSColor.white.withAlphaComponent(0.55) }
}

/// What the open island is while stopped: one line and one way out. Every row is
/// gone on purpose — nothing on it can be acted on until the person resumes, and a
/// list of sessions that cannot move is noise. Detail stays one line long; the
/// ledger has the rest.
final class IslandStoppedView: NSView {
    init(agents: Int, state: PauseSwitch.State, width: CGFloat, onResume: @escaping () -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let mark = NSImageView(image: NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)!)
        mark.symbolConfiguration = .init(pointSize: 11, weight: .bold)
        mark.contentTintColor = .systemRed
        mark.setContentHuggingPriority(.required, for: .horizontal)

        let title = NSTextField(labelWithString: PauseSwitch.headline(agents: agents))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white

        let detail = NSTextField(labelWithString: PauseSwitch.detail(state))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = IslandInk.quiet
        detail.lineBreakMode = .byTruncatingTail

        let resume = HoldButton(title: "resume", hint: nil, hold: 0.8, onCommit: onResume)
        resume.toolTip = "Hold to let every agent go on. Frozen commands continue where they stopped."
        resume.setAccessibilityHelp("Press and hold to resume all agents")

        let head = NSStackView(views: [mark, title])
        head.spacing = 6
        let stack = NSStackView(views: [head, detail, resume])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            resume.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(title.stringValue). \(detail.stringValue)")
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}

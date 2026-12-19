import AppKit

/// A row's dev server: `localhost:5173`, quiet text, `+1` when the session started
/// more than one. A click opens the first in the default browser; the tooltip lists
/// them all. Nothing else — it is a link, not a status.
final class PortLine: NSTextField {
    private let ports: [Int]

    /// Nil when the session listens on nothing. A factory rather than a failable
    /// init: an AppKit view that fails before `super.init` crashes in `dealloc`.
    static func make(ports: [Int], size: CGFloat = 10) -> PortLine? {
        guard let text = AgentPorts.label(ports) else { return nil }
        return PortLine(ports: ports, text: text, size: size)
    }

    private init(ports: [Int], text: String, size: CGFloat) {
        self.ports = ports
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        stringValue = text
        font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        textColor = IslandInk.quiet
        lineBreakMode = .byClipping
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let all = ports.map { "localhost:\($0)" }.joined(separator: ", ")
        toolTip = (ports.count > 1 ? "Listening on \(all).\n" : "")
            + "Click to open localhost:\(ports[0]) in your browser."
        setAccessibilityRole(.link)
        setAccessibilityLabel("Open localhost:\(ports[0]) in the browser")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Taken here, not passed to the row: a click on the port is not a jump.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        open()
    }
    override func accessibilityPerformPress() -> Bool { open(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    private func open() {
        guard let url = AgentPorts.url(ports[0]) else { return }
        NSWorkspace.shared.open(url)
    }
}

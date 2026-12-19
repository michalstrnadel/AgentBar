import AppKit

/// The hero row's rewind line: `↺ 2 min · +320 −80`. Quiet text, not a chip — it is
/// reassurance, not news. When the last point was taken, and what this session's
/// turn changed since it began. Outside a git work tree it says, while the session
/// works, that nothing is being kept. A click opens the Rewind page; the line itself
/// changes nothing.
final class RewindLine: NSTextField {
    private let session: Session

    /// Nil when there is nothing honest to say yet (no status fetched, or a resting
    /// session in a project rewind does not cover).
    init?(session s: Session, cache: RewindStatusCache = .shared) {
        guard RewindMenu.canRewind(s), let status = cache.status(for: s) else { return nil }
        let text: String
        let tip: String
        if status.isProtected, let last = status.lastPoint {
            text = ["↺ " + Rewind.age(last), Rewind.delta(status)].compactMap { $0 }.joined(separator: " · ")
            tip = "Last rewind point \(Rewind.ago(last))"
                + (status.files > 0 ? "; this turn changed \(status.files) file\(status.files == 1 ? "" : "s")" : "")
                + ".\nClick to see the points and go back to one."
        } else if !status.isProtected, s.state.isWorking {
            text = "not protected"
            tip = "Not a git project, so no rewind points are kept here."
        } else {
            return nil
        }
        session = s
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        stringValue = text
        font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        textColor = IslandInk.quiet
        lineBreakMode = .byClipping
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        toolTip = tip
        setAccessibilityRole(.button)
        setAccessibilityLabel(tip.replacingOccurrences(of: "\n", with: " "))
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Taken here, not passed to the row: a click on the line is not a jump.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        WrapWindow.shared.showRewind(session: session)
    }
    override func accessibilityPerformPress() -> Bool {
        WrapWindow.shared.showRewind(session: session)
        return true
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

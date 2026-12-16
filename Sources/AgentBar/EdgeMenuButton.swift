import Cocoa

/// The round ⋯ button under the rail.
final class EdgeMenuButton: NSButton {
    private let disc = CAShapeLayer()

    init() {
        let side = EdgeLayout.menuSize
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        refusesFirstResponder = true
        wantsLayer = true
        let circle = CGPath(ellipseIn: bounds, transform: nil)
        disc.path = circle
        disc.fillColor = NSColor.black.cgColor
        EdgeRailView.castShadow(from: disc)
        disc.shadowPath = circle
        layer?.masksToBounds = false
        layer?.addSublayer(disc)
        // Three dots rather than the symbol: a layer needs no image of its own.
        for x in [-5, 0, 5] as [CGFloat] {
            let dot = CAShapeLayer()
            dot.path = CGPath(ellipseIn: CGRect(x: side / 2 + x - 1.4, y: side / 2 - 1.4,
                                                width: 2.8, height: 2.8), transform: nil)
            dot.fillColor = NSColor.white.withAlphaComponent(0.8).cgColor
            disc.addSublayer(dot)
        }
        toolTip = "More"
        setAccessibilityLabel("AgentBar menu")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {}
}

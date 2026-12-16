import Cocoa

/// One agent in the rail.
struct EdgeRing: Equatable {
    let agentID: String
    var name: String
    /// Of the window about to run out. Nil when the provider publishes no limit,
    /// and then there is no arc at all rather than an empty one.
    var usedPercent: Double?
    var caption: String
    var waiting: Bool

    /// "73%", the caption of an agent whose provider says how much is spent.
    static func percent(_ used: Double) -> String {
        guard used.isFinite else { return "" }
        return "\(Int(min(100, max(0, used)).rounded()))%"
    }

    /// The same thresholds as the menu's meters (`UsageMeterView`).
    static func colour(used: Double, brand: NSColor) -> NSColor {
        switch used {
        case 95...: return .systemRed
        case 80...: return .systemOrange
        default:    return IconRenderer.legibleOnDark(brand)
        }
    }

    var spoken: String {
        let state = usedPercent.map { Self.percent($0) + " used" } ?? caption
        return ([name, state] + (waiting ? ["waiting for you"] : [])).joined(separator: ", ")
    }
}

/// An agent's ring: how much is spent around its living mark, and a word below.
/// All layers, so a sprite frame swaps one picture and redraws nothing, and the
/// whole ring can be scaled while the rail unrolls.
final class EdgeRingButton: NSButton {
    static let radius: CGFloat = 22

    private(set) var ring: EdgeRing
    private let art = CALayer()
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private let mark = EdgeMarkLayer()
    private let badge = CAShapeLayer()
    private let caption = CATextLayer()

    init(ring: EdgeRing) {
        self.ring = ring
        super.init(frame: NSRect(x: 0, y: 0, width: EdgeLayout.railWidth, height: EdgeLayout.cell))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        refusesFirstResponder = true
        wantsLayer = true
        layer?.addSublayer(art)
        // Laid out around the ring's centre; `place` puts that where it belongs.
        for (shape, colour) in [(track, NSColor.white.withAlphaComponent(0.15)), (arc, .white)] {
            let circle = CGMutablePath()
            circle.addArc(center: .zero, radius: Self.radius, startAngle: .pi / 2,
                          endAngle: -1.5 * .pi, clockwise: true)
            shape.path = circle
            shape.lineWidth = 3.5
            shape.lineCap = .round
            shape.fillColor = nil
            shape.strokeColor = colour.cgColor
            art.addSublayer(shape)
        }
        art.addSublayer(mark)
        badge.path = CGPath(ellipseIn: CGRect(x: 12, y: 12, width: 10, height: 10), transform: nil)
        badge.fillColor = IconRenderer.amberDot.cgColor
        // The black around the dot cuts it out of the ring it sits on.
        badge.strokeColor = NSColor.black.cgColor
        badge.lineWidth = 5
        let dot = CAShapeLayer()
        dot.path = badge.path
        dot.fillColor = badge.fillColor
        badge.addSublayer(dot)
        art.addSublayer(badge)
        caption.alignmentMode = .center
        caption.truncationMode = .end
        caption.frame = CGRect(x: -33, y: -43, width: 66, height: 16)
        art.addSublayer(caption)
        show(ring)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The panel is never key, so the first click has to be the click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {}
    /// A button is flipped by default; the layers here are laid out y-up.
    override var isFlipped: Bool { false }

    func show(_ ring: EdgeRing) {
        self.ring = ring
        let used = ring.usedPercent.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
        let brand = Agent.byID(ring.agentID, name: ring.name).brand
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.isHidden = (used ?? 0) <= 0
        arc.strokeEnd = CGFloat(used ?? 0) / 100
        EdgeMark.dark.performAsCurrentDrawingAppearance {
            arc.strokeColor = EdgeRing.colour(used: used ?? 0, brand: brand).cgColor
        }
        badge.isHidden = !ring.waiting
        let ink = ring.waiting ? IconRenderer.amberDot
            : used == nil ? IslandInk.quiet : NSColor.white.withAlphaComponent(0.92)
        caption.string = NSAttributedString(string: ring.caption, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: ink,
        ])
        CATransaction.commit()
        setAccessibilityLabel(ring.spoken)
        setAccessibilityHelp("Opens this agent in the full panel")
    }

    func show(mark image: NSImage?, scale: CGFloat) {
        caption.contentsScale = scale
        mark.show(image, at: .zero, scale: scale)
    }

    /// Called per frame: the ring's centre inside this button, and its size and
    /// strength while the rail unrolls.
    func place(centre: CGPoint, size: CGFloat, alpha: CGFloat) {
        art.position = centre
        art.setAffineTransform(CGAffineTransform(scaleX: size, y: size))
        art.opacity = Float(alpha)
        isHidden = alpha <= 0
    }
}

/// A sprite as a layer: whole pixels, no smoothing.
final class EdgeMarkLayer: CALayer {
    override init() {
        super.init()
        magnificationFilter = .nearest
        minificationFilter = .nearest
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Centred on `centre`, moved by less than a pixel so the art's pixels land on
    /// the screen's.
    func show(_ image: NSImage?, at centre: CGPoint, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let picture = image.flatMap({ EdgeMark.picture($0, scale: scale) }) else {
            contents = nil
            return
        }
        contents = picture.image
        contentsScale = scale
        let w = picture.size.width, h = picture.size.height
        frame = CGRect(x: ((centre.x - w / 2) * scale).rounded() / scale,
                       y: ((centre.y - h / 2) * scale).rounded() / scale, width: w, height: h)
    }
}

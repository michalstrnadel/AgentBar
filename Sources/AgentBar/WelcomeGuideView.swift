import Cocoa

/// The character in the welcome window's header: the same body and eyes as the menu
/// bar's (`CharacterArt`), drawn larger, hanging from a hairline the way it hangs from
/// the menu bar. Fed frames by a `CharacterDriver` of the window's own.
///
/// A picture only: it takes no click, and what it shows is a reaction to something
/// the person just did on the page (`WelcomeWindow.react`). Lime when the character's
/// colour is White, as in the menu bar's Color mode; otherwise the colour picked.
final class WelcomeGuideView: NSView {
    var pose: CharacterFrame? { didSet { if pose != oldValue { needsDisplay = true } } }

    static let size = NSSize(width: 64, height: 64)

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("AgentBar's character")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Where the eyes are, in screen coordinates — what the driver measures the
    /// pointer from.
    var eyesOnScreen: NSPoint? {
        guard let window else { return nil }
        let local = NSPoint(x: bounds.midX, y: bounds.minY + 24)
        return window.convertPoint(toScreen: convert(local, to: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        // The line it hangs from.
        NSColor.separatorColor.setFill()
        NSRect(x: 4, y: 0, width: bounds.width - 8, height: 1).fill()
        guard let f = pose, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let face = f.face.sanitized
        let s = bounds.width / CharacterArt.viewBox.width
        let ink = CharacterColor.chosen
        let body = ink == .white ? CharacterArt.lime : ink.ink
        ctx.saveGState()
        ctx.scaleBy(x: s, y: s)
        // Squash about the top edge it hangs from, as in the menu bar.
        let sq = CGFloat(face.squash)
        ctx.translateBy(x: 50, y: 0)
        ctx.scaleBy(x: 1 / sq.squareRoot(), y: sq)
        ctx.translateBy(x: -50, y: 0)
        ctx.addPath(CharacterArt.bodyPath(length: CGFloat(face.length)))
        ctx.setFillColor(body.cgColor)
        ctx.fillPath()
        ctx.addPath(CharacterArt.bodyPath(length: CGFloat(face.length)))
        ctx.clip()
        ctx.setFillColor(NSColor.black.cgColor)
        CharacterArt.drawEyes(face, openness: f.openness, lift: CGFloat(f.slide) * CharacterArt.menuBarSlide,
                              in: ctx)
        ctx.restoreGState()
    }
}

import Cocoa

/// Draws the character as paths, never a bitmap: the whole body for the menu bar, and
/// the eyes alone for the island, whose black resting shape under the notch already is
/// the body. Any `CharacterFrame` — any face the springs are passing through — draws.
///
/// The geometry is the brand glyph's, in its 100 × 80 view box with y down: the body
/// spans x 14…86 from the top edge to the bottom, its lower corners rounded by 18; the
/// eyes at rest are 12 × 20 pills (radius 6) centred at x 37 and 63, y 46.
enum CharacterArt {
    static let viewBox = NSSize(width: 100, height: 80)
    static let body = NSRect(x: 14, y: 0, width: 72, height: 80)
    static let bodyCorner: CGFloat = 18
    static let eyeHomes: [CGPoint] = [CGPoint(x: 37, y: 46), CGPoint(x: 63, y: 46)]
    static let eyeHeight: CGFloat = 20

    /// The brand lime: the body in the menu bar's Color mode, or wherever the person
    /// picked it (`CharacterColor`).
    static let lime = NSColor(srgbRed: 0xB7 / 255.0, green: 0xF3 / 255.0, blue: 0x4A / 255.0, alpha: 1)

    /// The menu bar mark's height in points, a hair under the agents' 17 pt marks: a
    /// solid shape reads heavier than their pixel art at the same height. It covers a
    /// few units more than the body, room for a breath to lengthen it.
    static let menuBarHeight: CGFloat = 16
    static let menuBarUnits: CGFloat = 84
    static var menuBarScale: CGFloat { menuBarHeight / menuBarUnits }
    /// Room either side for the body to widen as it squashes.
    static let menuBarWidthUnits: CGFloat = 84
    /// The menu bar takes the character's frames at half the island's rate, 15 a
    /// second. Every new status item image is drawn again for each display's menu bar
    /// and sent across to the system; at 30 a second that was most of what the
    /// character cost, and a 16 pt glyph reads the same at 15 (the agents' own marks
    /// animate slower still).
    static let menuBarFrameInterval: CFTimeInterval = 1.0 / 15
    /// The island's mark: as tall as the pill, so eyes sliding up leave through the
    /// pill's top edge into the notch rather than vanishing in the middle of the black.
    static let islandCanvas = NSSize(width: 30, height: 30)
    /// View-box units to points in the island.
    static let islandScale: CGFloat = 0.5

    /// How far a full slide carries the eyes, in view-box units: out of the top of the
    /// body in the menu bar, out of the top of the pill (a point to spare) in the island.
    static let menuBarSlide: CGFloat = 46 + 16 + 6
    static var islandSlide: CGFloat { (islandCanvas.height / 2) / islandScale + 16 + 2 }
    /// The island on a screen edge: the eyes fill its resting dot (`EdgeLayout`, 15 × 22
    /// points) and grow it by nothing — smaller than under the notch, the same face.
    static let edgeCanvas = NSSize(width: 15, height: 22)
    static let edgeScale: CGFloat = 0.27
    static var edgeSlide: CGFloat { (edgeCanvas.height / 2) / edgeScale + 16 + 2 }

    // MARK: - Pixels

    /// The frame rounded to what a surface can actually show — half a point, a pixel on
    /// a Retina screen. Every new image costs a redraw (in the menu bar, one for each
    /// display's copy of the item), and most steps of a spring differ from the last by
    /// less than a pixel; snapped, those frames compare equal and the surface skips them.
    static func snapped(_ frame: CharacterFrame, scale: CGFloat, slideDistance: CGFloat) -> CharacterFrame {
        let unit = 0.5 / Double(scale)
        func step(_ v: Double, _ by: Double) -> Double { (v / by).rounded() * by }
        func eye(_ e: CharacterFace.Eye) -> CharacterFace.Eye {
            var e = e
            e.width = max(unit, step(e.width, unit))
            e.height = max(unit, step(e.height, unit))
            e.radius = step(e.radius, unit / 2)
            e.topLid = step(e.topLid, unit / max(e.height, unit))
            e.bottomCurve = step(e.bottomCurve, unit / max(e.height, unit))
            e.tilt = step(e.tilt, 1)
            e.dx = step(e.dx, unit)
            e.dy = step(e.dy, unit)
            return e
        }
        var f = frame
        f.face.left = eye(frame.face.left)
        f.face.right = eye(frame.face.right)
        f.face.squash = step(frame.face.squash, 0.01)
        f.face.length = step(frame.face.length, unit)
        f.slide = step(frame.slide, unit / Double(slideDistance))
        f.openness = min(1, step(frame.openness, unit / Double(eyeHeight)))
        return f
    }

    static func menuBarFrame(_ frame: CharacterFrame) -> CharacterFrame {
        snapped(frame, scale: menuBarScale, slideDistance: menuBarSlide)
    }

    static func islandFrame(_ frame: CharacterFrame) -> CharacterFrame {
        snapped(frame, scale: islandScale, slideDistance: islandSlide)
    }

    static func edgeFrame(_ frame: CharacterFrame) -> CharacterFrame {
        snapped(frame, scale: edgeScale, slideDistance: edgeSlide)
    }

    // MARK: - Menu bar

    /// The character in the menu bar. With the character's colour left at White: in
    /// System colour a template image — ink body, eyes cut out — so it follows a light
    /// or dark menu bar the way every system mark does, and in Color mode the lime body
    /// with black eyes. With another colour picked, the body is that colour with black
    /// eyes, in either mode: both read on a light bar and a dark one.
    static func menuBarImage(_ frame: CharacterFrame, color: Bool = false,
                             ink: CharacterColor = CharacterColor.chosen) -> NSImage {
        let body: NSColor? = ink != .white ? ink.ink : color ? lime : nil
        let key = MenuKey(frame: frame, body: body == nil ? nil : (ink != .white ? ink.cacheKey : "lime"))
        if let hit = menuBarCache[key] { return hit }
        let image = drawMenuBarImage(frame, body: body)
        if menuBarCache.count >= cacheLimit { menuBarCache.removeAll(keepingCapacity: true) }
        menuBarCache[key] = image
        return image
    }

    private static func drawMenuBarImage(_ frame: CharacterFrame, body: NSColor?) -> NSImage {
        let color = body != nil
        let s = menuBarScale
        let size = NSSize(width: (menuBarWidthUnits * s).rounded(.up), height: menuBarHeight)
        let face = frame.face.sanitized
        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.scaleBy(x: s, y: s)
            // Centre the 100-wide view box on the canvas.
            ctx.translateBy(x: (menuBarWidthUnits - viewBox.width) / 2, y: 0)
            // Squash about the top edge it hangs from: shorter and as much wider.
            let sq = CGFloat(face.squash)
            ctx.translateBy(x: 50, y: 0)
            ctx.scaleBy(x: 1 / sq.squareRoot(), y: sq)
            ctx.translateBy(x: -50, y: 0)
            ctx.addPath(bodyPath(length: CGFloat(face.length)))
            ctx.setFillColor((body ?? .black).cgColor)
            ctx.fillPath()
            // The eyes, clipped to the body so a slide leaves through its top edge.
            ctx.addPath(bodyPath(length: CGFloat(face.length)))
            ctx.clip()
            if color {
                ctx.setFillColor(NSColor.black.cgColor)
            } else {
                ctx.setBlendMode(.destinationOut)
                ctx.setFillColor(NSColor.black.cgColor)
            }
            drawEyes(face, openness: frame.openness, lift: CGFloat(frame.slide) * menuBarSlide, in: ctx)
            return true
        }
        image.isTemplate = !color
        image.accessibilityDescription = "AgentBar"
        return image
    }

    // MARK: - Island

    /// The two eyes alone, in the pill's ink on clear, centred in the pill's height.
    static func islandEyes(_ frame: CharacterFrame, ink: CharacterColor = CharacterColor.chosen) -> NSImage {
        eyes(frame, ink: ink, scale: islandScale, canvas: islandCanvas, slide: islandSlide)
    }

    /// The eyes in the edge island's resting dot, a slide carrying them out of its top.
    static func edgeEyes(_ frame: CharacterFrame, ink: CharacterColor = CharacterColor.chosen) -> NSImage {
        eyes(frame, ink: ink, scale: edgeScale, canvas: edgeCanvas, slide: edgeSlide)
    }

    private static func eyes(_ frame: CharacterFrame, ink: CharacterColor, scale s: CGFloat,
                             canvas size: NSSize, slide: CGFloat) -> NSImage {
        let key = IslandKey(frame: frame, ink: ink.cacheKey, scale: s)
        if let hit = islandCache[key] { return hit }
        let colour = ink.ink
        let face = frame.face.sanitized
        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // The eyes' resting pair centred on the canvas.
            ctx.translateBy(x: size.width / 2 - 50 * s, y: size.height / 2 - 46 * s)
            ctx.scaleBy(x: s, y: s)
            ctx.setFillColor(colour.cgColor)
            drawEyes(face, openness: frame.openness, lift: CGFloat(frame.slide) * slide, in: ctx)
            return true
        }
        image.accessibilityDescription = "AgentBar"
        if islandCache.count >= cacheLimit { islandCache.removeAll(keepingCapacity: true) }
        islandCache[key] = image
        return image
    }

    // MARK: - Cache

    /// Images already drawn, by snapped frame. A blink is the same few frames every
    /// time, and handing a surface the image it had before lets AppKit reuse what it
    /// rendered rather than drawing the paths again. Main thread only.
    /// `body` nil is the template image; otherwise which colour the body was filled with.
    private struct MenuKey: Hashable { let frame: CharacterFrame; let body: String? }
    private struct IslandKey: Hashable { let frame: CharacterFrame; let ink: String; let scale: CGFloat }
    private static var menuBarCache: [MenuKey: NSImage] = [:]
    private static var islandCache: [IslandKey: NSImage] = [:]
    private static let cacheLimit = 256

    // MARK: - Paths (view box, y down)

    static func bodyPath(length: CGFloat = 0) -> CGPath {
        let p = CGMutablePath()
        let r = bodyCorner
        let bottom = body.maxY + length
        p.move(to: CGPoint(x: body.minX, y: body.minY - 1))
        p.addLine(to: CGPoint(x: body.maxX, y: body.minY - 1))
        p.addLine(to: CGPoint(x: body.maxX, y: bottom - r))
        p.addArc(center: CGPoint(x: body.maxX - r, y: bottom - r), radius: r,
                 startAngle: 0, endAngle: .pi / 2, clockwise: false)
        p.addLine(to: CGPoint(x: body.minX + r, y: bottom))
        p.addArc(center: CGPoint(x: body.minX + r, y: bottom - r), radius: r,
                 startAngle: .pi / 2, endAngle: .pi, clockwise: false)
        p.closeSubpath()
        return p
    }

    /// Both eyes, in the context's current fill colour and blend mode. `lift` is the
    /// slide, units upward.
    static func drawEyes(_ face: CharacterFace, openness: Double, lift: CGFloat, in ctx: CGContext) {
        for (eye, home) in zip([face.left, face.right], eyeHomes) {
            drawEye(eye, home: CGPoint(x: home.x, y: home.y - lift), openness: CGFloat(openness), in: ctx)
        }
    }

    /// One eye: a rounded rectangle, its top cut flat by the lid, an arc cut up into it
    /// from below, squashed by the blink about the middle of what is left, tilted about
    /// its centre. Y grows downward.
    static func drawEye(_ e: CharacterFace.Eye, home: CGPoint, openness: CGFloat, in ctx: CGContext) {
        let w = CGFloat(e.width), h = CGFloat(e.height)
        let c = CGPoint(x: home.x + CGFloat(e.dx), y: home.y - CGFloat(e.dy))
        let rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        let lidY = rect.minY + CGFloat(e.topLid) * h
        // The blink squashes the part of the eye the lid leaves, about its middle.
        let mid = (lidY + rect.maxY) / 2
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: -CGFloat(e.tilt) * .pi / 180)
        ctx.translateBy(x: -c.x, y: -c.y)
        ctx.translateBy(x: 0, y: mid)
        ctx.scaleBy(x: 1, y: max(0.02, min(1, openness)))
        ctx.translateBy(x: 0, y: -mid)
        // The lid: nothing above its edge.
        ctx.clip(to: CGRect(x: rect.minX - 1, y: lidY, width: w + 2, height: rect.maxY - lidY + 1))
        // The arc from below: everything but an ellipse rising from the bottom edge.
        if e.bottomCurve > 0.001 {
            let ry = CGFloat(e.bottomCurve) * h
            let arc = CGMutablePath()
            arc.addRect(rect.insetBy(dx: -2, dy: -2))
            arc.addEllipse(in: CGRect(x: c.x - w * 0.46, y: rect.maxY - ry, width: w * 0.92, height: ry * 2))
            ctx.addPath(arc)
            ctx.clip(using: .evenOdd)
        }
        let r = min(CGFloat(e.radius), w / 2, h / 2)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
    }
}

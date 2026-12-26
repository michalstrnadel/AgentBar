import CoreGraphics

/// The character's shape and its eyes as paths, in the brand glyph's 100 × 80 view box with
/// y down (`CharacterArt`). Free of AppKit, because the iPhone app draws a game with them.
enum CharacterPaths {
    static let body = CGRect(x: 14, y: 0, width: 72, height: 80)
    static let bodyCorner: CGFloat = 18
    static let eyeHomes: [CGPoint] = [CGPoint(x: 37, y: 46), CGPoint(x: 63, y: 46)]

    static func bodyPath(length: CGFloat = 0, hem: CGFloat = 0) -> CGPath {
        let p = CGMutablePath()
        let r = bodyCorner
        let bottom = body.maxY + length
        p.move(to: CGPoint(x: body.minX, y: body.minY - 1))
        p.addLine(to: CGPoint(x: body.maxX, y: body.minY - 1))
        if hem > 0 {
            // Under a sheet: straight down to a scalloped edge.
            p.addLine(to: CGPoint(x: body.maxX, y: bottom))
            scallops(p, from: body.maxX, to: body.minX, low: bottom, depth: hem)
            p.closeSubpath()
            return p
        }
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
    /// slide, units upward; `turn` how far it has gone round itself (0 to 1) on a body
    /// `half` wide from its middle.
    static func drawEyes(_ face: CharacterFace, openness: Double, lift: CGFloat, turn: Double = 0,
                         half: CGFloat = body.width / 2, in ctx: CGContext) {
        for (eye, home) in zip([face.left, face.right], eyeHomes) {
            guard turn > 0, turn < 1 else {
                drawEye(eye, home: CGPoint(x: home.x, y: home.y - lift), openness: CGFloat(openness), in: ctx)
                continue
            }
            // On a round body an eye leaves by one side, thin, and comes back by the other.
            let rest = asin(max(-0.9, min(0.9, (home.x + CGFloat(eye.dx) - 50) / half)))
            let angle = rest + CGFloat(turn) * 2 * .pi, wide = cos(angle) / cos(rest)
            guard wide > 0.12 else { continue }
            var e = eye
            e.dx = 0
            ctx.saveGState()
            ctx.translateBy(x: 50 + half * sin(angle), y: 0)
            ctx.scaleBy(x: min(1, wide), y: 1)
            drawEye(e, home: CGPoint(x: 0, y: home.y - lift), openness: CGFloat(openness), in: ctx)
            ctx.restoreGState()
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

    /// The hem from right to left: four notches cut up between hanging points, one of them
    /// in the middle, under the mouth.
    static func scallops(_ p: CGMutablePath, from right: CGFloat, to left: CGFloat, low: CGFloat, depth: CGFloat) {
        let step = (right - left) / 4
        for n in 0 ..< 4 {
            let x = right - step * CGFloat(n)
            p.addQuadCurve(to: CGPoint(x: x - step, y: low), control: CGPoint(x: x - step / 2, y: low - 2 * depth))
        }
    }
}

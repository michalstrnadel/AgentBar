import Cocoa

/// The character's scenes at the Mac's sizes. An eye in the menu bar is two points wide
/// and in the edge dot three, so nothing here is the iPhone's prop made smaller: each is
/// the one shape that still says what it is — `>_`, a star, a pair of dark glasses, a
/// sheet with a scalloped hem — in the same flat ink as the eyes.
extension CharacterArt {
    /// The two inks a mark is made of: `mark` is what the eyes are drawn with, `ground`
    /// puts back what is behind them. In a template image the marks are holes.
    struct Pen {
        let mark: NSColor?
        let ground: NSColor?

        /// Sets the ink; nil cuts a hole.
        private static func set(_ c: NSColor?, _ ctx: CGContext) {
            ctx.setBlendMode(c == nil ? .destinationOut : .normal)
            ctx.setFillColor((c ?? .black).cgColor)
            ctx.setStrokeColor((c ?? .black).cgColor)
        }
        func useMark(_ ctx: CGContext) { Self.set(mark, ctx) }
        func useGround(_ ctx: CGContext) { Self.set(ground, ctx) }
    }

    /// Everything on the face in this frame. `half` is how far out an eye goes as the
    /// body turns: the body's half width, or what the canvas has room for.
    static func drawFace(_ frame: CharacterFrame, _ face: CharacterFace, slide: CGFloat, half: CGFloat,
                         pen: Pen, sheet: Bool, in ctx: CGContext) {
        let lift = CGFloat(frame.slide) * slide
        func eyes() {
            pen.useMark(ctx)
            drawEyes(face, openness: frame.openness, lift: lift, turn: frame.turn, half: half, in: ctx)
        }
        switch frame.guise {
        case .none:
            eyes()
        case .prompt(let cursor):
            pen.useMark(ctx)
            at(face.left, eyeHomes[0], open: frame.openness, lift, ctx) {
                ctx.setLineWidth(6); ctx.setLineCap(.round); ctx.setLineJoin(.round)
                ctx.move(to: CGPoint(x: -6, y: -9)); ctx.addLine(to: CGPoint(x: 4, y: 0)); ctx.addLine(to: CGPoint(x: -6, y: 9))
                ctx.strokePath()
            }
            guard cursor else { return }
            at(face.right, eyeHomes[1], open: frame.openness, lift, ctx) {
                ctx.addPath(CGPath(roundedRect: CGRect(x: -8, y: 6, width: 17, height: 6), cornerWidth: 2, cornerHeight: 2, transform: nil))
                ctx.fillPath()
            }
        case .stars(let radius):
            pen.useMark(ctx)
            // A little apart, or two stars are one bow tie.
            for (eye, home, out) in [(face.left, eyeHomes[0], CGFloat(-2.5)), (face.right, eyeHomes[1], 2.5)] {
                at(eye, CGPoint(x: home.x + out, y: home.y), open: frame.openness, lift, ctx) {
                    ctx.addPath(CharacterGuise.star(4, radius, dent: 0.4)); ctx.fillPath()
                }
            }
        case .shades(let y):
            // On, they hide the eyes; on their way they pass over them.
            if y < -1 { eyes() }
            let glasses = shades(y: CGFloat(y) - lift)
            // A line of the ground round them keeps the eyes behind apart from the glass.
            pen.useGround(ctx)
            ctx.setLineWidth(5); ctx.setLineJoin(.round)
            ctx.addPath(glasses); ctx.drawPath(using: .fillStroke)
            pen.useMark(ctx)
            ctx.addPath(glasses); ctx.fillPath()
        case .ghost(let y, let mouth):
            if sheet {
                // No body to put it over: the sheet is the shape, the eyes are holes in it.
                pen.useMark(ctx)
                let cloth = ghostSheet(y: CGFloat(y) - lift)
                eyes()
                pen.useGround(ctx)
                ctx.addPath(cloth); ctx.fillPath()
                pen.useMark(ctx)
                ctx.addPath(cloth); ctx.fillPath()
                ctx.addPath(cloth); ctx.clip()
                pen.useGround(ctx)
                drawEyes(face, openness: frame.openness, lift: lift, in: ctx)
                // Smaller here, clear of the hem.
                if mouth { ctx.fillEllipse(in: CGRect(x: 45.5, y: 53, width: 9, height: 8)) }
            } else {
                eyes()
                if mouth { ctx.fillEllipse(in: mouthRect) }
            }
        }
    }

    private static let mouthRect = CGRect(x: 45, y: 55, width: 10, height: 11)

    /// Draws about an eye's own place, squashed by the blink.
    private static func at(_ e: CharacterFace.Eye, _ home: CGPoint, open: Double, _ lift: CGFloat,
                           _ ctx: CGContext, _ draw: () -> Void) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.translateBy(x: home.x + CGFloat(e.dx), y: home.y - CGFloat(e.dy) - lift)
        ctx.scaleBy(x: 1, y: max(0.02, min(1, CGFloat(open))))
        draw()
    }

    /// Two lenses, flat on top and round below, on one bar that runs past them.
    static func shades(y: CGFloat) -> CGPath {
        let p = CGMutablePath(), top = 36 + y, bottom = 57 + y
        p.addRect(CGRect(x: 21, y: top, width: 58, height: 6))
        for x: CGFloat in [24.5, 53.5] {
            let r = CGRect(x: x, y: top, width: 22, height: bottom - top), c: CGFloat = 9
            let lens = CGMutablePath()
            lens.move(to: CGPoint(x: r.minX, y: r.minY)); lens.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            lens.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: c)
            lens.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: c)
            lens.closeSubpath()
            p.addPath(lens)
        }
        return p
    }

    /// The sheet by itself, for the island: a round head and four scallops, inside even
    /// the edge dot's canvas.
    static func ghostSheet(y: CGFloat) -> CGPath {
        let p = CGMutablePath(), left: CGFloat = 24, right: CGFloat = 76, top = 19 + y, low = 73 + y
        p.move(to: CGPoint(x: left, y: low))
        p.addLine(to: CGPoint(x: left, y: top + 24))
        p.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: 50, y: top), radius: 24)
        p.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: top + 24), radius: 24)
        p.addLine(to: CGPoint(x: right, y: low))
        scallops(p, from: right, to: left, low: low, depth: 7)
        p.closeSubpath()
        return p
    }

    /// How deep the hem is cut into the body in the menu bar, where the sheet has the
    /// body's own colour: it is on as far as the sheet is down.
    static func hem(of guise: CharacterGuise) -> CGFloat {
        guard case .ghost(let y, _) = guise else { return 0 }
        return 10 * max(0, min(1, 1 - CGFloat(y / CharacterGuise.away)))
    }

    /// A guise moved to the pixel, like the rest of a snapped frame.
    static func snapped(_ guise: CharacterGuise, step: (Double) -> Double) -> CharacterGuise {
        switch guise {
        case .shades(let y): return .shades(y: step(y))
        case .ghost(let y, let mouth): return .ghost(y: step(y), mouth: mouth)
        case .none, .prompt, .stars: return guise
        }
    }
}

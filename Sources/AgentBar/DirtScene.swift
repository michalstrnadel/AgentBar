import CoreGraphics
import CoreText
import Foundation

/// Dirt Loop as a picture, one for the island and the iPhone: where the camera is, the dust,
/// the rider's face, and the drawing itself. Points, y up; no AppKit and no UIKit.
///
/// Flat shapes on black: greys for the world, lime for who rides, for the flags behind them
/// and for the way already ridden.
struct DirtScene {
    // MARK: - What moves besides the bike

    private struct Puff { var p: Vec, v: Vec, age = 0.0, life: Double, size: Double }
    private struct Word { var text: String, p: Vec, age = 0.0 }

    private var puffs: [Puff] = []
    private var words: [Word] = []
    private var dice = SplitMix64(seed: 11)
    private var dustOwed = 0.0
    private(set) var face = CharacterSprings()
    private var landing = 0.0, joy = 0.0
    private var time = 0.0

    /// What the middle of the picture looks at, metres, and how many metres it is wide.
    private(set) var eye = Vec.zero
    private(set) var span = 11.0
    private var placed = false

    static let lime = CGColor(srgbRed: 0xB7 / 255, green: 0xF3 / 255, blue: 0x4A / 255, alpha: 1)

    /// The camera jumps to where it belongs: a new track, a flag gone back to.
    mutating func place() { placed = false; puffs = []; words = [] }

    mutating func update(_ g: DirtLoop, _ ev: DirtLoop.Events, dt: Double, still: Bool) {
        let dt = min(max(dt, 0), 0.05), b = g.bike
        time += dt
        if ev.back { words = []; puffs = [] }

        // Ahead of the bike by as much as it is fast, and further back for speed and height.
        let watched = g.thrown.map { t in Vec((t.p.x + b.frame.p.x) / 2, (t.p.y + b.frame.p.y) / 2) } ?? b.frame.p
        let quick = min(max(b.speed / DirtBike.topSpeed, 0), 1)
        let under = g.track.ground.height(watched.x), pit = under < watched.y - 8
        let high = pit ? 0 : max(0, watched.y - under - 2.5)
        let wide = still ? 12.4 : 9.7 + 3.5 * quick + min(high, 5) * 0.7
        // Between the bike and the ground it is over, so that both stay in the picture.
        let level = pit ? eye.y : watched.y - min(high, 6) * 0.6
        let want = Vec(watched.x + wide * (still ? 0.2 : 0.14 + 0.10 * quick), level)
        if !placed { eye = want; span = wide; placed = true } else {
            let kx = 1 - exp(-dt * (g.thrown == nil ? 9 : 4)), ky = 1 - exp(-dt * 6), kz = 1 - exp(-dt * 1.8)
            // The part that is speed is followed exactly; only the change of it is eased.
            eye.x += (g.playing && g.thrown == nil ? b.frame.v.x * dt : 0)
            eye.x += (want.x - eye.x) * kx; eye.y += (want.y - eye.y) * ky; span += (wide - span) * kz
        }

        // Dust: what the rear wheel throws back, and a landing.
        if b.down[0], abs(b.slip) > 0.8 || (g.input.gas && quick < 0.9), abs(b.speed) + abs(b.slip) > 1 {
            dustOwed += dt * (still ? 10 : 14 + min(abs(b.slip), 6) * 9)
            while dustOwed > 1 {
                dustOwed -= 1
                let foot = b.wheels[0].p - Vec(0.1, DirtBike.wheelRadius - 0.05)
                puffs.append(Puff(p: foot, v: Vec(-0.6 - 2.2 * dice.unit() + b.speed * 0.25, 0.6 + 1.8 * dice.unit()), life: 0.35 + 0.3 * dice.unit(), size: 0.05 + 0.07 * dice.unit()))
            }
        }
        if ev.landed > 3 {
            let n = Int(min(ev.landed, 12) * (still ? 0.6 : 1.4))
            for w in b.wheels { for _ in 0..<n {
                puffs.append(Puff(p: w.p - Vec(0, DirtBike.wheelRadius - 0.04), v: Vec((dice.unit() - 0.5) * 6 + b.speed * 0.4, 0.4 + 2.2 * dice.unit()), life: 0.3 + 0.4 * dice.unit(), size: 0.05 + 0.09 * dice.unit()))
            } }
            landing = min(1, ev.landed / 11)
        }
        if puffs.count > 90 { puffs.removeFirst(puffs.count - 90) }
        for i in puffs.indices {
            puffs[i].age += dt
            puffs[i].v = puffs[i].v * exp(-dt * 3); puffs[i].v.y -= 2 * dt
            puffs[i].p += puffs[i].v * dt
        }
        puffs.removeAll { $0.age >= $0.life }

        let over = b.frame.p + Vec(0, 1.7)
        if ev.flips > 0 {
            let bonus = g.track.endless ? "+\(10 * ev.flips) m" : "−\(ev.flips) s"
            words.append(Word(text: (ev.flips == 1 ? "Flip " : ev.flips == 2 ? "Double flip " : "\(ev.flips) flips ") + bonus, p: over)); joy = 1.2
        }
        if ev.fell, !g.track.endless { words.append(Word(text: "+\(Int(DirtLoop.fallCost)) s", p: over)) }
        for i in words.indices { words[i].age += dt; words[i].p.y += dt * (still ? 0 : 0.5) }
        words.removeAll { $0.age > 1.2 }

        landing = max(0, landing - dt * 3.2); joy = max(0, joy - dt)
        face.target = feeling(g, still: still)
        if still { face.snap(to: face.target) } else { face.step(dt) }
    }

    /// Joy in the air, fear when it goes over, dizzy on the ground.
    private func feeling(_ g: DirtLoop, still: Bool) -> CharacterFace {
        let b = g.bike
        var look = (x: 2.0, y: 0.0), mood = CharacterExpression.idle
        switch g.phase {
        case .title, .ready: mood = .curious
        case .finished, .over: mood = g.bike.headDown ? .oops : .happy
        case .fallen(let t):
            // The two eyes go round, each its own way.
            var f = CharacterFace.shapes(.round)
            let a = still ? 0.8 : t * 13
            f.left.dx = cos(a) * 5; f.left.dy = sin(a) * 5; f.right.dx = cos(-a + 2) * 5; f.right.dy = sin(-a + 2) * 5
            return f
        case .riding:
            let slope = g.track.ground.slope(b.frame.p.x), off = (b.frame.angle - slope).remainder(dividingBy: 2 * .pi)
            let left = b.frame.p.y - g.track.ground.height(b.frame.p.x)
            if joy > 0 { mood = .happy }
            else if b.airborne, g.airTime > 0.15 {
                // Low and crooked is trouble; high up it is the best thing there is.
                if left < 2.4, abs(off) > 1.0 { mood = .wide; look.y = -7 } else { mood = abs(g.turned) > 1.5 || g.airTime > 0.35 ? .happy : .perk }
            } else if !b.airborne, abs(off) > 0.85 { mood = .wide; look.y = -4 }
            else if b.speed > 11 { mood = .caffeinated }
            look.x += min(b.speed, 14) * 0.15
            look.y += max(-6, min(6, b.frame.v.y * 0.5))
        }
        var f = CharacterFace.shapes(mood)
        f.left.dx += look.x; f.right.dx += look.x
        f.left.dy += look.y; f.right.dy += look.y
        // Weight coming down on the seat.
        let press = max(0, (b.squeeze[0] + b.squeeze[1]) / 2)
        f.squash = still ? 1 : 1 - min(0.26, press * 0.7 + landing * 0.12)
        if landing > 0.75 { f.left.height *= 0.35; f.right.height *= 0.35 }
        return f
    }

    // MARK: - Drawing

    /// Fills `r` with the ride. `focus` is how high in it the bike sits, 0…1.
    func draw(_ g: DirtLoop, in ctx: CGContext, _ r: CGRect, focus: Double = 0.40, still: Bool) {
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.setShouldAntialias(true)
        ctx.setFillColor(Self.gray[0]); ctx.fill(r)
        let s = Double(r.width) / span
        let low = Vec(eye.x - span / 2, eye.y - Double(r.height) * focus / s)
        hills(ctx, r, s, low, depth: 0.12, tall: 58, long: 240, base: 0.60, shade: Self.gray[1], still: still)
        hills(ctx, r, s, low, depth: 0.32, tall: 44, long: 150, base: 0.44, shade: Self.gray[2], still: still)

        ctx.translateBy(x: r.minX, y: r.minY); ctx.scaleBy(x: s, y: s); ctx.translateBy(x: -low.x, y: -low.y)
        let from = low.x - 1, to = low.x + span + 1, bottom = low.y - 0.5
        marks(ctx, g, from, to)
        ground(ctx, g.track.ground, from, to, bottom)
        dust(ctx)
        let now = g.shown
        bike(ctx, now.bike, thrown: now.thrown != nil)
        if let t = now.thrown {
            ctx.saveGState()
            ctx.translateBy(x: t.p.x, y: t.p.y); ctx.rotate(by: t.angle)
            ctx.translateBy(x: 0, y: -0.32)
            rider(ctx, squash: 1)
            ctx.restoreGState()
        }
        for w in words {
            let k = min(1, (1.2 - w.age) / 0.35)
            Self.text(ctx, w.text, at: CGPoint(x: w.p.x, y: w.p.y), size: 17 / s, bold: true, color: CGColor(gray: 1, alpha: k), align: 0.5)
        }
        ctx.restoreGState()
    }

    /// The world's greys, back to front.
    static let gray = [0.0, 0.045, 0.075, 0.125, 0.23, 0.42, 0.62, 0.93].map { CGColor(gray: $0, alpha: 1) }

    /// Far hills, slower than the ground. With Reduce Motion they stand still.
    private func hills(_ ctx: CGContext, _ r: CGRect, _ s: Double, _ low: Vec, depth: Double, tall: Double, long: Double, base: Double, shade: CGColor, still: Bool) {
        let at = still ? 0 : low.x * s * depth, up = still ? 0 : -min(max(low.y * s * depth * 0.35, -60), 60)
        let p = CGMutablePath(), w = Double(r.width), y0 = Double(r.minY) + Double(r.height) * base + up
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        var x = 0.0
        while x <= w + 12 {
            let u = (x + at) / long
            p.addLine(to: CGPoint(x: Double(r.minX) + x, y: y0 + tall * (0.55 * sin(u * 2.1 + depth * 9) + 0.3 * sin(u * 4.7 + 1) + 0.15 * sin(u * 9.1))))
            x += 12
        }
        p.addLine(to: CGPoint(x: Double(r.minX) + x, y: Double(r.minY))); p.closeSubpath()
        ctx.setFillColor(shade); ctx.addPath(p); ctx.fillPath()
    }

    private func ground(_ ctx: CGContext, _ g: DirtGround, _ from: Double, _ to: Double, _ bottom: Double) {
        let d = DirtGround.pitch, a = max(0, Int(from / d)), b = min(g.heights.count - 1, Int(to / d) + 1)
        guard b > a else { return }
        let edge = CGMutablePath()
        edge.move(to: CGPoint(x: min(from, 0), y: g.heights[a]))
        for i in a...b { edge.addLine(to: CGPoint(x: Double(i) * d, y: g.heights[i])) }
        let body = CGMutablePath()
        body.addPath(edge)
        body.addLine(to: CGPoint(x: Double(b) * d, y: min(bottom, -30))); body.addLine(to: CGPoint(x: min(from, 0), y: min(bottom, -30))); body.closeSubpath()
        ctx.setFillColor(Self.gray[3]); ctx.addPath(body); ctx.fillPath()
        // Stones: without them there is no telling how fast the ground goes by.
        ctx.setFillColor(Self.gray[4])
        for i in Int(from / 0.9)...max(Int(from / 0.9), Int(to / 0.9)) where i > 0 {
            var h = SplitMix64(seed: UInt64(i) &* 2654435761)
            for row in 0..<3 {
                let x = (Double(i) + h.unit()) * 0.9, down = 0.35 + Double(row) * 1.0 + h.unit() * 0.7, w = 0.10 + h.unit() * 0.26
                let y = min(g.height(x), g.height(x + w)) - down
                if y > bottom, h.unit() < 0.75 { ctx.fill(CGRect(x: x, y: y, width: w, height: 0.07)) }
            }
        }
        ctx.addPath(edge); ctx.setStrokeColor(Self.gray[6]); ctx.setLineWidth(0.075); ctx.setLineJoin(.round); ctx.strokePath()
    }

    /// The flags, and at the end the screen somebody has been working on all along.
    private func marks(_ ctx: CGContext, _ g: DirtLoop, _ from: Double, _ to: Double) {
        for (i, x) in g.track.flags.enumerated() where i > 0 && x > from - 2 && x < to + 2 {
            let y = g.track.ground.height(x), done = i <= g.flagsPassed
            ctx.setFillColor(Self.gray[5]); ctx.fill(CGRect(x: x - 0.035, y: y, width: 0.07, height: 2.1))
            let wave = done ? 0.05 * sin(time * 9) : 0
            ctx.setFillColor(done ? Self.lime : Self.gray[5])
            ctx.move(to: CGPoint(x: x + 0.035, y: y + 2.1)); ctx.addLine(to: CGPoint(x: x + 0.85, y: y + 1.82 + wave)); ctx.addLine(to: CGPoint(x: x + 0.035, y: y + 1.5)); ctx.closePath(); ctx.fillPath()
        }
        guard let end = g.track.finish, end > from - 4, end < to + 4 else { return }
        let y = g.track.ground.height(end), w = 4.4, h = 2.9, r = CGRect(x: end - w / 2, y: y + 0.75, width: w, height: h)
        var there = false
        switch g.phase { case .finished, .over: there = true; default: break }
        ctx.setFillColor(Self.gray[5]); ctx.fill(CGRect(x: end - 0.35, y: y, width: 0.7, height: 0.9)); ctx.fill(CGRect(x: end - 0.9, y: y, width: 1.8, height: 0.09))
        Self.round(ctx, r, 0.22, Self.gray[5]); Self.round(ctx, r.insetBy(dx: 0.1, dy: 0.1), 0.14, Self.gray[0])
        Self.round(ctx, CGRect(x: end - 0.45, y: r.maxY - 0.34, width: 0.9, height: 0.3), 0.09, Self.gray[5])
        ctx.setStrokeColor(there ? Self.lime : Self.gray[6]); ctx.setLineWidth(0.17); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let c = CGPoint(x: end, y: r.midY - 0.1)
        if there { ctx.addLines(between: [CGPoint(x: c.x - 0.6, y: c.y), CGPoint(x: c.x - 0.15, y: c.y - 0.45), CGPoint(x: c.x + 0.7, y: c.y + 0.5)]) } else {
            ctx.addLines(between: [CGPoint(x: c.x - 0.7, y: c.y + 0.4), CGPoint(x: c.x - 0.25, y: c.y), CGPoint(x: c.x - 0.7, y: c.y - 0.4)])
            ctx.move(to: CGPoint(x: c.x + 0.1, y: c.y - 0.4)); ctx.addLine(to: CGPoint(x: c.x + 0.7, y: c.y - 0.4))
        }
        ctx.strokePath()
    }

    private func dust(_ ctx: CGContext) {
        for p in puffs {
            let k = p.age / p.life, d = p.size * (1 + 1.6 * k)
            ctx.setFillColor(CGColor(gray: 0.55, alpha: 0.75 * (1 - k)))
            ctx.fillEllipse(in: CGRect(x: p.p.x - d, y: p.p.y - d, width: d * 2, height: d * 2))
        }
    }

    private func bike(_ ctx: CGContext, _ b: DirtBike, thrown: Bool) {
        let f = b.frame, r = DirtBike.wheelRadius
        func at(_ x: Double, _ y: Double) -> CGPoint { let v = f.p + Vec(x, y).turned(f.angle); return CGPoint(x: v.x, y: v.y) }
        func line(_ a: CGPoint, _ c: CGPoint, _ w: Double, _ color: CGColor) {
            ctx.setStrokeColor(color); ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.move(to: a); ctx.addLine(to: c); ctx.strokePath()
        }
        let rear = CGPoint(x: b.wheels[0].p.x, y: b.wheels[0].p.y), front = CGPoint(x: b.wheels[1].p.x, y: b.wheels[1].p.y)
        for w in b.wheels {
            ctx.saveGState()
            ctx.translateBy(x: w.p.x, y: w.p.y); ctx.rotate(by: w.angle.remainder(dividingBy: 2 * .pi))
            ctx.setFillColor(Self.gray[0]); ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(Self.gray[5]); ctx.setLineWidth(0.03)
            for i in 0..<3 { let a = Double(i) * .pi / 3; ctx.move(to: CGPoint(x: -cos(a) * 0.24, y: -sin(a) * 0.24)); ctx.addLine(to: CGPoint(x: cos(a) * 0.24, y: sin(a) * 0.24)) }
            ctx.strokePath()
            // Knobs, so that it can be seen to turn.
            ctx.setStrokeColor(Self.gray[6]); ctx.setLineWidth(0.095)
            ctx.strokeEllipse(in: CGRect(x: -r + 0.06, y: -r + 0.06, width: (r - 0.06) * 2, height: (r - 0.06) * 2))
            ctx.setLineWidth(0.04); ctx.setLineDash(phase: 0, lengths: [0.075, 0.103])
            ctx.setLineCap(.butt); ctx.strokeEllipse(in: CGRect(x: -r + 0.005, y: -r + 0.005, width: (r - 0.005) * 2, height: (r - 0.005) * 2))
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(Self.gray[7]); ctx.fillEllipse(in: CGRect(x: -0.06, y: -0.06, width: 0.12, height: 0.12))
            ctx.restoreGState()
        }
        line(rear, at(-0.05, -0.18), 0.09, Self.gray[6])
        line(front, at(0.47, 0.32), 0.085, Self.gray[7])
        // Engine, then tank, seat and tail in one piece.
        Self.shape(ctx, [at(-0.24, -0.30), at(0.24, -0.30), at(0.30, 0.0), at(-0.20, 0.02)], Self.gray[5], corner: 0.06)
        Self.shape(ctx, [at(-0.86, 0.17), at(-0.36, 0.08), at(-0.18, -0.10), at(0.24, -0.10), at(0.44, 0.22), at(0.30, 0.27), at(0.08, 0.13), at(-0.40, 0.17)], Self.gray[7], corner: 0.05)
        // Fender over the front wheel, and the bar.
        Self.shape(ctx, [at(0.46, 0.10), at(1.02, 0.00), at(1.04, 0.05), at(0.52, 0.19)], Self.gray[7], corner: 0.03)
        line(at(0.47, 0.32), at(0.40, 0.43), 0.07, Self.gray[6])
        guard !thrown else { return }
        let l = b.lean, squash = face.value.squash
        let seat = Vec(-0.18 - 0.12 * l, 0.11), tip = -(-0.12 + 0.0 - 0.26 * l) - 0.24
        let hip = at(seat.x + 0.04, seat.y + 0.06), foot = at(0.06, -0.24), knee = at(0.27 - 0.05 * l, 0.05)
        // The leg and the arm on this side, in the character's own colour.
        ctx.setStrokeColor(Self.lime); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.saveGState()
        let o = at(seat.x, seat.y)
        ctx.translateBy(x: o.x, y: o.y); ctx.rotate(by: f.angle + tip)
        rider(ctx, squash: squash)
        ctx.restoreGState()
        ctx.setLineWidth(0.12); ctx.addLines(between: [hip, knee, foot]); ctx.strokePath()
        line(at(0.0, -0.26), at(0.16, -0.26), 0.09, Self.gray[7])
        let shoulder = Vec(0.20, 0.17 * squash).turned(tip) + seat
        ctx.setStrokeColor(Self.lime); ctx.setLineWidth(0.10)
        ctx.addLines(between: [at(shoulder.x, shoulder.y), at((shoulder.x + 0.40) / 2 + 0.03, (shoulder.y + 0.43) / 2 - 0.10), at(0.40, 0.44)]); ctx.strokePath()
        ctx.setFillColor(Self.gray[7]); let hand = at(0.40, 0.44); ctx.fillEllipse(in: CGRect(x: hand.x - 0.065, y: hand.y - 0.065, width: 0.13, height: 0.13))
    }

    /// The character from its seat up, helmet on. The origin is the middle of its lower edge.
    private func rider(_ ctx: CGContext, squash: Double) {
        let k = 0.0082
        ctx.saveGState()
        ctx.scaleBy(x: k / squash.squareRoot(), y: -k * squash)
        ctx.translateBy(x: -50, y: -80)
        ctx.addPath(CharacterPaths.bodyPath()); ctx.setFillColor(Self.lime); ctx.fillPath()
        ctx.setFillColor(Self.gray[0])
        CharacterPaths.drawEyes(face.value, openness: 1, lift: -4, in: ctx)
        // The helmet: a round top on its flat one, and a peak to the front.
        let shell = CGMutablePath()
        shell.move(to: CGPoint(x: 11, y: 24)); shell.addLine(to: CGPoint(x: 11, y: 14))
        shell.addCurve(to: CGPoint(x: 89, y: 14), control1: CGPoint(x: 13, y: -27), control2: CGPoint(x: 87, y: -27))
        shell.addLine(to: CGPoint(x: 116, y: 17)); shell.addLine(to: CGPoint(x: 116, y: 24)); shell.closeSubpath()
        ctx.addPath(shell); ctx.setFillColor(Self.gray[7]); ctx.fillPath()
        ctx.setFillColor(Self.gray[6]); ctx.fill(CGRect(x: 11, y: 19, width: 105, height: 5))
        ctx.restoreGState()
    }

    // MARK: - Pieces

    static func round(_ ctx: CGContext, _ r: CGRect, _ corner: Double, _ color: CGColor) {
        ctx.setFillColor(color); ctx.addPath(CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)); ctx.fillPath()
    }
    private static func shape(_ ctx: CGContext, _ p: [CGPoint], _ color: CGColor, corner: Double) {
        ctx.addLines(between: p); ctx.closePath()
        ctx.setFillColor(color); ctx.setStrokeColor(color); ctx.setLineWidth(corner); ctx.setLineJoin(.round); ctx.drawPath(using: .fillStroke)
    }

    /// `align`: 0 starts at the point, 0.5 is centred on it, 1 ends there. Digits keep their width.
    @discardableResult
    static func text(_ ctx: CGContext, _ s: String, at p: CGPoint, size: Double, bold: Bool = false, color: CGColor, align: Double = 0) -> Double {
        let font = bold ? semibold : regular
        // Shaped at one size and scaled: a font for every size the camera comes by is slow.
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as CFDictionary))
        let k = size / 20, w = CTLineGetTypographicBounds(line, nil, nil, nil) * k
        ctx.saveGState()
        ctx.translateBy(x: p.x - w * align, y: p.y); ctx.scaleBy(x: k, y: k)
        ctx.setFillColor(color); ctx.textMatrix = .identity; ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        return w
    }
    private static let regular = font(nil), semibold = font(0.3)
    private static func font(_ weight: Double?) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, 20, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        var a: [CFString: Any] = [kCTFontFeatureSettingsAttribute: [[kCTFontFeatureTypeIdentifierKey: kNumberSpacingType, kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector]]]
        if let weight { a[kCTFontTraitsAttribute] = [kCTFontWeightTrait: weight] }
        return CTFontCreateCopyWithAttributes(base, 20, nil, CTFontDescriptorCreateWithAttributes(a as CFDictionary))
    }

    /// Three stars in a row, `won` of them lit. `x` is where the row starts.
    static func stars(_ won: Int, in ctx: CGContext, x: Double, mid: Double, size: Double, dim: CGColor? = nil) {
        for i in 0..<3 {
            let c = CGPoint(x: x + (Double(i) + 0.5) * size * 1.25, y: mid)
            ctx.addLines(between: (0..<10).map { k in
                let a = Double.pi / 2 + Double(k) * .pi / 5, r = k % 2 == 0 ? size * 0.55 : size * 0.25
                return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
            })
            ctx.closePath(); ctx.setFillColor(i < won ? lime : dim ?? gray[4]); ctx.fillPath()
        }
    }

    /// The time, what made it, and the way ridden so far, along the top of `r`.
    static func board(_ g: DirtLoop, in ctx: CGContext, _ r: CGRect) {
        let x = Double(r.minX), top = Double(r.maxY)
        ctx.setShouldAntialias(true)
        if let end = g.track.finish {
            let w = Double(r.width), long = end - g.track.flags[0]
            ctx.setFillColor(gray[4]); ctx.fill(CGRect(x: x, y: top - 2, width: w, height: 2))
            ctx.setFillColor(lime); ctx.fill(CGRect(x: x, y: top - 2, width: w * g.progress, height: 2))
            for (i, f) in g.track.flags.enumerated() where i > 0 {
                ctx.setFillColor(i <= g.flagsPassed ? lime : gray[4]); ctx.fill(CGRect(x: x + w * (f - g.track.flags[0]) / long - 1, y: top - 7, width: 2, height: 7))
            }
        }
        text(ctx, g.track.endless ? "\(g.metres) m" : DirtLoop.say(g.seconds), at: CGPoint(x: x, y: top - 34), size: 26, bold: true, color: gray[7])
        text(ctx, g.made.isEmpty ? g.track.name : g.made, at: CGPoint(x: x, y: top - 53), size: 13, color: gray[6])
    }
}

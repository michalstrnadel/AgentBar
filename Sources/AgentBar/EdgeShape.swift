import CoreGraphics

/// The edge island's outline: the rail, and the card growing out of it, as one
/// liquid shape.
///
/// Everything here is measured as *depth* — how far a point is from the screen edge
/// — and height, y-up. The right and the left island are then the same numbers, and
/// `path` mirrors them at the very end.
///
/// The corners behave like a ball rolled around the outline. A step between the
/// rail and the card that is too short for two full corners does not get two tiny
/// ones: its ball rests on both sides at once and the step flattens into one slope,
/// down to nothing as the step closes. Every arc keeps the same radius and meets
/// the next one along its tangent, so no position of the card has a kink in it and
/// no two neighbouring positions differ by a jump.
enum EdgeShape {
    /// The card's far side and its two ends, in the same depth and height.
    struct Card: Equatable {
        var reach: CGFloat
        var top: CGFloat
        var bottom: CGFloat
    }

    /// One arc of the outline, angles in radians.
    private struct Arc {
        var center: CGPoint
        var radius: CGFloat
        var from: CGFloat
        var to: CGFloat
        var clockwise: Bool

        /// The same arc below the rail's middle, walked the other way round.
        var mirrored: Arc {
            Arc(center: CGPoint(x: center.x, y: -center.y), radius: radius,
                from: -to, to: -from, clockwise: clockwise)
        }
    }

    /// - Parameters:
    ///   - ear: the fillet that flows into the screen edge at either end.
    ///   - corner: the radius of every other corner.
    static func path(in size: CGSize, side: IslandPlacement, top: CGFloat, bottom: CGFloat,
                     width: CGFloat, card: Card? = nil,
                     ear: CGFloat, corner: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let top = min(top, size.height), bottom = max(bottom, 0)
        let width = min(width, size.width)
        let height = top - bottom
        guard height > 0.01, width > 0.01 else { return p }

        let flare = max(0, min(ear, width / 2, size.height - top, bottom))
        let r = max(0.01, min(corner, height / 2, width - flare))
        let held = card.flatMap { fitted($0, top: top, bottom: bottom, width: width,
                                         limit: size.width, corner: r) }

        // The lower half is the upper half of the same shape turned upside down.
        let upper = half(top: top, width: width, reach: held?.reach, cardTop: held?.top,
                         flare: flare, r: r)
        let lower = half(top: -bottom, width: width, reach: held?.reach,
                         cardTop: held.map { -$0.bottom }, flare: flare, r: r)
        for arc in upper + lower.reversed().map(\.mirrored) {
            // `addArc` draws the straight side that leads up to it.
            p.addArc(center: arc.center, radius: arc.radius, startAngle: arc.from,
                     endAngle: arc.to, clockwise: arc.clockwise)
        }
        p.closeSubpath()
        guard side != .left else { return p }
        var flip = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0)
        return p.copy(using: &flip) ?? p
    }

    /// The card the rail can hold right now, or nil while it is still inside it. A
    /// card caught over the rail's end, or taller than a rail still growing, is
    /// moved and trimmed rather than left sticking out.
    private static func fitted(_ card: Card, top: CGFloat, bottom: CGFloat, width: CGFloat,
                               limit: CGFloat, corner r: CGFloat) -> Card? {
        let reach = min(card.reach, limit)
        guard reach > width + 0.01 else { return nil }
        let tall = min(max(card.top - card.bottom, 2 * r), top - bottom)
        let low = min(max(card.bottom, bottom), top - tall)
        return Card(reach: reach, top: low + tall, bottom: low)
    }

    /// The arcs from the screen edge to the far side, across the top.
    private static func half(top: CGFloat, width: CGFloat, reach: CGFloat?, cardTop: CGFloat?,
                             flare: CGFloat, r: CGFloat) -> [Arc] {
        var arcs = [Arc(center: CGPoint(x: flare, y: top + flare), radius: flare,
                        from: .pi, to: 1.5 * .pi, clockwise: false)]
        let rail = CGPoint(x: width - r, y: top - r)
        guard let reach, let cardTop else {
            return arcs + [Arc(center: rail, radius: r, from: .pi / 2, to: 0, clockwise: true)]
        }

        let far = CGPoint(x: reach - r, y: cardTop - r)
        let step = max(0, top - cardTop), out = reach - width
        // The hollow corner's ball, 2r from the centre of each round corner it
        // touches.
        let hollow: CGPoint
        var leaves: CGFloat = 0            // where the rail's corner lets go of it
        var lands: CGFloat = 1.5 * .pi     // where it comes to rest on the card
        var meets: CGFloat = .pi / 2       // where the card's own corner begins
        let across = step < 2 * r ? (4 * r * r - pow(2 * r - step, 2)).squareRoot() : 2 * r
        let down = out < 2 * r ? (4 * r * r - pow(2 * r - out, 2)).squareRoot() : 2 * r
        if out >= across {
            // Room along the card: it rests on the card's top side.
            hollow = CGPoint(x: rail.x + across, y: cardTop + r)
            if step < 2 * r { leaves = atan2(hollow.y - rail.y, hollow.x - rail.x) }
        } else if step >= down {
            // Room along the rail: it leans on the rail's side, and the card is
            // only a bulge so far.
            hollow = CGPoint(x: width + r, y: far.y + down)
            meets = atan2(hollow.y - far.y, hollow.x - far.x)
            lands = 2 * .pi + atan2(far.y - hollow.y, far.x - hollow.x)
        } else {
            // Room along neither: it rests on the two round corners themselves.
            let dx = far.x - rail.x, dy = far.y - rail.y
            let apart = max(0.0001, (dx * dx + dy * dy).squareRoot())
            let lift = max(0, 4 * r * r - apart * apart / 4).squareRoot()
            hollow = CGPoint(x: rail.x + dx / 2 - dy / apart * lift,
                             y: rail.y + dy / 2 + dx / apart * lift)
            leaves = atan2(hollow.y - rail.y, hollow.x - rail.x)
            meets = atan2(hollow.y - far.y, hollow.x - far.x)
            lands = 2 * .pi + atan2(far.y - hollow.y, far.x - hollow.x)
        }
        arcs.append(Arc(center: rail, radius: r, from: .pi / 2, to: leaves, clockwise: true))
        arcs.append(Arc(center: hollow, radius: r, from: leaves + .pi, to: lands, clockwise: false))
        arcs.append(Arc(center: far, radius: r, from: meets, to: 0, clockwise: true))
        return arcs
    }
}

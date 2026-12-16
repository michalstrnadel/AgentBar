import CoreGraphics

/// The shape at one instant, as the few numbers the springs move. Depth from the
/// screen edge, height y-up. Everything else about a frame — corner radii, how far
/// the mascot has faded in — is read off these, so it can never disagree with them.
struct EdgePose: Equatable {
    var top: CGFloat
    var bottom: CGFloat
    var width: CGFloat
    /// The card's far side, or the rail's own width while there is no card.
    var reach: CGFloat
    var cardTop: CGFloat
    var cardBottom: CGFloat

    /// 0 for the resting dots, 1 once the shape is the nub or anything larger.
    var swell: CGFloat {
        Self.part(width, from: EdgeLayout.dotWidth, to: EdgeLayout.nubWidth)
    }

    /// 0 for the nub, 1 for the open rail.
    var unfold: CGFloat {
        Self.part(width, from: EdgeLayout.nubWidth, to: EdgeLayout.railWidth)
    }

    var ear: CGFloat {
        EdgeLayout.dotEar + (EdgeLayout.nubEar - EdgeLayout.dotEar) * swell
            + (EdgeLayout.ear - EdgeLayout.nubEar) * unfold
    }
    var corner: CGFloat {
        EdgeLayout.dotCorner + (EdgeLayout.nubCorner - EdgeLayout.dotCorner) * swell
            + (EdgeLayout.corner - EdgeLayout.nubCorner) * unfold
    }

    func path(in size: CGSize, side: IslandPlacement) -> CGPath {
        EdgeShape.path(in: size, side: side, top: top, bottom: bottom, width: width,
                       card: EdgeShape.Card(reach: reach, top: cardTop, bottom: cardBottom),
                       ear: ear, corner: corner)
    }

    static func part(_ value: CGFloat, from a: CGFloat, to b: CGFloat) -> CGFloat {
        min(1, max(0, (value - a) / (b - a)))
    }
}

/// The springs behind an `EdgePose`. A new target is taken from the current values
/// and speeds, which is all that being interruptible takes.
struct EdgeMotion {
    private static let parts: [WritableKeyPath<EdgePose, CGFloat>] =
        [\.top, \.bottom, \.width, \.reach, \.cardTop, \.cardBottom]
    private var springs: [EdgeSpring]
    private(set) var pose: EdgePose
    private(set) var target: EdgePose

    init(_ pose: EdgePose) {
        self.pose = pose
        target = pose
        springs = Self.parts.map { EdgeSpring(pose[keyPath: $0]) }
    }

    var moving: Bool { springs.contains(where: \.moving) }

    mutating func jump(to pose: EdgePose) { self = EdgeMotion(pose) }

    mutating func aim(at next: EdgePose, gait: EdgeSpring.Gait) {
        // A card that is not out yet has no place to slide from: it grows where it
        // belongs.
        if pose.reach <= pose.width + 0.5 {
            pose.cardTop = next.cardTop
            pose.cardBottom = next.cardBottom
            springs[4].jump(to: next.cardTop)
            springs[5].jump(to: next.cardBottom)
        }
        target = next
        for (i, part) in Self.parts.enumerated() {
            springs[i].aim(at: next[keyPath: part], gait: gait)
        }
    }

    mutating func step(_ dt: CGFloat) {
        for (i, part) in Self.parts.enumerated() {
            springs[i].step(dt)
            pose[keyPath: part] = springs[i].value
        }
    }
}

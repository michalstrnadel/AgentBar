import Foundation

/// The character's expressions, each one a target face (`CharacterFace.target`).
enum CharacterExpression: Hashable {
    /// Today's pills.
    case idle
    /// The pointer arrived: eyes a little bigger, one taller, a head-tilt.
    case curious
    /// The last agent finished and nothing failed: ^ ^.
    case happy
    /// An agent started: eyes look up and go round, just before they slide out.
    case round
    /// Something waits on the person: the eyes widen…
    case alertWiden
    /// …then make a "!": the left eye the bar, the right the dot under it.
    case alertBang
    /// A turn failed: a flat squint.
    case oops
    /// Keep Mac Awake is on: a little bigger and rounder, wide awake.
    case caffeinated
    /// Stop all: calm flat lines, still, for as long as everything is paused.
    case onHold
    /// A tripwire or a decoy: lids half down, tilted in, looking sideways.
    case suspicious
    /// A usage limit reset: ten percent bigger, for a beat.
    case perk
    /// Something dragged over the island: wide, following it.
    case wide
    /// Waking at app start: closed lines.
    case shut
    /// One eye blinks alone.
    case wink
}

/// The face as numbers. Each eye is a rounded rectangle with a lid cut from the top and
/// an arc cut from below, tilted and moved; the body (drawn only in the menu bar) can
/// squash and lengthen. Every value can be sprung (`CharacterSprings`), so any face
/// morphs into any other — an expression is only a set of targets.
///
/// Units are the glyph's 100 × 80 view box. Eye offsets are from the eye's home: centre
/// x 37 (left) or 63 (right), y 46 from the top; +dy is up.
struct CharacterFace: Hashable {
    struct Eye: Hashable {
        var width: Double = 12
        var height: Double = 20
        var radius: Double = 6
        /// 0 is no lid; 1 is shut from above. The lid's edge is flat.
        var topLid: Double = 0
        /// 0 is none; toward 1 an arc is cut up into the eye from below, leaving ^.
        var bottomCurve: Double = 0
        /// Degrees, counter-clockwise.
        var tilt: Double = 0
        var dx: Double = 0
        var dy: Double = 0
    }

    var left = Eye()
    var right = Eye()
    /// Body height factor: below 1 squashed (and as much wider), above stretched.
    var squash: Double = 1
    /// Body length added at the bottom, units.
    var length: Double = 0

    static let idle = CharacterFace()

    /// What the face aims for in `pose`: the expression's shapes, the lids, the gaze,
    /// the body's squash and breath.
    static func target(_ pose: CharacterState.Pose) -> CharacterFace {
        var f = shapes(pose.expression)
        switch pose.lid {
        case .open: break
        case .heavy: f.left.topLid = max(f.left.topLid, 0.25); f.right.topLid = max(f.right.topLid, 0.25)
        case .sleepy: f.left.topLid = 0.5; f.right.topLid = 0.5
        case .asleep: f.left.topLid = 0.88; f.right.topLid = 0.88
        }
        f.left.dx += pose.dx; f.right.dx += pose.dx
        f.left.dy += pose.dy; f.right.dy += pose.dy
        // Squashed (1) is shorter and wider; stretched (-1) taller and narrower.
        f.squash = 1 - 0.18 * pose.squash
        f.length = pose.breath
        return f
    }

    /// Each expression's eyes, before lids and gaze.
    static func shapes(_ e: CharacterExpression) -> CharacterFace {
        var f = CharacterFace()
        switch e {
        case .idle:
            break
        case .curious:
            f.left = Eye(width: 13.4, height: 24.6, radius: 6.7, tilt: 5, dy: 1)
            f.right = Eye(width: 13.4, height: 22.4, radius: 6.7, tilt: 5)
        case .happy:
            let arc = Eye(width: 14, height: 14, radius: 7, bottomCurve: 0.72, dy: 3)
            f.left = arc; f.right = arc
        case .round:
            let o = Eye(width: 14, height: 14, radius: 7, dy: 6)
            f.left = o; f.right = o
        case .alertWiden:
            let w = Eye(width: 14, height: 24, radius: 7, dy: 1)
            f.left = w; f.right = w
        case .alertBang:
            // The bar and the dot, both on the centre line between the eyes' homes.
            f.left = Eye(width: 10, height: 20, radius: 5, dx: 13, dy: 5)
            f.right = Eye(width: 10, height: 10, radius: 5, dx: -13, dy: -13)
        case .oops:
            f.left = Eye(width: 14, height: 4, radius: 2, tilt: -10, dy: -2)
            f.right = Eye(width: 14, height: 4, radius: 2, tilt: 10, dy: -2)
        case .caffeinated:
            let o = Eye(width: 14, height: 19, radius: 7, dy: 1)
            f.left = o; f.right = o
        case .onHold:
            let line = Eye(width: 14, height: 3, radius: 1.5, dy: -1)
            f.left = line; f.right = line
        case .suspicious:
            // The lids slope down toward the middle.
            f.left = Eye(width: 13, height: 20, radius: 6.5, topLid: 0.5, tilt: -6)
            f.right = Eye(width: 13, height: 20, radius: 6.5, topLid: 0.5, tilt: 6)
        case .perk:
            let o = Eye(width: 13.2, height: 22, radius: 6.6, dy: 1)
            f.left = o; f.right = o
        case .wide:
            let w = Eye(width: 14, height: 23, radius: 7, dy: 1)
            f.left = w; f.right = w
        case .shut:
            let line = Eye(width: 13, height: 20, radius: 6.5, topLid: 0.9)
            f.left = line; f.right = line
        case .wink:
            f.left = Eye(width: 13, height: 20, radius: 6.5, topLid: 0.92)
        }
        return f
    }

    /// Kept drawable whatever a spring overshoot did: sizes above zero, lids in 0…1.
    var sanitized: CharacterFace {
        func clean(_ e: Eye) -> Eye {
            var e = e
            e.width = max(0.5, e.width.finite)
            e.height = max(0.5, e.height.finite)
            e.radius = max(0, min(e.radius.finite, e.width / 2, e.height / 2))
            e.topLid = max(0, min(1, e.topLid.finite))
            e.bottomCurve = max(0, min(1, e.bottomCurve.finite))
            e.tilt = e.tilt.finite
            e.dx = e.dx.finite
            e.dy = e.dy.finite
            return e
        }
        var f = self
        f.left = clean(left)
        f.right = clean(right)
        f.squash = max(0.6, min(1.3, squash.finite == 0 ? 1 : squash.finite))
        f.length = max(-4, min(4, length.finite))
        return f
    }

    // MARK: - As numbers, for the springs

    /// Which spring family each value rides: the eye position quick, its shape slower,
    /// the body softest.
    enum Family { case gaze, shape, body }

    static let families: [Family] = {
        let eye: [Family] = [.shape, .shape, .shape, .shape, .shape, .shape, .gaze, .gaze]
        return eye + eye + [.body, .body]
    }()

    var values: [Double] {
        func v(_ e: Eye) -> [Double] {
            [e.width, e.height, e.radius, e.topLid, e.bottomCurve, e.tilt, e.dx, e.dy]
        }
        return v(left) + v(right) + [squash, length]
    }

    init() {}

    init(values v: [Double]) {
        func e(_ i: Int) -> Eye {
            Eye(width: v[i], height: v[i + 1], radius: v[i + 2], topLid: v[i + 3],
                bottomCurve: v[i + 4], tilt: v[i + 5], dx: v[i + 6], dy: v[i + 7])
        }
        left = e(0)
        right = e(8)
        squash = v[16]
        length = v[17]
    }
}

private extension Double {
    var finite: Double { isFinite ? self : 0 }
}

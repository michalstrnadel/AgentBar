import CoreGraphics
import Foundation

/// The hand-off walk: after a click on **Continue in…** (`HandoffMenu`), the
/// session's mascot walks across the open island to the agent it is handing over
/// to, gives it a folded note, and walks back. This is the timing and the path,
/// and nothing else — pure, so what the overlay draws is what the tests pin.
///
/// Points are in the overlay's own coordinates (y up). `from` is the centre of the
/// source row's mark, `to` the centre of the target's mark, or the spot under the
/// last row where a new one would arrive when the target has no row yet.
///
/// Three legs, 1.2 s in all: out on the island's refresh curve, the note handed
/// over on its opening curve (the small overshoot is the hand reaching), and back
/// on its closing curve. With Reduce Motion nobody walks: the note crossfades from
/// one row to the other, sits a moment, and fades.
struct HandoffWalk: Equatable {
    let from: CGPoint
    let to: CGPoint
    let reduceMotion: Bool

    static let outDuration: TimeInterval = 0.5
    static let handDuration: TimeInterval = 0.2
    static let backDuration: TimeInterval = 0.5
    /// Reduce Motion: the crossfade, the moment it sits, the fade.
    static let fadeDuration: TimeInterval = 0.2
    static let restDuration: TimeInterval = 0.4

    /// How far short of the target the walker stops: a mark's width, so the two
    /// stand side by side instead of on top of each other.
    static let gap: CGFloat = 20
    /// The widest the path bows out to the right, so a walk down a column of marks
    /// steps off the column rather than sliding through the marks between.
    static let maxBulge: CGFloat = 24
    /// Where the walker holds the note, from its centre: in front and low.
    static let hand = CGVector(dx: 12, dy: -3)
    /// Steps a second for a mark with no walk of its own (it bobs a point instead).
    static let stepRate: Double = 8

    var duration: TimeInterval {
        reduceMotion ? Self.fadeDuration * 2 + Self.restDuration
                     : Self.outDuration + Self.handDuration + Self.backDuration
    }

    /// Where the walker stops: `gap` short of `to`, on the line between them. A
    /// target closer than that is reached without a step.
    var stop: CGPoint {
        let dx = to.x - from.x, dy = to.y - from.y
        let d = (dx * dx + dy * dy).squareRoot()
        guard d > Self.gap else { return from }
        let k = (d - Self.gap) / d
        return CGPoint(x: from.x + dx * k, y: from.y + dy * k)
    }

    /// The control point of the walk's curve: the leg's middle, pushed right by a
    /// share of how far it goes up or down. A level walk stays level.
    var control: CGPoint {
        let s = stop
        let bulge = min(Self.maxBulge, abs(s.y - from.y) * 0.35)
        return CGPoint(x: (from.x + s.x) / 2 + bulge, y: (from.y + s.y) / 2)
    }

    enum Phase: Equatable { case out, hand, back, done }

    func phase(at t: TimeInterval) -> Phase {
        guard !reduceMotion else { return t >= duration ? .done : .hand }
        if t < Self.outDuration { return .out }
        if t < Self.outDuration + Self.handDuration { return .hand }
        if t < duration { return .back }
        return .done
    }

    /// The walker's centre, snapped to whole points so its pixels stay pixels; nil
    /// when nobody walks (Reduce Motion, or after the walk).
    func walker(at t: TimeInterval) -> CGPoint? {
        guard !reduceMotion else { return nil }
        let p: CGPoint
        switch phase(at: t) {
        case .out:
            p = along(Self.ease(.refresh, t / Self.outDuration))
        case .hand:
            p = stop
        case .back:
            let u = (t - Self.outDuration - Self.handDuration) / Self.backDuration
            p = along(1 - Self.ease(.close, u))
        case .done:
            return nil
        }
        return CGPoint(x: p.x.rounded(), y: (p.y + lift(at: t)).rounded())
    }

    /// One point up on every other step, for a mark that has no walk frames.
    func lift(at t: TimeInterval) -> CGFloat {
        switch phase(at: t) {
        case .out, .back: return Int(t * Self.stepRate) % 2 == 1 ? 1 : 0
        default: return 0
        }
    }

    /// Which walk frame shows, for a loop of `count` frames at `fps`. The hand-over
    /// stands on the first frame — the walk's first frame is its resting pose.
    func frame(at t: TimeInterval, count: Int, fps: Double) -> Int {
        guard count > 1, !reduceMotion else { return 0 }
        switch phase(at: t) {
        case .out: return Int(t * fps) % count
        case .back: return Int((t - Self.outDuration - Self.handDuration) * fps) % count
        default: return 0
        }
    }

    struct Note: Equatable {
        let position: CGPoint
        let opacity: CGFloat
    }

    /// The notes on screen at `t`: one while it is carried and handed over, none on
    /// the way back; under Reduce Motion one at each end while they crossfade.
    func notes(at t: TimeInterval) -> [Note] {
        if reduceMotion {
            let f = Self.fadeDuration
            if t < f {
                let p = CGFloat(t / f)
                return [Note(position: from, opacity: 1 - p), Note(position: to, opacity: p)]
            }
            if t < f + Self.restDuration { return [Note(position: to, opacity: 1)] }
            if t < duration {
                return [Note(position: to, opacity: 1 - CGFloat((t - f - Self.restDuration) / f))]
            }
            return []
        }
        switch phase(at: t) {
        case .out:
            guard let w = walker(at: t) else { return [] }
            return [Note(position: CGPoint(x: w.x + Self.hand.dx, y: w.y + Self.hand.dy), opacity: 1)]
        case .hand:
            let u = (t - Self.outDuration) / Self.handDuration
            let held = CGPoint(x: stop.x + Self.hand.dx, y: stop.y + Self.hand.dy)
            let k = CGFloat(Self.ease(.open, u))
            let p = CGPoint(x: held.x + (to.x - held.x) * k, y: held.y + (to.y - held.y) * k)
            // Taken: it is the target's from the middle of the reach on.
            let opacity: CGFloat = u < 0.5 ? 1 : max(0, 1 - CGFloat((u - 0.5) / 0.5))
            return [Note(position: CGPoint(x: p.x.rounded(), y: p.y.rounded()), opacity: opacity)]
        case .back, .done:
            return []
        }
    }

    /// A point on the walk's curve, 0 at `from` and 1 at `stop`.
    func along(_ k: Double) -> CGPoint {
        let u = CGFloat(k), v = 1 - u, c = control, s = stop
        return CGPoint(x: v * v * from.x + 2 * v * u * c.x + u * u * s.x,
                       y: v * v * from.y + 2 * v * u * c.y + u * u * s.y)
    }

    // MARK: - The island's curves

    enum Curve {
        case refresh, open, close
        var points: (Double, Double, Double, Double) {
            switch self {
            case .refresh: return (0.22, 1, 0.36, 1)
            case .open:    return (0.32, 1.22, 0.42, 1)
            case .close:   return (0.45, 0, 0.2, 1)
            }
        }
    }

    /// The CSS / Core Animation cubic-bezier timing function: progress at time `x`.
    static func ease(_ curve: Curve, _ x: Double) -> Double {
        let x = min(1, max(0, x))
        if x == 0 || x == 1 { return x }
        let (x1, y1, x2, y2) = curve.points
        func bez(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        // x(t) is monotonic for 0 ≤ x1, x2 ≤ 1: bisect for the t that gives x.
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<40 {
            t = (lo + hi) / 2
            if bez(t, x1, x2) < x { lo = t } else { hi = t }
        }
        return bez(t, y1, y2)
    }
}

import CoreGraphics

/// One number on a spring. Stepped with the exact solution rather than by
/// integrating, so a dropped frame or a slow display lands on the same curve.
struct EdgeSpring: Equatable {
    /// How a move feels. Leaving is faster than arriving, and only arriving may
    /// pass its mark.
    enum Gait {
        case opening, sliding, closing

        /// Radians per second.
        var speed: CGFloat {
            switch self {
            case .opening: return 14.5
            case .sliding: return 25
            case .closing: return 25
            }
        }

        /// 1 never passes the target from rest. 0.86 passes it by half a percent.
        var damping: CGFloat { self == .opening ? 0.86 : 1 }
    }

    private(set) var value: CGFloat
    private(set) var velocity: CGFloat = 0
    private(set) var target: CGFloat
    private(set) var gait = Gait.sliding

    init(_ value: CGFloat) {
        self.value = value
        target = value
    }

    var moving: Bool { value != target || velocity != 0 }

    /// A new target from wherever the value is now, keeping its speed.
    mutating func aim(at target: CGFloat, gait: Gait) {
        self.target = target
        self.gait = gait
    }

    mutating func jump(to value: CGFloat) { self = EdgeSpring(value) }

    mutating func step(_ dt: CGFloat) {
        guard moving, dt > 0 else { return }
        let w = gait.speed, z = gait.damping
        let x = value - target, v = velocity
        let next: CGFloat, speed: CGFloat
        if z < 1 {
            let wd = w * (1 - z * z).squareRoot()
            let decay = exp(-z * w * dt), c = cos(wd * dt), s = sin(wd * dt)
            let b = (v + z * w * x) / wd
            next = decay * (x * c + b * s)
            speed = decay * ((b * wd - z * w * x) * c - (x * wd + z * w * b) * s)
        } else {
            let decay = exp(-w * dt), b = v + w * x
            next = decay * (x + b * dt)
            speed = decay * (b - w * (x + b * dt))
        }
        // Interrupted at speed, even a critically damped spring can cross. Closing
        // and sliding stop at the mark instead.
        let crossed = z >= 1 && x != 0 && (next > 0) != (x > 0)
        if crossed || (abs(next) < 0.2 && abs(speed) < 8) {
            value = target
            velocity = 0
        } else {
            value = target + next
            velocity = speed
        }
    }
}

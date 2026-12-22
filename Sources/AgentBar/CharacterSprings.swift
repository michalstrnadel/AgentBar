import Foundation

/// A spring on every number of the face (`CharacterFace`). A new expression only moves
/// the targets; each value is pulled toward its own, underdamped so it overshoots a
/// hair and settles, which is what lets any face morph into any other mid-flight.
///
/// Three families, three feels: the eyes' position quick and nearly critical (a gaze
/// should land, not wobble), their shape slower with a little more give, the body
/// softest and springiest (the landing squash is a bounce).
struct CharacterSprings {
    struct Feel {
        let stiffness: Double
        let damping: Double
        init(stiffness: Double, dampingRatio: Double) {
            self.stiffness = stiffness
            damping = 2 * dampingRatio * stiffness.squareRoot()
        }
    }

    static let gaze = Feel(stiffness: 520, dampingRatio: 0.72)
    static let shape = Feel(stiffness: 300, dampingRatio: 0.55)
    static let body = Feel(stiffness: 190, dampingRatio: 0.3)

    /// Settled: every value this close to its target and this slow.
    static let epsilon = 0.02
    static let velocityEpsilon = 0.05
    /// The integration step: small enough to stay stable at the stiffest spring.
    static let maxStep = 1.0 / 240

    private(set) var value: CharacterFace
    var target: CharacterFace
    private var x: [Double]
    private var v: [Double]
    private let feels: [Feel]

    init(_ face: CharacterFace = .idle) {
        value = face
        target = face
        x = face.values
        v = Array(repeating: 0, count: x.count)
        feels = CharacterFace.families.map {
            switch $0 {
            case .gaze: return Self.gaze
            case .shape: return Self.shape
            case .body: return Self.body
            }
        }
    }

    var settled: Bool {
        let t = target.values
        for i in x.indices where abs(x[i] - t[i]) > Self.epsilon || abs(v[i]) > Self.velocityEpsilon {
            return false
        }
        return true
    }

    /// Straight to the target, at rest: Reduce Motion, or a face appearing.
    mutating func snap(to face: CharacterFace) {
        target = face
        x = face.values
        v = Array(repeating: 0, count: x.count)
        value = face
    }

    /// Moves every value `dt` seconds toward its target (semi-implicit Euler, in small
    /// steps). Once all of them are within reach they are put exactly on it and stop,
    /// so a settled face draws the same frame every time and nothing keeps ticking.
    mutating func step(_ dt: Double) {
        guard dt > 0 else { return }
        let t = target.values
        var left = dt
        while left > 1e-9 {
            let h = min(Self.maxStep, left)
            left -= h
            for i in x.indices {
                let f = feels[i]
                let a = f.stiffness * (t[i] - x[i]) - f.damping * v[i]
                v[i] += a * h
                x[i] += v[i] * h
            }
        }
        if settled {
            x = t
            v = Array(repeating: 0, count: x.count)
        }
        value = CharacterFace(values: x)
    }
}

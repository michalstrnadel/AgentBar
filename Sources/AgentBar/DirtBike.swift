import Foundation

/// A point or a direction, metres, y up.
struct Vec: Equatable {
    var x: Double, y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    static let zero = Vec(0, 0)
    static func + (a: Vec, b: Vec) -> Vec { Vec(a.x + b.x, a.y + b.y) }
    static func - (a: Vec, b: Vec) -> Vec { Vec(a.x - b.x, a.y - b.y) }
    static func * (a: Vec, k: Double) -> Vec { Vec(a.x * k, a.y * k) }
    static func += (a: inout Vec, b: Vec) { a.x += b.x; a.y += b.y }
    func dot(_ b: Vec) -> Double { x * b.x + y * b.y }
    func cross(_ b: Vec) -> Double { x * b.y - y * b.x }
    var length: Double { (x * x + y * y).squareRoot() }
    func turned(_ a: Double) -> Vec {
        let c = cos(a), s = sin(a)
        return Vec(x * c - y * s, x * s + y * c)
    }
}

/// The ground as a row of heights, one every `DirtGround.pitch` metres. A height for every
/// x and nothing hanging over is what makes it cheap to look up and impossible to get under.
struct DirtGround: Equatable {
    static let pitch = 0.2
    var heights: [Double]
    /// Stretches without ground: what falls in there has fallen.
    var pits: [ClosedRange<Double>] = []

    var length: Double { Double(heights.count - 1) * Self.pitch }
    private func index(_ x: Double) -> Int { min(max(Int((x / Self.pitch).rounded(.down)), 0), heights.count - 2) }

    func height(_ x: Double) -> Double {
        let i = index(x), k = min(max(x / Self.pitch - Double(i), 0), 1)
        return heights[i] + (heights[i + 1] - heights[i]) * k
    }
    /// The angle of the ground, radians.
    func slope(_ x: Double) -> Double {
        let i = index(x)
        return atan2(heights[i + 1] - heights[i], Self.pitch)
    }

    /// Where something round touches, or is about to: how far off (negative is inside), and
    /// which way is out.
    struct Touch: Equatable { var gap: Double; var normal: Vec }

    /// At most two: a wheel in a dip rests on both its sides.
    func touches(_ c: Vec, radius: Double, within margin: Double) -> (Touch?, Touch?) {
        let reach = radius + margin
        let from = index(c.x - reach), to = index(c.x + reach)
        var first: Touch?, second: Touch?
        for i in from...to {
            let a = Vec(Double(i) * Self.pitch, heights[i]), d = Vec(Self.pitch, heights[i + 1] - heights[i])
            // Quick way out for ground that is clearly further down.
            if c.y - max(a.y, a.y + d.y) > reach { continue }
            let k = min(max((c - a).dot(d) / d.dot(d), 0), 1), off = c - (a + d * k), l = off.length
            let out = Vec(-d.y, d.x) * (1 / d.length)
            var t: Touch
            if off.dot(out) < -1e-9, k > 0, k < 1 {
                t = Touch(gap: -l - radius, normal: out) // the middle is under it
            } else {
                guard l > 1e-9, off.y > 0 || off.dot(out) > 0 else { continue }
                t = Touch(gap: l - radius, normal: off * (1 / l))
            }
            // Far under a cliff's edge only the nearest way out counts.
            if t.gap < -radius * 2 { t.gap = -radius * 2 }
            guard t.gap < margin else { continue }
            guard let f = first else { first = t; continue }
            let apart = f.normal.dot(t.normal) < 0.93
            if t.gap < f.gap { if apart { second = f }; first = t } else if apart, t.gap < second?.gap ?? margin { second = t }
        }
        return (first, second)
    }
}

/// What the rider does. `lean` is -1 forward … 1 back.
struct DirtInput: Equatable {
    var gas = false, brake = false, lean = 0.0
}

/// A bike and who sits on it: a frame between two sprung wheels, moved by one fixed step
/// (`DirtBike.dt`) whatever the screen does. The wheels are held to the frame across their
/// travel by impulses and along it by springs; they touch the ground with impulses that
/// look a step ahead, so nothing fast gets through it.
///
/// A value without a clock, a screen or chance: the same start and the same input are the
/// same ride, on the Mac and on the iPhone.
struct DirtBike: Equatable {
    static let dt = 1.0 / 240
    private static let rounds = 10

    static let gravity = 12.0
    static let wheelRadius = 0.34
    static let frameMass = 100.0, wheelMass = 11.0
    static let frameInertia = 21.0, wheelInertia = 0.85
    /// The axles in the frame's own axes, at rest under the rider's weight.
    static let axles = [Vec(-0.68, -0.38), Vec(0.74, -0.38)]
    /// Which way each wheel travels: the fork leans back, as a fork does.
    static let travelAxes = [Vec(0.10, 1), Vec(-0.36, 1)].map { $0 * (1 / $0.length) }
    static let bump = 0.18, travel = 0.28, droop = 0.10
    static let spring = 12_000.0, bumpSpring = 110_000.0, damping = 1_350.0
    static let topSpeed = 13.4, backSpeed = 3.5
    static let push = 440.0, brakes = 460.0
    /// How much of the engine's turning reaches the frame. All of it would be a machine
    /// only a professional keeps on two wheels.
    static let kick = 0.45
    static let grip = 1.5
    /// Turning in the air: how fast at most, and how quickly it gets there.
    static let spinRate = 6.2, spinPull = 20.0
    static let groundLean = 420.0
    /// The rider, who must not touch the ground.
    static let head = Vec(-0.06, 0.50), headRadius = 0.28
    static let belly = Vec(0.02, -0.33)

    struct Body: Equatable {
        var p: Vec, v = Vec.zero
        var angle = 0.0, spin = 0.0
    }

    var frame: Body
    /// Rear, front.
    var wheels: [Body]
    /// How far each wheel is pushed in, metres; 0 at rest.
    private(set) var squeeze = [0.0, 0.0]
    private(set) var down = [false, false]
    /// The rider's weight on its way to where the input wants it.
    private(set) var lean = 0.0
    /// The rear wheel turns faster than the ground passes, metres a second.
    private(set) var slip = 0.0
    private var held = [0.0, 0.0]
    /// The hardest a wheel came down in this step, metres a second.
    private(set) var knock = 0.0
    private(set) var headDown = false

    var airborne: Bool { !down[0] && !down[1] }
    var speed: Double { frame.v.x }
    static func headPoint(lean: Double) -> Vec { Vec(head.x - 0.16 * lean, head.y - 0.03 * abs(lean)) }
    var headPoint: Vec { frame.p + Self.headPoint(lean: lean).turned(frame.angle) }

    /// Standing on the ground at `x`, already settled into its springs.
    init(at x: Double, on ground: DirtGround) {
        let a = atan2(ground.height(x + 0.7) - ground.height(x - 0.7), 1.4)
        let p = Vec(x, ground.height(x)) + Vec(0, Self.wheelRadius + 0.42).turned(a)
        frame = Body(p: p, angle: a)
        wheels = Self.axles.map { Body(p: p + $0.turned(a)) }
        for _ in 0..<240 { step(DirtInput(), on: ground) }
        for i in 0..<2 { wheels[i].v = .zero; wheels[i].spin = 0 }
        frame.v = .zero; frame.spin = 0
    }

    private struct Contact { var body: Int; var arm: Vec; var n: Vec; var limit: Double; var round: Bool; var normal = 0.0, along = 0.0 }

    /// One step of `dt`. `limp` is a bike nobody holds any more.
    mutating func step(_ input: DirtInput, on ground: DirtGround, limp: Bool = false) {
        let h = Self.dt
        let wantedLean = limp ? 0 : min(max(input.lean, -1), 1)
        lean += min(max(wantedLean - lean, -h * 7), h * 7)
        let air = airborne

        frame.v.y -= Self.gravity * h
        for i in 0..<2 { wheels[i].v.y -= Self.gravity * h }
        // The wind: nothing at a trot, enough to end a long downhill.
        frame.v.x -= frame.v.x * abs(frame.v.x) * 0.0022 * h

        // The engine turns the wheel one way and the frame the other.
        let rim = -wheels[0].spin * Self.wheelRadius
        var torque = 0.0
        if !limp, input.gas, !input.brake {
            torque = Self.push * min(1, max(0, (Self.topSpeed - rim) / 4)) * (air ? 0.35 : 1)
        } else if !limp, input.brake, frame.v.dot(Vec(1, 0).turned(frame.angle)) < 0.5, !air {
            // Standing, the brake walks it backwards: the way out of a hole.
            torque = -Self.push * 0.45 * min(1, max(0, (Self.backSpeed + rim) / 2))
        }
        wheels[0].spin -= torque / Self.wheelInertia * h
        frame.spin += torque * Self.kick / Self.frameInertia * h
        if !limp, input.brake, torque == 0 {
            for i in 0..<2 {
                let most = Self.brakes * (i == 0 ? 1 : 0.8) / Self.wheelInertia * h
                let d = min(max(frame.spin - wheels[i].spin, -most), most)
                wheels[i].spin += d
                frame.spin -= d * Self.wheelInertia * Self.kick / Self.frameInertia
            }
        }

        if limp {} else if air {
            if wantedLean != 0 {
                let d = wantedLean * Self.spinRate - frame.spin
                // Never slower for leaning the way it already turns.
                if d * wantedLean > 0 { frame.spin += min(max(d, -Self.spinPull * h), Self.spinPull * h) }
            } else { frame.spin -= frame.spin * 0.6 * h }
        } else {
            // Forward counts for more on the rear wheel alone: a wheelie past its balance can be saved.
            let saves = lean < 0 && down[0] && !down[1] ? 2.8 : 1
            frame.spin += lean * saves * Self.groundLean / Self.frameInertia * h
            // One wheel up: a little calmer than nature, so a wheelie can be held and saved.
            if down[0] != down[1] { frame.spin -= frame.spin * 1.8 * h }
        }

        // The springs, and what the frame holds the wheels with.
        var across = [Vec.zero, Vec.zero], arms = across, along = across
        for i in 0..<2 {
            let u = Self.travelAxes[i].turned(frame.angle), n = Vec(u.y, -u.x)
            let arm = wheels[i].p - frame.p, d = arm - Self.axles[i].turned(frame.angle)
            across[i] = n; arms[i] = arm; along[i] = u
            squeeze[i] = d.dot(u)
            let closing = (wheels[i].v - pointVelocity(arm)).dot(u)
            var f = Self.frameMass * Self.gravity / 2 + Self.spring * squeeze[i]
                + Self.damping * closing * (closing < 0 ? 0.7 : 1)
            if squeeze[i] > Self.bump { f += Self.bumpSpring * (squeeze[i] - Self.bump) }
            exchange(i, u * (-max(0, min(f, 60_000)) * h), arm)
            exchange(i, n * held[i], arm)
        }

        // What is touched, or would be before the next step.
        var contacts: [Contact] = []
        let margin = 0.16
        for i in 0..<2 {
            let (a, b) = ground.touches(wheels[i].p, radius: Self.wheelRadius, within: margin)
            for t in [a, b] { if let t { contacts.append(Contact(body: i, arm: .zero, n: t.normal, limit: Self.allowed(t.gap), round: true)) } }
        }
        let belly = Self.belly.turned(frame.angle)
        if let t = ground.touches(frame.p + belly, radius: 0.05, within: margin).0 {
            contacts.append(Contact(body: 2, arm: belly, n: t.normal, limit: Self.allowed(t.gap), round: false))
        }
        if limp { // Alone, its handlebar keeps it off its head.
            for q in [Vec(0.45, 0.42), Vec(-0.8, 0.2)] {
                let arm = q.turned(frame.angle)
                if let t = ground.touches(frame.p + arm, radius: 0.06, within: margin).0 {
                    contacts.append(Contact(body: 2, arm: arm, n: t.normal, limit: Self.allowed(t.gap), round: false))
                }
            }
        }
        let before = wheels.map(\.v)

        for _ in 0..<Self.rounds {
            for i in 0..<2 {
                let c = arms[i].cross(across[i])
                let mass = 1 / (1 / Self.wheelMass + 1 / Self.frameMass + c * c / Self.frameInertia)
                let drift = (arms[i] - Self.axles[i].turned(frame.angle)).dot(across[i])
                let v = (wheels[i].v - pointVelocity(arms[i])).dot(across[i])
                let j = -(v + drift * 0.2 / h) * mass
                held[i] += j
                exchange(i, across[i] * j, arms[i])
                // The ends of its travel.
                let s = squeeze[i], close = (wheels[i].v - pointVelocity(arms[i])).dot(along[i])
                let cu = arms[i].cross(along[i]), mu = 1 / (1 / Self.wheelMass + 1 / Self.frameMass + cu * cu / Self.frameInertia)
                let most = (Self.travel - s) / h * (s > Self.travel ? 0.2 : 1), least = (-Self.droop - s) / h * (s < -Self.droop ? 0.2 : 1)
                if close > most { exchange(i, along[i] * ((most - close) * mu), arms[i]) }
                else if close < least { exchange(i, along[i] * ((least - close) * mu), arms[i]) }
            }
            for k in contacts.indices { solve(&contacts[k]) }
        }

        // Where everything went.
        frame.p += frame.v * h; frame.angle += frame.spin * h
        for i in 0..<2 { wheels[i].p += wheels[i].v * h; wheels[i].angle += wheels[i].spin * h }

        let was = down
        down = [false, false]; knock = 0; slip = 0
        for c in contacts where c.round && c.normal > 0 {
            down[c.body] = true
            if !was[c.body] { knock = max(knock, -before[c.body].dot(c.n)) }
            if c.body == 0 { slip = -wheels[0].spin * Self.wheelRadius - wheels[0].v.dot(Vec(c.n.y, -c.n.x)) }
        }
        headDown = !limp && ground.touches(headPoint, radius: Self.headRadius, within: 0).0 != nil
        if limp { held = [0, 0] } else { held = held.map { $0 * 0.85 } }
        hold(ground)
    }

    /// How fast it may still come closer: what is left of the way, or back out if it is in.
    private static func allowed(_ gap: Double) -> Double {
        gap > 0 ? -gap / dt : min(max(-gap - 0.004, 0) * 0.2 / dt, 4)
    }

    private func pointVelocity(_ arm: Vec) -> Vec { frame.v + Vec(-arm.y, arm.x) * frame.spin }

    /// An impulse on a wheel, and its opposite on the frame at the same place.
    private mutating func exchange(_ i: Int, _ j: Vec, _ arm: Vec) {
        wheels[i].v += j * (1 / Self.wheelMass)
        frame.v += j * (-1 / Self.frameMass)
        frame.spin -= arm.cross(j) / Self.frameInertia
    }

    private mutating func solve(_ c: inout Contact) {
        let t = Vec(c.n.y, -c.n.x)
        if c.round {
            let i = c.body
            var j = (c.limit - wheels[i].v.dot(c.n)) * Self.wheelMass
            let n = max(0, c.normal + j); j = n - c.normal; c.normal = n
            wheels[i].v += c.n * (j / Self.wheelMass)
            let r = Self.wheelRadius, mass = 1 / (1 / Self.wheelMass + r * r / Self.wheelInertia)
            let v = wheels[i].v.dot(t) + wheels[i].spin * r
            let most = Self.grip * c.normal, a = min(max(c.along - v * mass, -most), most), k = a - c.along
            c.along = a
            wheels[i].v += t * (k / Self.wheelMass)
            wheels[i].spin += k * r / Self.wheelInertia
        } else {
            func mass(_ d: Vec) -> Double { let q = c.arm.cross(d); return 1 / (1 / Self.frameMass + q * q / Self.frameInertia) }
            let n = max(0, c.normal + (c.limit - pointVelocity(c.arm).dot(c.n)) * mass(c.n)), j = c.n * (n - c.normal)
            c.normal = n
            frame.v += j * (1 / Self.frameMass); frame.spin += c.arm.cross(j) / Self.frameInertia
            let most = 0.25 * c.normal, a = min(max(c.along - pointVelocity(c.arm).dot(t) * mass(t), -most), most), f = t * (a - c.along)
            c.along = a
            frame.v += f * (1 / Self.frameMass); frame.spin += c.arm.cross(f) / Self.frameInertia
        }
    }

    /// The last word on what is possible: no speed or spin beyond reason, nobody left of the
    /// start, and no wheel whose middle is under the ground.
    private mutating func hold(_ ground: DirtGround) {
        func calm(_ b: inout Body, spin: Double) {
            let l = b.v.length
            if !(l < 1e6) { b.v = .zero } else if l > 32 { b.v = b.v * (32 / l) }
            b.spin = min(max(b.spin.isFinite ? b.spin : 0, -spin), spin)
        }
        calm(&frame, spin: 12)
        for i in 0..<2 {
            calm(&wheels[i], spin: 90)
            let floor = ground.height(wheels[i].p.x)
            if wheels[i].p.y < floor { wheels[i].p.y = floor; wheels[i].v.y = max(0, wheels[i].v.y) }
        }
        if frame.p.x < 1 { frame.p.x = 1; frame.v.x = max(0, frame.v.x) }
    }

    /// Moving and stored energy, joules over the frame's own at rest: for the tests.
    var energy: Double {
        var e = Self.frameMass * (frame.v.dot(frame.v) / 2 + Self.gravity * frame.p.y) + Self.frameInertia * frame.spin * frame.spin / 2
        for w in wheels { e += Self.wheelMass * (w.v.dot(w.v) / 2 + Self.gravity * w.p.y) + Self.wheelInertia * w.spin * w.spin / 2 }
        return e
    }
}

/// Somebody thrown off: round, and quite springy.
struct DirtTumble: Equatable {
    var p: Vec, v: Vec, angle: Double, spin: Double
    static let radius = 0.3

    mutating func step(on ground: DirtGround) {
        let h = DirtBike.dt
        v.y -= DirtBike.gravity * h
        if let t = ground.touches(p, radius: Self.radius, within: 0.16).0 {
            let vn = v.dot(t.normal), room = max(t.gap, 0) / h
            if vn < -room {
                let along = Vec(t.normal.y, -t.normal.x), vt = v.dot(along)
                v = t.normal * (vn < -1.5 ? -vn * 0.38 : -room) + along * (vt * (vn < -1.5 ? 0.8 : 1 - 2.5 * h))
                spin += (-v.dot(along) / Self.radius - spin) * 0.3
            }
            if t.gap < 0 { p += t.normal * (-t.gap * 0.3) }
        }
        p += v * h; angle += spin * h
    }
}

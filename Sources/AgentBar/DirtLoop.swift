import Foundation

/// **Dirt Loop**: the island's third game. The character rides a bike over hills against
/// the clock: gas, brake, and its weight back or forward, which lifts the front wheel on
/// the ground and turns the bike over in the air. The name is the game (a loop turned in
/// the air over dirt) and an agent's own word for going round until it is done.
///
/// One number counts, seconds: a flip landed takes one off, a fall adds two. A fall goes
/// back to the last flag at once and the clock runs on. Six tracks, and one without an end
/// (`DirtEndless`), where the distance counts and the first fall is the last.
///
/// Like `BreakGame` this is the whole game as a value, with `DirtBike` as its physics: time
/// comes in as `dt` and is spent in steps of one length, so it is the same ride at 60 and
/// at 120 frames a second. `DirtScene` draws it, on the Mac and on the iPhone.
struct DirtLoop {
    enum Phase: Equatable {
        /// Choosing a track. Nothing moves.
        case title
        /// At the start line; the clock waits for the gas.
        case ready
        case riding
        /// On the ground, `t` seconds ago.
        case fallen(t: Double)
        /// Over the line, still rolling.
        case finished(t: Double)
        case over
    }

    /// What a stretch of time brought, for the ears, the fingertips and the dust.
    struct Events: Equatable {
        var landed = 0.0, flips = 0
        var fell = false, flag = false, finished = false, over = false, back = false
        mutating func add(_ e: Events) {
            landed = max(landed, e.landed); flips += e.flips
            fell = fell || e.fell; flag = flag || e.flag; finished = finished || e.finished; over = over || e.over; back = back || e.back
        }
    }

    static let flipBonus = 1.0, fallCost = 2.0
    /// From the fall to standing at the flag again. A new press of the gas is quicker.
    static let fallTime = 0.8, impatient = 0.3
    /// The bike rolls on this long after the line.
    static let rollOut = 1.1

    private(set) var phase = Phase.title
    private(set) var track: DirtTrack
    private(set) var bike: DirtBike
    /// The bike one step ago, so that what is drawn never stutters (`shown`).
    private var before: DirtBike
    /// The one thrown off, while down.
    private(set) var thrown: DirtTumble?
    private var thrownBefore: DirtTumble?
    private var endless: DirtEndless?
    var input = DirtInput()
    private var gasBefore = false

    /// Seconds ridden, a whole number of steps.
    private(set) var ticks = 0
    private(set) var flips = 0, falls = 0
    private(set) var flagsPassed = 0
    /// Turned since the wheels left the ground, radians; back is more.
    private(set) var turned = 0.0
    private(set) var airTime = 0.0
    /// Turned over and not yet safely down.
    private var pending = 0, settled = 0.0
    private var owed = 0.0

    init(track: DirtTrack = .firstCommit) {
        self.track = track
        bike = DirtBike(at: track.flags[0], on: track.ground)
        before = bike
    }

    // MARK: - Starting

    mutating func start(_ t: DirtTrack) {
        self = DirtLoop(track: t)
        phase = .ready
    }
    mutating func startEndless(seed: UInt64) {
        let e = DirtEndless(seed: seed)
        self = DirtLoop(track: e.track)
        endless = e
        phase = .ready
    }
    /// The same track from its start. Without an end it is a new one.
    mutating func again(seed: UInt64) { if track.endless { startEndless(seed: seed) } else { start(track) } }

    /// Back to the last flag, by choice or after a fall.
    mutating func toFlag() {
        bike = DirtBike(at: track.flags[flagsPassed], on: track.ground)
        before = bike
        thrown = nil; thrownBefore = nil
        turned = 0; airTime = 0; pending = 0
        if phase != .ready { phase = .riding }
    }

    // MARK: - The numbers

    var clock: Double { Double(ticks) * DirtBike.dt }
    /// What counts.
    var seconds: Double { max(0, clock - Double(flips) * Self.flipBonus + Double(falls) * Self.fallCost) }
    var metres: Int { max(0, Int(bike.frame.p.x - track.flags[0])) + flips * 10 }
    var playing: Bool { switch phase { case .riding, .fallen, .ready: return true; default: return false } }
    /// 0…1 of the way to the line.
    var progress: Double {
        guard let end = track.finish else { return 0 }
        return min(max((bike.frame.p.x - track.flags[0]) / (end - track.flags[0]), 0), 1)
    }

    // MARK: - Time

    @discardableResult mutating func step(dt: Double) -> Events {
        var ev = Events()
        guard phase != .title, phase != .over else { return ev }
        owed += min(max(dt, 0), 0.05)
        while owed >= DirtBike.dt - 1e-9 {
            owed -= DirtBike.dt
            ev.add(tick())
        }
        owed = max(owed, 0)
        return ev
    }

    /// The bike and the one thrown off, exactly as far as time has come between two steps.
    var shown: (bike: DirtBike, thrown: DirtTumble?) {
        let k = min(max(owed / DirtBike.dt, 0), 1)
        func mix(_ a: DirtBike.Body, _ b: DirtBike.Body) -> DirtBike.Body {
            var m = b
            m.p = a.p + (b.p - a.p) * k; m.angle = a.angle + (b.angle - a.angle) * k
            return m
        }
        var b = bike
        b.frame = mix(before.frame, bike.frame)
        for i in 0..<2 { b.wheels[i] = mix(before.wheels[i], bike.wheels[i]) }
        guard var t = thrown, let f = thrownBefore else { return (b, thrown) }
        t.p = f.p + (t.p - f.p) * k; t.angle = f.angle + (t.angle - f.angle) * k
        return (b, t)
    }

    private mutating func tick() -> Events {
        var ev = Events()
        let pressed = input.gas && !gasBefore
        gasBefore = input.gas
        before = bike; thrownBefore = thrown
        switch phase {
        case .title, .over: return ev
        case .ready:
            guard input.gas || input.brake else { return ev }
            phase = .riding
            fallthrough
        case .riding:
            ticks += 1
            bike.step(input, on: track.ground)
            ride(&ev)
        case .fallen(let t):
            let now = t + DirtBike.dt
            phase = .fallen(t: now)
            if !track.endless { ticks += 1 }
            bike.step(DirtInput(), on: track.ground, limp: true)
            thrown?.step(on: track.ground)
            if now >= Self.fallTime || (pressed && now >= Self.impatient) {
                if track.endless { phase = .over; ev.over = true } else { toFlag(); ev.back = true }
            }
        case .finished(let t):
            phase = .finished(t: t + DirtBike.dt)
            var roll = DirtInput(); roll.brake = bike.speed > 1 && !bike.airborne
            bike.step(roll, on: track.ground)
            if t + DirtBike.dt >= Self.rollOut || bike.headDown { phase = .over; ev.over = true }
        }
        return ev
    }

    private mutating func ride(_ ev: inout Events) {
        let x = bike.frame.p.x
        if bike.airborne {
            airTime += DirtBike.dt
            turned += bike.frame.spin * DirtBike.dt
            settled = 0
            pending = Self.flips(turned)
        } else {
            if airTime > 0.12 { ev.landed = bike.knock }
            airTime = 0
            // A flip counts once it is ridden away from.
            settled += DirtBike.dt
            if settled > 0.15 {
                if pending > 0 { flips += pending; ev.flips = pending; pending = 0 }
                turned = 0
            }
        }
        let inPit = track.ground.pits.contains { $0.contains(x) && bike.frame.p.y < track.ground.height($0.lowerBound - 0.01) - 1.6 }
        if bike.headDown || inPit {
            falls += 1; pending = 0
            phase = .fallen(t: 0)
            let up = Vec(0, 1).turned(bike.frame.angle)
            thrown = DirtTumble(p: bike.headPoint, v: bike.frame.v * 0.8 + up * 1.5 + Vec(0, 2.5), angle: bike.frame.angle, spin: bike.frame.spin)
            thrownBefore = thrown
            ev.fell = true
            return
        }
        while flagsPassed + 1 < track.flags.count, x >= track.flags[flagsPassed + 1] { flagsPassed += 1; ev.flag = true }
        if let end = track.finish, x >= end {
            flips += pending; ev.flips = pending; pending = 0
            phase = .finished(t: 0)
            ev.finished = true
        }
        if endless != nil, x > track.ground.length - 90 {
            endless?.grow(to: x + 160)
            if let t = endless?.track { track = t }
        }
    }

    /// Full turns in `turned`, either way. The ramp gives a part of the first and the
    /// landing takes a part of the last, so a little short of round is round.
    static func flips(_ turned: Double) -> Int { Int((abs(turned) + 1.1) / (2 * .pi)) }

    // MARK: - The best of each track

    enum Prefs {
        static let endlessKey = "dirtLoopMetres"
        static func key(_ t: DirtTrack) -> String { "dirtLoopTime." + t.id }
        /// The best time, seconds.
        static func best(_ t: DirtTrack, _ d: UserDefaults = .standard) -> Double? {
            let v = d.double(forKey: key(t))
            return v > 0 ? v : nil
        }
        @discardableResult static func record(_ seconds: Double, _ t: DirtTrack, _ d: UserDefaults = .standard) -> Bool {
            guard best(t, d).map({ seconds < $0 }) ?? true else { return false }
            d.set(max(seconds, 0.01), forKey: key(t))
            return true
        }
        static func metres(_ d: UserDefaults = .standard) -> Int { d.integer(forKey: endlessKey) }
        @discardableResult static func record(metres m: Int, _ d: UserDefaults = .standard) -> Bool {
            guard m > metres(d) else { return false }
            d.set(m, forKey: endlessKey)
            return true
        }
        static func stars(_ t: DirtTrack, _ d: UserDefaults = .standard) -> Int { best(t, d).map(t.stars) ?? 0 }
        static func allStars(_ d: UserDefaults = .standard) -> Int { DirtTrack.all.reduce(0) { $0 + stars($1, d) } }
        /// The first track not finished yet, or the first with stars to win.
        static func next(_ d: UserDefaults = .standard) -> Int {
            DirtTrack.all.firstIndex { best($0, d) == nil } ?? DirtTrack.all.firstIndex { stars($0, d) < 3 } ?? 0
        }
        /// The controls have been shown, in the first ride itself.
        static let knownKey = "dirtLoopKnown"
        static func known(_ d: UserDefaults = .standard) -> Bool { d.bool(forKey: knownKey) }
        static func learn(_ d: UserDefaults = .standard) { d.set(true, forKey: knownKey) }
    }

    /// Kept if it is a best; true when it is.
    func record(_ d: UserDefaults) -> Bool {
        if track.endless { return Prefs.record(metres: metres, d) }
        switch phase { case .finished, .over: return Prefs.record(seconds, track, d); default: return false }
    }

    /// What made the number, for the end of a ride: "2 flips, 1 fall".
    var made: String {
        var m: [String] = []
        if flips > 0 { m.append(flips == 1 ? "1 flip" : "\(flips) flips") }
        if falls > 0, !track.endless { m.append(falls == 1 ? "1 fall" : "\(falls) falls") }
        return m.joined(separator: ", ")
    }

    /// "23.41 s", and past a minute "1:03.41".
    static func say(_ s: Double) -> String {
        let c = Int((s * 100).rounded(.down)), m = c / 6000, r = c % 6000
        let two = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
        return m > 0 ? "\(m):\(two(r / 100)).\(two(r % 100))" : "\(r / 100).\(two(r % 100)) s"
    }
}

/// The controls, told in the first ride itself, one at a time and only until they are used.
struct DirtLessons {
    enum Lesson { case gas, lean }
    private(set) var now: Lesson?
    private var leaned = 0.0
    private(set) var known: Bool

    init(known: Bool) { self.known = known }

    /// True once, when everything has been shown.
    mutating func update(_ g: DirtLoop, dt: Double) -> Bool {
        guard !known, g.playing else { now = nil; return false }
        if g.input.lean != 0 { leaned += dt }
        if g.bike.speed < 4, g.progress < 0.04 { now = .gas }
        else if leaned > 0.5 { now = nil; known = true; return true }
        else { now = g.progress > 0.04 ? .lean : nil }
        return false
    }
}

/// Rides by itself: for the tests, which have it finish every track, and for the ride
/// behind the title. On the ground it tries a few ways to go on and takes the first that
/// ends well two seconds later; in the air it turns to the ground it will come down on.
struct DirtRider {
    /// Takes the flips there is time for.
    var showy = false
    private var plan = 0, planned = 0.0
    private var flipping: Double?

    init(showy: Bool = false) { self.showy = showy }

    mutating func input(for g: DirtLoop) -> DirtInput {
        guard g.phase == .riding || g.phase == .ready else { flipping = nil; planned = 0; return DirtInput() }
        if g.bike.airborne {
            if showy, flipping == nil, g.airTime > 0.05 {
                let left = Self.airLeft(g.bike, g.track.ground)
                if left.time > 1.15, let turn = [2 * Double.pi, -2 * .pi].first(where: { Self.lands(g, turn: $0) }) { flipping = turn } else { flipping = 0 }
            }
            return Self.fly(g.bike, g.track.ground, turn: (flipping ?? 0) - g.turned, whole: flipping ?? 0)
        }
        flipping = nil
        if g.clock >= planned || planned > g.clock + 1 {
            planned = g.clock + 0.12
            plan = (0..<4).first { Self.goesWell(g.bike, g.track, $0) } ?? 0
        }
        return Self.drive(g.bike, g.track.ground, plan)
    }

    private static func drive(_ b: DirtBike, _ ground: DirtGround, _ plan: Int) -> DirtInput {
        var i = DirtInput()
        // Nose over the ground it is on: too high, weight forward; too low, back.
        let slope = atan2(ground.height(b.frame.p.x + 0.9) - ground.height(b.frame.p.x - 0.7), 1.6)
        let high = (b.frame.angle - slope).remainder(dividingBy: 2 * .pi) + b.frame.spin * 0.12
        i.lean = min(max(-high * 2.2, -1), 1)
        if abs(i.lean) < 0.15 { i.lean = 0 }
        switch plan {
        case 0: i.gas = high < 0.75
        case 1: i.gas = b.speed < 9 && high < 0.6
        case 2: i.gas = b.speed < 6 && high < 0.6; i.brake = b.speed > 7
        default: i.gas = b.speed < 3.5 && high < 0.6; i.brake = b.speed > 4.5
        }
        return i
    }

    /// Where and when it comes down, by its middle.
    static func airLeft(_ b: DirtBike, _ ground: DirtGround) -> (time: Double, x: Double) {
        var p = b.frame.p, v = b.frame.v, t = 0.0
        while t < 4, p.y > ground.height(p.x) + 0.72 { v.y -= DirtBike.gravity * 0.02; p += v * 0.02; t += 0.02 }
        return (t, p.x)
    }

    private static func fly(_ b: DirtBike, _ ground: DirtGround, turn: Double, whole: Double) -> DirtInput {
        let end = airLeft(b, ground)
        let slope = atan2(ground.height(end.x + 0.8) - ground.height(end.x - 0.8), 1.6)
        // The angle to be at, the way round that was chosen.
        var off = slope - b.frame.angle
        if whole != 0, abs(turn) > .pi * 0.7 {
            off = off.remainder(dividingBy: 2 * .pi)
            if off * whole < 0 { off += whole > 0 ? 2 * .pi : -2 * .pi }
        } else { off = off.remainder(dividingBy: 2 * .pi) }
        let want = min(max(off * 5, -DirtBike.spinRate), DirtBike.spinRate), d = want - b.frame.spin
        var i = DirtInput()
        i.lean = abs(d) < 0.35 ? 0 : d > 0 ? 1 : -1
        i.gas = whole >= 0 && end.time < 0.25
        return i
    }

    private static func lands(_ g: DirtLoop, turn: Double) -> Bool {
        var g = g
        for _ in 0..<800 {
            g.input = fly(g.bike, g.track.ground, turn: turn - g.turned, whole: turn)
            let e = g.step(dt: DirtBike.dt)
            if e.fell { return false }
            if e.flips > 0 { return true }
            if !g.bike.airborne, g.bike.down[0], g.bike.down[1], g.airTime == 0, DirtLoop.flips(g.turned) == 0 { return false }
        }
        return false
    }

    private static func goesWell(_ bike: DirtBike, _ track: DirtTrack, _ plan: Int) -> Bool {
        var b = bike
        for k in 0..<560 {
            // Off the plan after a while: what matters is that it can still be saved.
            b.step(b.airborne ? fly(b, track.ground, turn: 0, whole: 0) : drive(b, track.ground, k < 120 ? plan : 0), on: track.ground)
            if b.headDown || track.ground.pits.contains(where: { $0.contains(b.frame.p.x) && b.frame.p.y < track.ground.height($0.lowerBound - 0.01) - 1.6 }) { return false }
        }
        return true
    }
}

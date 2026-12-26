import Foundation

/// Somewhere to ride: the ground, the flags a fall goes back to, and where it ends.
struct DirtTrack: Equatable {
    var id: String
    var name: String
    var ground: DirtGround
    /// The start is the first.
    var flags: [Double]
    /// nil on the track that never ends.
    var finish: Double?
    /// Seconds for three stars and for two; one is for getting there.
    var three = 0.0, two = 0.0

    var endless: Bool { finish == nil }
    func stars(_ seconds: Double) -> Int { seconds <= three ? 3 : seconds <= two ? 2 : 1 }
}

/// Lays ground piece by piece, each starting where the one before it ended.
struct DirtBuilder: Equatable {
    private(set) var ground: DirtGround
    private(set) var flags: [Double] = []
    private var y: Double { ground.heights[ground.heights.count - 1] }
    var x: Double { ground.length }

    /// Starts with room behind the start line.
    init() { ground = DirtGround(heights: Array(repeating: 0, count: 31)); flags = [4] }

    /// `f` runs 0…1 over `length` metres and gives the height over where it started.
    private mutating func lay(_ length: Double, _ f: (Double) -> Double) {
        let n = max(1, Int((length / DirtGround.pitch).rounded())), base = y
        for i in 1...n { ground.heights.append(base + f(Double(i) / Double(n))) }
    }
    mutating func run(_ length: Double) { lay(length) { _ in 0 } }
    /// Up (or down) and level again.
    mutating func rise(_ length: Double, _ up: Double) { lay(length) { up * (1 - cos($0 * .pi)) / 2 } }
    mutating func hill(_ length: Double, _ up: Double) { lay(length) { up * (1 - cos($0 * 2 * .pi)) / 2 } }
    /// A ramp that gets steeper and ends in the air.
    mutating func kick(_ length: Double, _ up: Double, steep: Double = 2.3) { lay(length) { up * pow($0, steep) } }
    /// The far side of a jump: steepest first.
    mutating func land(_ length: Double, _ fall: Double) { lay(length) { -fall * (1 - pow(1 - $0, 1.8)) } }
    mutating func step(_ up: Double) { lay(DirtGround.pitch * 2) { up * $0 } }
    mutating func waves(_ n: Int, _ length: Double, _ up: Double) { for _ in 0..<n { hill(length, up) } }
    /// No ground for `length` metres, and on again `up` higher.
    mutating func pit(_ length: Double, _ up: Double = 0) {
        let from = x
        step(-9); run(length - 0.8); step(9 + up)
        ground.pits.append(from...x)
    }
    /// Where a fall comes back to: always on the level.
    mutating func flag() { run(2); flags.append(x); run(2) }

    func track(_ id: String, _ name: String, three: Double, two: Double) -> DirtTrack {
        var b = self
        b.run(4)
        let end = b.x
        b.run(30)
        return DirtTrack(id: id, name: name, ground: b.ground, flags: flags, finish: end, three: three, two: two)
    }
}

extension DirtTrack {
    /// In the order they get harder.
    static let all: [DirtTrack] = [firstCommit, openIssues, coldCache, mergeRidge, forcePush, production]

    /// Rolling ground, two easy jumps.
    static let firstCommit: DirtTrack = {
        var b = DirtBuilder()
        b.run(16); b.hill(14, 1.0); b.hill(16, 1.5); b.run(8)
        b.kick(8, 1.5, steep: 1.8); b.run(3); b.land(8, 1.5); b.run(12)
        b.flag()
        b.rise(12, 2.2); b.run(6); b.rise(14, -2.8); b.run(10)
        b.kick(9, 2.2, steep: 1.8); b.run(2); b.land(12, 2.6); b.run(10)
        b.flag()
        b.waves(3, 8, 0.7); b.run(8); b.hill(14, 2.2); b.run(6); b.kick(8, 1.8, steep: 1.8); b.run(3); b.land(10, 2.4); b.run(6)
        return b.track("first-commit", "First Commit", three: 22.5, two: 30)
    }()

    /// Its middle jump is long enough for a flip.
    static let openIssues: DirtTrack = {
        var b = DirtBuilder()
        b.run(14); b.kick(8, 1.8); b.run(2); b.land(9, 1.8); b.run(8); b.hill(12, 1.4); b.run(6)
        b.flag()
        b.run(4); b.rise(16, -4); b.run(6); b.kick(11, 4.2); b.step(-1.2); b.run(3); b.land(18, 5.4); b.run(14)
        b.flag()
        b.waves(4, 7, 0.8); b.run(8); b.rise(12, 4); b.run(5); b.kick(6, 1.5); b.land(14, 4.5); b.run(12)
        b.kick(5, 2.1, steep: 3); b.run(8); b.land(10, 2.1); b.run(8)
        return b.track("open-issues", "Open Issues", three: 24, two: 33)
    }()

    /// The first pits.
    static let coldCache: DirtTrack = {
        var b = DirtBuilder()
        b.run(18); b.kick(7, 1.4); b.pit(5); b.run(1); b.land(7, 1.4); b.run(10)
        b.flag()
        b.run(6); b.rise(14, -3.5); b.run(6); b.kick(6, 2.6, steep: 3); b.pit(7); b.run(3); b.land(10, 2.6); b.run(12)
        b.flag()
        b.waves(3, 7, 0.9); b.run(6); b.kick(5, 2.2, steep: 3.2); b.pit(5); b.run(4); b.rise(10, 3.5); b.run(8); b.pit(5, -1.5); b.run(12)
        b.flag()
        b.run(8); b.kick(6, 2.2, steep: 2.8); b.pit(6); b.run(3); b.land(8, 2.2); b.run(14); b.rise(16, -6); b.run(4); b.kick(12, 5); b.pit(9, -2); b.run(2); b.land(18, 5); b.run(10)
        return b.track("cold-cache", "Cold Cache", three: 30, two: 42)
    }()

    /// Climbs that lift the front wheel, tabletops, and a long way down.
    static let mergeRidge: DirtTrack = {
        var b = DirtBuilder()
        b.run(14); b.waves(3, 9, 1.2); b.run(6); b.rise(12, 5); b.run(8)
        b.flag()
        b.kick(5, 2.3, steep: 3.4); b.run(10); b.land(8, 2.3); b.run(8); b.rise(11, 6); b.run(9)
        b.flag()
        b.kick(6, 1.6); b.step(-1.0); b.land(22, 7); b.run(8); b.kick(9, 3); b.step(-0.8); b.run(2); b.land(16, 4.4); b.run(12)
        b.flag()
        b.waves(5, 6, 0.75); b.run(8); b.rise(10, 5); b.run(6); b.land(12, 5); b.run(8); b.kick(6, 2.6, steep: 3); b.run(6); b.land(14, 4.2); b.run(8)
        return b.track("merge-ridge", "Merge Ridge", three: 31, two: 44)
    }()

    /// Steps, short run-ups and wide gaps.
    static let forcePush: DirtTrack = {
        var b = DirtBuilder()
        b.run(16); b.kick(6, 1.8); b.step(-1.8); b.run(3); b.step(0.5); b.run(7); b.step(0.6); b.run(10); b.hill(8, 1.8); b.hill(8, 2.0); b.run(8)
        b.flag()
        b.run(6); b.kick(9, 3); b.pit(9); b.run(2); b.land(11, 3); b.run(10); b.rise(9, 5.5); b.run(8)
        b.flag()
        b.run(5); b.kick(5, 1.2); b.pit(5); b.run(9); b.kick(5, 1.2); b.pit(5); b.run(10); b.land(20, 8); b.run(5); b.kick(13, 6); b.step(-2); b.run(4); b.land(22, 7); b.run(12)
        b.flag()
        b.waves(6, 5.6, 0.8); b.run(8); b.step(0.6); b.run(6); b.step(0.6); b.run(9); b.kick(8, 2.6); b.pit(8); b.land(12, 3); b.run(10)
        return b.track("force-push", "Force Push", three: 38, two: 54)
    }()

    /// A little of everything, for longest.
    static let production: DirtTrack = {
        var b = DirtBuilder()
        b.run(16); b.kick(9, 3); b.step(-1); b.run(1); b.kick(6, 1.8); b.land(12, 3.8); b.run(10); b.waves(4, 6.4, 1.0); b.run(8)
        b.flag()
        b.run(8); b.kick(9, 3.2); b.pit(10); b.run(2); b.land(9, 2.4); b.run(9); b.kick(7, 2); b.pit(7); b.run(2); b.land(9, 2); b.run(8)
        b.flag()
        b.rise(9, 6); b.run(7); b.rise(8, 5.5); b.run(8); b.kick(6, 1.5); b.step(-1.5); b.land(30, 12); b.run(6); b.kick(14, 6); b.pit(9, -2); b.run(2); b.land(22, 7); b.run(14)
        b.flag()
        b.step(0.6); b.run(5); b.step(0.6); b.run(5); b.step(0.6); b.run(9); b.pit(4, -1); b.run(12); b.hill(9, 2); b.hill(9, 2.2); b.run(8)
        b.flag()
        b.run(6); b.kick(8, 2.8); b.pit(7); b.kick(8, 2.4); b.pit(8, -1); b.run(3); b.land(12, 3.5); b.run(8); b.rise(14, -5); b.run(4); b.kick(13, 6); b.step(-1.5); b.run(3); b.land(20, 6); b.run(10)
        return b.track("production", "Production", three: 51, two: 72)
    }()

    static let infiniteName = "Infinite Loop"
}

/// The track without an end, laid ahead of the bike out of the pieces the others are made
/// of. The same seed is the same track.
struct DirtEndless: Equatable {
    private var dice: SplitMix64
    private(set) var builder = DirtBuilder()
    private var last = -1

    init(seed: UInt64) {
        dice = SplitMix64(seed: seed)
        builder.run(14); builder.hill(14, 1)
        grow(to: 160)
    }

    var track: DirtTrack { DirtTrack(id: "endless", name: DirtTrack.infiniteName, ground: builder.ground, flags: builder.flags, finish: nil) }

    private mutating func among(_ r: ClosedRange<Double>) -> Double { r.lowerBound + (r.upperBound - r.lowerBound) * dice.unit() }

    mutating func grow(to end: Double) {
        while builder.x < end {
            // Everything it has is out after a kilometre.
            let hard = min(1, builder.x / 1000)
            var n = last
            while n == last { n = Int(dice.unit() * (3 + hard * 5.99)) }
            last = n
            switch n {
            case 0: let up = among(0.8...1.6); for _ in 0..<(2 + Int(dice.unit() * 3)) { builder.hill(9, up * (0.7 + 0.4 * hard)) }
            case 1: let up = 1.4 + hard + among(0...0.6); builder.kick(4 + up * 2.4, up); builder.run(3); builder.land(10, up)
            case 2: let up = among(-1...1) > 0 ? 4.0 : -4.0; builder.rise(12, up)
            case 3: let up = among(0.6...0.9); for _ in 0..<(3 + Int(hard * 3)) { builder.hill(6, up) }
            case 4: let up = 1.6 + hard; builder.kick(8, up); builder.pit(4 + hard * 3); builder.run(2); builder.land(9, up)
            case 5: let up = among(3.8...4.8); builder.rise(14, -3); builder.run(6); builder.kick(12, up); builder.step(-1.2); builder.run(3); builder.land(20, up)
            case 6: builder.step(0.55); builder.run(7); builder.step(0.55)
            case 7: builder.pit(3.5 + hard, -1); builder.run(4)
            default: let up = among(5...6); builder.rise(16, -4); builder.run(4); builder.kick(13, up); builder.pit(8, -2); builder.run(2); builder.land(20, up - 1)
            }
            builder.run(among(12...18) - 4 * hard)
        }
    }
}

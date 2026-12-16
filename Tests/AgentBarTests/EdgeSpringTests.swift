import CoreGraphics
import Testing
@testable import AgentBar

struct EdgeSpringTests {
    private func run(_ spring: inout EdgeSpring, dt: CGFloat = 1.0 / 60, for time: CGFloat = 2) -> [CGFloat] {
        var out: [CGFloat] = []
        for _ in 0..<Int(time / dt) { spring.step(dt); out.append(spring.value) }
        return out
    }

    @Test func settlesExactlyAndThenRests() {
        for gait in [EdgeSpring.Gait.opening, .sliding, .closing] {
            var s = EdgeSpring(42)
            s.aim(at: 302, gait: gait)
            #expect(s.moving)
            _ = run(&s)
            #expect(s.value == 302 && s.velocity == 0 && !s.moving)
        }
    }

    @Test func openingPassesByAHairAndClosingNever() {
        var open = EdgeSpring(0)
        open.aim(at: 250, gait: .opening)
        let peak = run(&open).max() ?? 0
        #expect(peak > 250 && peak < 252.5)
        for gait in [EdgeSpring.Gait.closing, .sliding] {
            var s = EdgeSpring(250)
            s.aim(at: 0, gait: gait)
            let values = run(&s)
            #expect(values.allSatisfy { $0 >= 0 })
            #expect(zip(values, values.dropFirst()).allSatisfy { $0 >= $1 })
        }
    }

    /// Closing again while still flying open, or shut, must not cross the mark.
    @Test func closingStopsAtTheMarkWhateverSpeedItInherits() {
        var s = EdgeSpring(300)
        s.aim(at: 0, gait: .opening)
        for _ in 0..<6 { s.step(1.0 / 60) }
        #expect(s.velocity < -500)
        s.aim(at: s.value - 5, gait: .closing)
        let mark = s.target
        #expect(run(&s).allSatisfy { $0 >= mark })
    }

    @Test func leavingIsFasterThanArriving() {
        func time(_ gait: EdgeSpring.Gait) -> Int {
            var s = EdgeSpring(0)
            s.aim(at: 232, gait: gait)
            var n = 0
            while abs(s.value - 232) > 2.4, n < 600 { s.step(1.0 / 120); n += 1 }
            return n
        }
        #expect(time(.closing) < time(.opening))
        #expect(time(.closing) <= 36)   // 0.3 s
        #expect(time(.opening) <= 48)   // 0.4 s
    }

    @Test func aDroppedFrameLandsOnTheSameCurve() {
        for gait in [EdgeSpring.Gait.opening, .closing] {
            var a = EdgeSpring(0), b = EdgeSpring(0)
            a.aim(at: 200, gait: gait)
            b.aim(at: 200, gait: gait)
            for _ in 0..<6 { a.step(1.0 / 60) }
            b.step(0.1)
            #expect(abs(a.value - b.value) < 0.001)
        }
    }

    @Test func anInterruptionKeepsValueAndSpeed() {
        var motion = EdgeMotion(EdgeLayout(size: CGSize(width: 574, height: 800), rings: 3).nubPose)
        let layout = EdgeLayout(size: CGSize(width: 574, height: 800), rings: 3)
        motion.aim(at: layout.railPose, gait: .opening)
        for _ in 0..<8 { motion.step(1.0 / 60) }
        let before = motion.pose
        motion.aim(at: layout.nubPose, gait: .closing)
        #expect(motion.pose.top == before.top && motion.pose.width == before.width)
        // Still travelling outwards for a moment: it turns, it does not bounce.
        motion.step(1.0 / 240)
        #expect(motion.pose.top > before.top)
        for _ in 0..<120 { motion.step(1.0 / 60) }
        #expect(motion.pose == layout.nubPose && !motion.moving)
    }
}

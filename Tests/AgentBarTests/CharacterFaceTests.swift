import Foundation
import Testing
@testable import AgentBar

/// The character's face: each expression's shape, the springs that morph between them,
/// and the motion that only ticks while something is still moving.
@Suite struct CharacterFaceTests {
    typealias T = CharacterState.Timing
    static let all: [CharacterExpression] = [.idle, .curious, .happy, .round, .alertWiden, .alertBang, .oops]

    private func pose(_ e: CharacterExpression, lid: CharacterState.Lid = .open) -> CharacterState.Pose {
        var p = CharacterState.Pose()
        p.expression = e
        p.lid = lid
        return p
    }

    @Test func everyExpressionHasItsShape() {
        let idle = CharacterFace.target(pose(.idle))
        #expect(idle == CharacterFace.idle)
        #expect(idle.left.width == 12 && idle.left.height == 20 && idle.left.radius == 6)

        let curious = CharacterFace.target(pose(.curious))
        #expect(curious.left.width > idle.left.width * 1.1 && curious.right.height > idle.right.height * 1.1)
        #expect(curious.left.height > curious.right.height)          // one eye taller
        #expect(abs(curious.left.tilt) == 5)

        let happy = CharacterFace.target(pose(.happy))
        #expect(happy.left.bottomCurve > 0.5 && happy.right.bottomCurve > 0.5)

        let round = CharacterFace.target(pose(.round))
        #expect(round.left.width == round.left.height && round.left.dy > 0)   // round, looking up

        let bang = CharacterFace.target(pose(.alertBang))
        // The bar and the dot share the centre line; the dot sits under the bar.
        let barX = CharacterArt.eyeHomes[0].x + bang.left.dx
        let dotX = CharacterArt.eyeHomes[1].x + bang.right.dx
        #expect(barX == dotX)
        let barBottom = 46 - bang.left.dy + bang.left.height / 2
        let dotTop = 46 - bang.right.dy - bang.right.height / 2
        #expect(dotTop > barBottom)
        #expect(bang.left.height > bang.left.width && bang.right.width == bang.right.height)

        let widen = CharacterFace.target(pose(.alertWiden))
        #expect(widen.left.width > idle.left.width && widen.left.height > idle.left.height)

        let oops = CharacterFace.target(pose(.oops))
        #expect(oops.left.height < 6 && oops.left.tilt == -oops.right.tilt)

        #expect(CharacterFace.target(pose(.idle, lid: .sleepy)).left.topLid == 0.5)
        #expect(CharacterFace.target(pose(.idle, lid: .asleep)).left.topLid > 0.85)

        var breath = pose(.idle, lid: .asleep)
        breath.breath = 1
        breath.squash = 1
        let body = CharacterFace.target(breath)
        #expect(body.length == 1 && body.squash < 0.9)
    }

    @Test func springsSettleFromAnyFaceToAny() {
        for from in Self.all {
            for to in Self.all {
                var s = CharacterSprings(CharacterFace.target(pose(from)))
                s.target = CharacterFace.target(pose(to))
                var steps = 0
                while !s.settled, steps < 200 {
                    s.step(1.0 / 30)
                    steps += 1
                    // Mid-morph, nothing undrawable: every value finite, every size positive.
                    for v in s.value.values { #expect(v.isFinite) }
                    let drawn = s.value.sanitized
                    for e in [drawn.left, drawn.right] {
                        #expect(e.width > 0 && e.height > 0 && e.radius >= 0)
                        #expect(e.topLid >= 0 && e.topLid <= 1 && e.bottomCurve >= 0 && e.bottomCurve <= 1)
                    }
                }
                #expect(s.settled, "\(from) → \(to) did not settle")
                #expect(steps <= 60, "\(from) → \(to) took \(steps) steps")
                #expect(s.value == CharacterFace.target(pose(to)))
            }
        }
    }

    @Test func theSpringsOvershootAHair() {
        var s = CharacterSprings()
        s.target = CharacterFace.target(pose(.round))
        var peak = 0.0
        for _ in 0..<60 { s.step(1.0 / 60); peak = max(peak, s.value.left.dy) }
        #expect(peak > 6 && peak < 7.5)
    }

    @Test func theTimerStopsWhenEverythingSettles() {
        var m = CharacterMotion(state: CharacterState(now: 0, seed: 3), now: 0)
        _ = m.frame(at: 0)
        // At rest: the next wake is an event, seconds away.
        #expect(m.nextWake(after: 0)! > 1)
        // The pointer arrives: curious, and frames while the face morphs.
        m.state.pointer((0.5, 0), now: 1)
        _ = m.frame(at: 1)
        #expect(abs(m.nextWake(after: 1)! - (1 + T.frameStep)) < 1e-9)
        var now = 1.0
        var frames = 0
        while let next = m.nextWake(after: now), next - now < 0.05, frames < 200 {
            now = next
            _ = m.frame(at: now)
            frames += 1
        }
        // Curious for 0.4 s, then back, then settled: well under 2 s of frames.
        #expect(frames < 60)
        #expect(m.settled)
        #expect(m.nextWake(after: now)! - now > 0.5)
    }

    @Test func reduceMotionCutsFromFaceToFace() {
        var m = CharacterMotion(state: CharacterState(now: 0, reduceMotion: true, seed: 4), now: 0)
        _ = m.frame(at: 0)
        m.state.pointer((1, 0), now: 1)
        let f = m.frame(at: 1.001)!
        #expect(f.face == CharacterFace.target(pose(.curious)))
        #expect(m.settled)
        // No springs ever ask for a frame.
        #expect(m.nextWake(after: 1.001)! - 1.001 > 0.1)
    }

    @Test func oopsSquintsThenHandsOver() {
        var c = CharacterState(now: 0, seed: 5)
        c.activity(.failed, now: 2)
        #expect(c.pose(at: 2.1)?.expression == .oops)
        c.advance(to: 2 + T.oopsFor)
        #expect(c.pose(at: 2 + T.oopsFor) == nil)
    }

    @Test func asleepAfterHalfAnHourAndBreathes() {
        var c = CharacterState(now: 0, seed: 6)
        var sawBreath = false
        var now = 0.0
        while now < T.asleepAfter + 60 {
            c.advance(to: now)
            if now > T.asleepAfter + 1, let p = c.pose(at: now) {
                #expect(p.lid == .asleep)
                #expect(p.openness == 1)                       // no blinking, asleep
                if p.breath > 0 { sawBreath = true }
            }
            guard let next = c.nextWake(after: now) else { break }
            now = max(next, now + 0.001)
        }
        #expect(sawBreath)
    }

    @Test func curiousOnArrivalThenTracking() {
        var c = CharacterState(now: 0, seed: 8)
        c.pointer((1, 0), now: 1)
        #expect(c.pose(at: 1.1)?.expression == .curious)
        c.advance(to: 1 + T.curiousFor + 0.01)
        let p = c.pose(at: 1 + T.curiousFor + 0.01)!
        #expect(p.expression == .idle && p.dx > 0)
    }

    /// The caches hold while several threads draw at once: unlocked, a dictionary that grew
    /// under a reader brought the whole run down somewhere else.
    @Test func severalThreadsMayDrawAtOnce() {
        DispatchQueue.concurrentPerform(iterations: 1200) { i in
            let frame = CharacterFrame(openness: Double(i % 300) / 300)
            #expect(CharacterArt.menuBarImage(frame, color: false, ink: .white).isTemplate)
            #expect(CharacterArt.islandEyes(frame, ink: .white).size.width > 0)
        }
    }

    @Test func theColourIsWhiteUntilPickedAndRoundTrips() {
        let name = "character-colour-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        #expect(CharacterColor.read(d) == .white)
        for c in CharacterColor.allCases {
            d.set(c.rawValue, forKey: CharacterColor.key)
            #expect(CharacterColor.read(d) == c)
        }
        d.set("magenta", forKey: CharacterColor.key)
        #expect(CharacterColor.read(d) == .white)
        // Each colour is its own picture; White in the menu bar stays a template.
        #expect(CharacterArt.menuBarImage(CharacterFrame(), color: false, ink: .white).isTemplate)
        #expect(!CharacterArt.menuBarImage(CharacterFrame(), color: false, ink: .lime).isTemplate)
        #expect(CharacterArt.islandEyes(CharacterFrame(), ink: .white) !== CharacterArt.islandEyes(CharacterFrame(), ink: .lime))
    }
}

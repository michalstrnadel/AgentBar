import Foundation
import Testing
@testable import AgentBar

/// The character's behaviour, on a clock held in the test: blinks, glances, the
/// pointer, sleep, and handing the mark to an agent and taking it back.
@Suite struct CharacterTests {
    typealias T = CharacterState.Timing

    /// Steps the character through time the way the driver does: to each wake it asks for.
    private func run(_ c: inout CharacterState, from start: Double, to end: Double,
                     each: (Double, CharacterState.Pose?) -> Void = { _, _ in }) {
        var now = start
        while now < end {
            c.advance(to: now)
            each(now, c.pose(at: now))
            guard let next = c.nextWake(after: now) else { break }
            now = max(next, now + 0.001)
        }
    }

    /// Start times of each blink: the moments the eyes begin to close.
    private func blinkStarts(seed: UInt64, seconds: Double, reduceMotion: Bool = false) -> [Double] {
        var c = CharacterState(now: 0, reduceMotion: reduceMotion, seed: seed)
        var starts: [Double] = []
        var wasOpen = true
        var now = 0.0
        // A fine fixed step, so no blink can fall between samples.
        while now < seconds {
            c.advance(to: now)
            let open = (c.pose(at: now)?.openness ?? 1) >= 0.999
            if wasOpen, !open { starts.append(now) }
            wasOpen = open
            now += 0.01
        }
        return starts
    }

    @Test func blinkShapeHitsItsMarks() {
        #expect(CharacterState.blinkOpenness(elapsed: 0, reduceMotion: false) == 1)
        #expect(abs(CharacterState.blinkOpenness(elapsed: T.blinkClose, reduceMotion: false) - T.blinkShut) < 1e-9)
        #expect(CharacterState.blinkOpenness(elapsed: T.blinkClose + 0.02, reduceMotion: false) == T.blinkShut)
        #expect(CharacterState.blinkOpenness(elapsed: T.blinkLength, reduceMotion: false) == 1)
        // Ease-in: less than halfway shut at half the closing time.
        #expect(CharacterState.blinkOpenness(elapsed: T.blinkClose / 2, reduceMotion: false) > 0.55)
        // Reduce Motion: shut for the whole blink, no in-between.
        #expect(CharacterState.blinkOpenness(elapsed: 0.01, reduceMotion: true) == T.blinkShut)
        #expect(CharacterState.blinkOpenness(elapsed: T.blinkLength - 0.01, reduceMotion: true) == T.blinkShut)
    }

    @Test func singleBlinksAreSpacedWithinTheInterval() {
        var c = CharacterState(now: 0, seed: 42)
        var gaps: [Double] = []
        var last: Double?
        var previousBlinks = 0, previousDoubles = 0
        var now = 0.0
        while now < 600 {
            c.advance(to: now)
            if c.blinks > previousBlinks {
                // Only gaps between scheduled blinks: the second of a double is not one.
                let isSecond = c.doubles == previousDoubles && last != nil && now - last! < 1
                if let last, !isSecond { gaps.append(now - last) }
                if !isSecond { last = now }
                previousBlinks = c.blinks
                previousDoubles = c.doubles
            }
            now += 0.01
        }
        #expect(gaps.count > 50)
        for g in gaps { #expect(g >= T.blinkEvery.lowerBound - 0.02 && g <= T.blinkEvery.upperBound + 0.02) }
    }

    @Test func aboutOneBlinkInFiveIsDouble() {
        // The pointer kept near, so it never falls asleep (asleep, it does not blink).
        var c = CharacterState(now: 0, seed: 7)
        c.pointer((0, 0), now: 0)
        run(&c, from: 0, to: 6000)
        let ratio = Double(c.doubles) / Double(c.blinks - c.doubles)
        #expect(c.blinks - c.doubles > 400)
        #expect(ratio > 0.15 && ratio < 0.25)
        // Deterministic for a seed.
        var d = CharacterState(now: 0, seed: 7)
        d.pointer((0, 0), now: 0)
        run(&d, from: 0, to: 6000)
        #expect(d.blinks == c.blinks && d.doubles == c.doubles)
    }

    @Test func secondBlinkOfADoubleFollowsTheFirst() {
        // Find a double, then check its second blink starts after the gap.
        for seed in UInt64(1)...40 {
            let starts = blinkStarts(seed: seed, seconds: 120)
            for (a, b) in zip(starts, starts.dropFirst()) where b - a < 1 {
                #expect(abs(b - a - (T.blinkLength + T.doubleBlinkGap)) < 0.03)
                return
            }
        }
        Issue.record("no double blink in 40 seeds")
    }

    @Test func atRestItWakesOnlyForEvents() {
        var c = CharacterState(now: 0, seed: 3)
        c.advance(to: 0)
        let next = c.nextWake(after: 0)!
        // Nothing moving at launch: the next wake is a scheduled event, not a frame.
        #expect(next > 1)
    }

    @Test func glancesStayWithinReach() {
        var c = CharacterState(now: 0, seed: 11)
        var maxDx = 0.0
        var sawGlance = false
        run(&c, from: 0, to: 300) { _, pose in
            guard let pose else { return }
            maxDx = max(maxDx, abs(pose.dx))
            if abs(pose.dx) > 1 { sawGlance = true }
            #expect(pose.dy == 0)
        }
        #expect(sawGlance)
        #expect(maxDx <= T.glanceReach.upperBound + 1e-6)
    }

    @Test func reduceMotionNeverMovesTheEyes() {
        var c = CharacterState(now: 0, reduceMotion: true, seed: 5)
        c.pointer((1, -1), now: 1)
        var frames = 0
        run(&c, from: 1, to: 400) { _, pose in
            frames += 1
            #expect(pose?.dx == 0 && pose?.dy == 0 && pose?.slide == 0)
            if let o = pose?.openness { #expect(o == 1 || o == T.blinkShut) }
        }
        // Instant swaps: a couple of wakes per blink, never a run of frames.
        #expect(Double(frames) < 400 / T.blinkEvery.lowerBound * 4 + 10)
        // Handover is instant too.
        c.activity(.working, now: 401)
        #expect(c.pose(at: 401) == nil)
        c.activity(.idle, now: 402)
        #expect(c.pose(at: 402) == nil)
        c.advance(to: 402 + T.settle)
        #expect(c.pose(at: 402 + T.settle)?.slide == 0)
    }

    @Test func pointerNearPullsTheEyesAndLeavingLetsThemGo() {
        var c = CharacterState(now: 0, seed: 9)
        c.pointer((1, 0), now: 1)
        c.advance(to: 1 + T.gazeMove)
        let p = c.pose(at: 1 + T.gazeMove)!
        #expect(abs(p.dx - T.lookReachX) < 1e-6)
        c.pointer(nil, now: 2)
        c.advance(to: 2 + T.gazeReturn)
        #expect(abs(c.pose(at: 2 + T.gazeReturn)!.dx) < 1e-6)
    }

    @Test func sleepyAfterTenQuietMinutesAndWakesOnThePointer() {
        var c = CharacterState(now: 0, seed: 13)
        run(&c, from: 0, to: T.sleepyAfter - 1)
        #expect(c.pose(at: T.sleepyAfter - 1)?.lid == .open)
        run(&c, from: T.sleepyAfter - 1, to: T.sleepyAfter + 1)
        #expect(c.pose(at: T.sleepyAfter + 1)?.lid == .sleepy)
        // No glances while sleepy, and blinks slow down.
        let before = c.blinks
        var moved = false
        run(&c, from: T.sleepyAfter + 1, to: T.sleepyAfter + 300) { _, pose in
            if let pose, pose.dx != 0 { moved = true }
        }
        #expect(!moved)
        let sleepyBlinks = c.blinks - before
        #expect(sleepyBlinks <= Int(300 / T.sleepyBlinkEvery.lowerBound) + 1)
        // The pointer arrives: a double blink, then eyes open.
        let t = T.sleepyAfter + 301
        let doubles = c.doubles
        c.pointer((0, 0), now: t)
        #expect(c.doubles == doubles + 1)
        #expect(c.pose(at: t + 0.05)!.openness < 1)
        #expect(c.pose(at: t + 0.05)?.lid == .open)
    }

    @Test func agentActivityKeepsItAwake() {
        var c = CharacterState(now: 0, seed: 17)
        c.activity(.working, now: 500)
        c.activity(.idle, now: 900)
        run(&c, from: 900, to: 900 + T.sleepyAfter - 5)
        #expect(c.pose(at: 900 + T.sleepyAfter - 5)?.lid == .open)
    }

    @Test func handoverLooksUpSlidesOutAndComesBackAfterTheSettle() {
        var c = CharacterState(now: 0, seed: 21)
        c.activity(.working, now: 10)
        // First the eyes look up and go round, still in place.
        let mid = c.pose(at: 10 + T.leavePrelude / 2)!
        #expect(mid.expression == .round && mid.slide == 0)
        // Then up and out over the leave slide.
        let sliding = 10 + T.leavePrelude + T.leaveSlide / 2
        c.advance(to: sliding)
        let s = c.pose(at: sliding)!.slide
        #expect(s > 0 && s < 1)
        c.advance(to: 10 + T.leavePrelude + T.leaveSlide + 0.01)
        #expect(c.pose(at: 10 + T.leavePrelude + T.leaveSlide + 0.01) == nil)
        #expect(c.nextWake(after: 11) == nil)
        // The agent finishes: nothing for the settle, then down with a hair of overshoot.
        c.activity(.idle, now: 20)
        c.advance(to: 21)
        #expect(c.pose(at: 21) == nil)
        #expect(c.nextWake(after: 21) == 20 + T.settle)
        var overshoot = false
        var t = 20 + T.settle
        while t <= 20 + T.settle + T.arriveSlide + 0.05 {
            c.advance(to: t)
            if let p = c.pose(at: t), p.slide < -0.001 { overshoot = true }
            t += 1.0 / 60
        }
        #expect(overshoot)
        #expect(c.phase == .present)
        #expect(c.pose(at: t)?.slide == 0)
        // The work went well: it lands happy, squashed for a beat, then back to idle
        // with a double blink.
        #expect(c.pose(at: t)?.expression == .happy)
        let landed = 20 + T.settle + T.arriveSlide
        #expect(c.pose(at: landed + 0.05)?.squash == 1)
        let doubles = c.doubles
        c.advance(to: landed + T.happyFor + 0.01)
        #expect(c.pose(at: landed + T.happyFor + 0.01)?.expression == .idle)
        #expect(c.doubles == doubles + 1)
    }

    @Test func aFailedTurnEarnsNoHappyLanding() {
        var c = CharacterState(now: 0, seed: 22)
        c.activity(.working, now: 1)
        c.advance(to: 2)
        c.activity(.failed, now: 3)
        c.activity(.idle, now: 4)
        let landed = 4 + T.settle + T.arriveSlide
        c.advance(to: landed + 0.01)
        #expect(c.pose(at: landed + 0.01)?.expression == .idle)
    }

    @Test func aWaitingRequestIsAnnouncedThenHandedOver() {
        var c = CharacterState(now: 0, seed: 23)
        c.activity(.waiting, now: 5)
        // Widen, then "!", then the agent's own mark — within the alert's length.
        #expect(c.pose(at: 5.1)?.expression == .alertWiden)
        c.advance(to: 5 + T.alertWiden + 0.05)
        #expect(c.pose(at: 5 + T.alertWiden + 0.05)?.expression == .alertBang)
        c.advance(to: 5 + T.alertFor)
        #expect(c.pose(at: 5 + T.alertFor) == nil)
        #expect(T.alertWiden <= 0.25)
        // Waiting, then working: still not the character's.
        c.activity(.working, now: 6)
        #expect(c.pose(at: 6) == nil)
        // Launching into a working session starts hidden.
        let d = CharacterState(now: 0, activity: .working, seed: 1)
        #expect(d.pose(at: 0) == nil)
    }

    @Test func idleAgainMidSlideComesStraightBack() {
        var c = CharacterState(now: 0, seed: 29)
        c.activity(.working, now: 10)
        c.advance(to: 10 + T.blinkLength + 0.1)
        c.activity(.idle, now: 10 + T.blinkLength + 0.1)
        #expect(c.phase == .entering)
        c.advance(to: 12)
        #expect(c.phase == .present)
    }

    @Test func aLongSleepCatchesUp() {
        var c = CharacterState(now: 0, seed: 31)
        c.activity(.working, now: 1)
        c.activity(.idle, now: 2)
        // The display slept through the settle and the slide: one advance lands present.
        c.advance(to: 3600)
        #expect(c.phase == .present)
        #expect(c.pose(at: 3600)?.slide == 0)
    }

    @Test func easeHitsItsEnds() {
        let e = CharacterState.Curve.gaze
        #expect(e(0) == 0 && e(1) == 1)
        #expect(e(0.5) > 0.5)
        #expect(CharacterState.Curve.arrive(0.7) > 1) // the overshoot
    }

    @Test func snappingDropsFramesNobodyCouldSee() {
        func frame(dx: Double = 0, openness: Double = 1) -> CharacterFrame {
            var f = CharacterFrame()
            f.face.left.dx = dx
            f.openness = openness
            return f
        }
        let a = CharacterArt.menuBarFrame(frame(dx: 0.2))
        #expect(a == CharacterArt.menuBarFrame(frame(dx: 0.4)))
        #expect(a != CharacterArt.menuBarFrame(frame(dx: 5)))
        #expect(CharacterArt.islandFrame(frame(openness: 0.97)) != CharacterArt.islandFrame(frame(openness: 0.5)))
        #expect(CharacterArt.islandFrame(frame()).openness == 1)
        #expect(CharacterArt.islandFrame(frame()) == CharacterFrame())
    }

    @Test func driverLookIsClampedAndOnlyNear() {
        let anchors = [NSPoint(x: 100, y: 100)]
        #expect(CharacterDriver.look(pointer: NSPoint(x: 400, y: 100), anchors: anchors).direction == nil)
        let near = CharacterDriver.look(pointer: NSPoint(x: 200, y: 100), anchors: anchors)
        #expect(near.direction?.x == 1 && near.direction?.y == 0 && near.near)
        #expect(CharacterDriver.look(pointer: NSPoint(x: 100, y: 100), anchors: []).direction == nil)
    }
}

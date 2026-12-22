import Foundation
import Testing
@testable import AgentBar

/// The character's reactions to what AgentBar does: which face each cue makes, what
/// wins when several want the face, and how often a moment may play.
@Suite struct CharacterCuesTests {
    typealias T = CharacterState.Timing
    typealias M = CharacterMoments.Timing

    /// A character on screen, awake, the pointer away, past its own first blink plans.
    private func fresh(seed: UInt64 = 1, reduceMotion: Bool = false) -> CharacterState {
        CharacterState(now: 0, reduceMotion: reduceMotion, seed: seed)
    }

    @Test func eachMomentMakesItsFace() {
        var c = fresh()
        do { let r = c.cue(.hello, now: 1); #expect(r) }
        #expect(c.pose(at: 1.1)?.expression == .shut)
        c.advance(to: 1 + M.helloLeft + 0.1)
        #expect(c.pose(at: 1 + M.helloLeft + 0.1)!.dx < 0)
        c.advance(to: 1 + M.helloRight + 0.1)
        #expect(c.pose(at: 1 + M.helloRight + 0.1)!.dx > 0)
        c.advance(to: 1 + M.helloWink + 0.1)
        #expect(c.pose(at: 1 + M.helloWink + 0.1)?.expression == .wink)
        c.advance(to: 1 + M.helloFor + 0.01)
        #expect(c.pose(at: 1 + M.helloFor + 0.01)?.expression == .idle)

        var r = fresh()
        r.cue(.rewound, now: 1)
        #expect(r.pose(at: 1.1)!.dx < 0)
        let slow = 1 + M.rewoundBlink + T.blinkLength * M.slowBlink / 2
        r.advance(to: slow)
        #expect(r.pose(at: slow)!.openness < 0.5)

        var s = fresh()
        s.cue(.suspicious, now: 1)
        let sp = s.pose(at: 1.2)!
        #expect(sp.expression == .suspicious && sp.dx > 0)
        let face = CharacterFace.shapes(.suspicious)
        #expect(face.left.topLid == 0.5 && face.left.tilt == -6 && face.right.tilt == 6)

        var n = fresh()
        n.cue(.nod, now: 1)
        #expect(n.pose(at: 1.05)!.dy == -M.nodDip)
        n.advance(to: 1 + M.nodDown + 0.05)
        #expect(n.pose(at: 1 + M.nodDown + 0.05)!.dy == 0)

        var p = fresh()
        p.cue(.perk, now: 1)
        #expect(p.pose(at: 1.1)?.expression == .perk)
        let perk = CharacterFace.shapes(.perk)
        #expect(abs(perk.left.height / CharacterFace.idle.left.height - 1.1) < 1e-9)

        var st = fresh()
        st.cue(.stretch, now: 1)
        #expect(st.pose(at: 1.1)!.squash == 1)
        st.advance(to: 1.5)
        #expect(st.pose(at: 1.5)!.squash == -1)
        #expect(CharacterFace.target(st.pose(at: 1.5)!).squash > 1)

        var pr = fresh()
        pr.cue(.proud, now: 1)
        #expect(pr.pose(at: 1.2)?.expression == .happy)
        pr.advance(to: 1 + M.proudBack + 0.01)
        #expect(pr.pose(at: 1 + M.proudBack + 0.01)?.expression == .idle)
    }

    @Test func eachHeldStateMakesItsFace() {
        var c = fresh()
        c.caffeinated(true, now: 1)
        #expect(c.pose(at: 1.05)!.openness < 1)          // the double blink
        c.advance(to: 3)
        #expect(c.pose(at: 3)?.expression == .caffeinated)
        // Caffeinated, it never gets sleepy.
        c.advance(to: 1 + T.asleepAfter + 5)
        #expect(c.pose(at: 1 + T.asleepAfter + 5)?.lid == .open)
        c.caffeinated(false, now: 1 + T.asleepAfter + 6)
        #expect(c.pose(at: 1 + T.asleepAfter + 6.5)?.expression == .idle)

        var p = fresh()
        p.paused(true, now: 1)
        #expect(p.pose(at: 1.1)?.expression == .onHold)
        p.paused(false, now: 5)
        let resumed = p.pose(at: 5 + M.resumeBlink + 0.1)!
        #expect(resumed.expression == .idle && resumed.openness < 1)

        var t = fresh()
        t.tired(true, now: 1)
        #expect(t.pose(at: 1.1)?.lid == .heavy)
        #expect(CharacterFace.target(t.pose(at: 1.1)!).left.topLid == 0.25)

        var n = fresh()
        n.night(true, now: 0)
        n.advance(to: T.nightSleepyAfter + 1)
        #expect(n.pose(at: T.nightSleepyAfter + 1)?.lid == .sleepy)
        var d = fresh()
        d.advance(to: T.nightSleepyAfter + 1)
        #expect(d.pose(at: T.nightSleepyAfter + 1)?.lid == .open)

        var g = fresh()
        g.dragging(true, now: 1)
        #expect(g.pose(at: 1.1)?.expression == .wide)
        g.dragging(false, now: 2)
        #expect(g.pose(at: 2.1)?.expression == .idle)

        var m = fresh()
        m.menuOpen(true, now: 1)
        #expect(m.pose(at: 1.1)!.dy == -T.menuLook)
        m.menuOpen(false, now: 2)
        #expect(m.pose(at: 2.1)!.dy == 0)
    }

    @Test func priorityHandoverThenPausedThenMomentsThenHeld() {
        // Working beats paused: the character leaves the mark to the agent.
        var w = fresh()
        w.paused(true, now: 1)
        w.activity(.working, now: 2)
        w.advance(to: 3)
        #expect(w.pose(at: 3) == nil)

        // Paused beats a moment: refused, not kept.
        var p = fresh()
        p.paused(true, now: 1)
        do { let r = p.cue(.rewound, now: 2); #expect(!r) }
        #expect(p.moments.pending == nil)
        #expect(p.pose(at: 2.1)?.expression == .onHold)

        // A moment plays over a held face, and the held face is back after it.
        var h = fresh()
        h.caffeinated(true, now: 1)
        do { let r = h.cue(.suspicious, now: 100); #expect(r) }
        #expect(h.pose(at: 100.1)?.expression == .suspicious)
        h.advance(to: 100 + M.suspiciousFor + 0.01)
        #expect(h.pose(at: 100 + M.suspiciousFor + 0.01)?.expression == .caffeinated)

        // Caffeinated over tired: wide awake, no heavy lids.
        var ct = fresh()
        ct.tired(true, now: 1)
        ct.caffeinated(true, now: 1)
        ct.advance(to: 3)
        #expect(ct.pose(at: 3)?.lid == .open && ct.pose(at: 3)?.expression == .caffeinated)
    }

    @Test func eachMomentAtMostOnceAMinute() {
        var c = fresh()
        do { let r = c.cue(.perk, now: 1); #expect(r) }
        do { let r = c.cue(.perk, now: 30); #expect(!r) }
        do { let r = c.cue(.perk, now: 1 + M.rateLimit + 0.1); #expect(r) }
        // A different moment is its own count.
        do { let r = c.cue(.nod, now: 70); #expect(r) }
    }

    @Test func momentsQueueOneDeepAndPlayWhenIdleAgain() {
        var c = fresh()
        c.activity(.working, now: 1)
        c.advance(to: 2)
        // A tripwire while the agents work: kept. A rewind on top of it: dropped.
        do { let r = c.cue(.suspicious, now: 3); #expect(r) }
        do { let r = c.cue(.rewound, now: 3.5); #expect(!r) }
        // A live moment is never kept.
        do { let r = c.cue(.nod, now: 4); #expect(!r) }
        #expect(c.pose(at: 4) == nil)
        c.activity(.idle, now: 5)
        let landed = 5 + T.settle + T.arriveSlide
        // The happy landing first (the turn went well), then the squint.
        let after = landed + T.happyFor + 0.05
        c.advance(to: after)
        #expect(c.pose(at: after)?.expression == .suspicious)
        c.advance(to: after + M.suspiciousFor)
        #expect(c.pose(at: after + M.suspiciousFor)?.expression == .idle)
    }

    @Test func noCueOverAWaitingRequest() {
        var c = fresh()
        c.activity(.waiting, now: 1)
        do { let r = c.cue(.proud, now: 1.1); #expect(!r) }
        #expect(c.pose(at: 1.15)?.expression == .alertWiden)
        c.cue(.suspicious, now: 1.2)
        #expect(c.moments.current == nil)
        #expect(c.pose(at: 1.25)?.expression != .suspicious)
        c.advance(to: 1 + T.alertFor)
        #expect(c.pose(at: 1 + T.alertFor) == nil)
        // Held states do not show through either: the mark is the agent's.
        c.caffeinated(true, now: 3)
        #expect(c.pose(at: 3.1) == nil)
    }

    @Test func thePausedHoldSurvivesABlink() {
        var c = fresh(seed: 9)
        c.paused(true, now: 1)
        let before = c.blinks
        var now = 1.0
        while now < 40 {
            c.advance(to: now)
            #expect(c.pose(at: now)?.expression == .onHold)
            now = max(c.nextWake(after: now) ?? now + 1, now + 0.001)
        }
        #expect(c.blinks > before)
        #expect(c.pose(at: now)?.lid == .open)
    }

    @Test func reduceMotionMakesEveryMomentOneBlink() {
        var c = fresh(reduceMotion: true)
        c.cue(.stretch, now: 1)
        let p = c.pose(at: 1.05)!
        #expect(p.expression == .idle && p.openness < 1 && p.squash == 0)
        c.advance(to: 1 + T.blinkLength + 0.01)
        #expect(c.pose(at: 1 + T.blinkLength + 0.01)!.openness == 1)
        var h = fresh(reduceMotion: true)
        h.cue(.hello, now: 1)
        #expect(h.pose(at: 1.1)?.expression == .idle)
    }

    @Test func momentsStopTickingWhenTheyEnd() {
        var m = CharacterMotion(state: fresh(seed: 4), now: 0)
        _ = m.frame(at: 0)
        m.state.cue(.rewound, now: 1)
        var now = 1.0
        var wakes = 0
        // Frames only while something moves: between the look back and the slow blink,
        // and after it, nothing ticks.
        while let next = m.nextWake(after: now), next < 1 + M.rewoundFor + 0.5, wakes < 400 {
            now = next
            _ = m.frame(at: now)
            wakes += 1
        }
        #expect(wakes < 60)
        #expect(m.settled)
        #expect(m.nextWake(after: now)! - now > 0.5)
    }

    // MARK: - The cue layer's own rules

    @Test func eventsMapToMoments() {
        #expect(CharacterCues.moments(forEventKinds: ["trip"]) == [.suspicious])
        #expect(CharacterCues.moments(forEventKinds: ["rewind", "stop"]) == [.rewound])
        #expect(CharacterCues.moments(forEventKinds: ["resume", "tamper"]).isEmpty)
    }

    @Test func usageNearALimitAndItsReset() {
        let a = CharacterCues.usage([("Claude|5h", 92), ("Codex|weekly", 40)], wasNear: [])
        #expect(a.near == ["Claude|5h"] && !a.reset)
        let b = CharacterCues.usage([("Claude|5h", 3), ("Codex|weekly", 40)], wasNear: a.near)
        #expect(b.near.isEmpty && b.reset)
        let c = CharacterCues.usage([("Claude|5h", 70)], wasNear: a.near)
        #expect(c.near.isEmpty && !c.reset)
    }

    @Test func nightIsElevenToSix() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Prague")!
        func at(_ h: Int, _ m: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: h, minute: m))!
        }
        #expect(CharacterCues.isNight(at(23, 5), calendar: cal))
        #expect(CharacterCues.isNight(at(5, 59), calendar: cal))
        #expect(!CharacterCues.isNight(at(6), calendar: cal))
        #expect(!CharacterCues.isNight(at(22, 59), calendar: cal))
        #expect(CharacterCues.nextNightChange(after: at(14), calendar: cal) == at(23))
        #expect(CharacterCues.nextNightChange(after: at(23, 30), calendar: cal)
                == cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 6))!)
    }

    @Test func aLongDayStretchesOnceAtTheNextIdle() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Prague")!
        let morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 8))!
        var d = CharacterCues.AgentDay()
        do { let r = d.activity(working: true, at: morning, calendar: cal); #expect(!r) }
        do { let r = d.activity(working: false, at: morning.addingTimeInterval(4 * 3600), calendar: cal); #expect(!r) }
        do { let r = d.activity(working: true, at: morning.addingTimeInterval(5 * 3600), calendar: cal); #expect(!r) }
        // Eight hours and a bit: the first idle after it stretches, and only that one.
        do { let r = d.activity(working: false, at: morning.addingTimeInterval(9.1 * 3600), calendar: cal); #expect(r) }
        do { let r = d.activity(working: true, at: morning.addingTimeInterval(10 * 3600), calendar: cal); #expect(!r) }
        do { let r = d.activity(working: false, at: morning.addingTimeInterval(11 * 3600), calendar: cal); #expect(!r) }
        // A new day starts the count again.
        let next = morning.addingTimeInterval(24 * 3600)
        do { let r = d.activity(working: false, at: next, calendar: cal); #expect(!r) }
        #expect(d.worked == 0)
    }
}

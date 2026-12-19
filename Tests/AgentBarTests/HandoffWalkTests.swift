import CoreGraphics
import Foundation
import Testing
@testable import AgentBar

/// The hand-off walk's timing and path: 1.2 s out, over and back, starting and
/// ending on the mark, never on top of the target, and under Reduce Motion no walk.
@Suite struct HandoffWalkTests {
    let down = HandoffWalk(from: CGPoint(x: 30, y: 200), to: CGPoint(x: 30, y: 120), reduceMotion: false)

    @Test func itTakesOnePointTwoSeconds() {
        #expect(abs(down.duration - 1.2) < 1e-9)
        #expect(down.phase(at: 0) == .out)
        #expect(down.phase(at: 0.55) == .hand)
        #expect(down.phase(at: 0.9) == .back)
        #expect(down.phase(at: 1.2) == .done)
        #expect(down.walker(at: 1.2) == nil)
        #expect(down.notes(at: 1.2).isEmpty)
    }

    @Test func itLeavesFromTheMarkAndComesBackToIt() {
        #expect(down.walker(at: 0) == CGPoint(x: 30, y: 200))
        let home = down.walker(at: 1.199)!
        #expect(abs(home.x - 30) <= 1 && abs(home.y - 200) <= 2)
    }

    @Test func itStopsAMarkShortOfTheTarget() {
        #expect(down.stop == CGPoint(x: 30, y: 120 + HandoffWalk.gap))
        #expect(down.walker(at: 0.6) == down.stop)
        let near = HandoffWalk(from: .zero, to: CGPoint(x: 10, y: 0), reduceMotion: false)
        #expect(near.stop == .zero, "a target within a gap is reached without a step")
    }

    /// Down a column of marks it bows out to the right, at most `maxBulge`; a level
    /// walk stays level.
    @Test func aWalkDownTheColumnStepsOffIt() {
        let mid = down.along(0.5)
        #expect(mid.x > 30 && mid.x <= 30 + HandoffWalk.maxBulge)
        let level = HandoffWalk(from: .zero, to: CGPoint(x: 100, y: 0), reduceMotion: false)
        #expect(level.along(0.5).y == 0)
        let far = HandoffWalk(from: .zero, to: CGPoint(x: 0, y: -1000), reduceMotion: false)
        #expect(far.control.x == HandoffWalk.maxBulge)
    }

    @Test func itsPixelsStayOnWholePoints() {
        for i in 0..<120 {
            guard let p = down.walker(at: Double(i) / 100) else { continue }
            #expect(p.x == p.x.rounded() && p.y == p.y.rounded())
        }
    }

    @Test func theNoteIsCarriedHandedAndGone() {
        let carried = down.notes(at: 0.25)
        #expect(carried.count == 1 && carried[0].opacity == 1)
        let w = down.walker(at: 0.25)!
        #expect(carried[0].position == CGPoint(x: w.x + HandoffWalk.hand.dx, y: w.y + HandoffWalk.hand.dy))
        // Handed over: it ends at the target, taken.
        let last = down.notes(at: 0.6999)
        #expect(last.count == 1 && last[0].opacity < 0.01)
        #expect(abs(last[0].position.y - 120) <= 1)
        #expect(down.notes(at: 0.8).isEmpty, "nothing in hand on the way back")
    }

    @Test func framesStepOnlyWhileWalking() {
        #expect(down.frame(at: 0.6, count: 20, fps: 12.5) == 0)
        #expect(down.frame(at: 0.2, count: 20, fps: 12.5) == 2)
        #expect(down.frame(at: 0.3, count: 1, fps: 12.5) == 0)
        #expect(down.lift(at: 0.6) == 0)
        #expect(Set((0..<10).map { down.lift(at: Double($0) / 20) }) == [0, 1])
    }

    @Test func reduceMotionIsACrossfadeAndNoWalk() {
        let still = HandoffWalk(from: down.from, to: down.to, reduceMotion: true)
        #expect(still.walker(at: 0.1) == nil)
        let mid = still.notes(at: 0.1)
        #expect(mid.count == 2)
        #expect(mid[0].position == down.from && abs(mid[0].opacity - 0.5) < 1e-6)
        #expect(mid[1].position == down.to && abs(mid[1].opacity - 0.5) < 1e-6)
        #expect(still.notes(at: 0.3) == [HandoffWalk.Note(position: down.to, opacity: 1)])
        #expect(still.notes(at: still.duration).isEmpty)
        #expect(still.duration <= 1.2)
    }

    @Test func theCurvesAreTheIslands() {
        for c in [HandoffWalk.Curve.refresh, .open, .close] {
            #expect(HandoffWalk.ease(c, 0) == 0)
            #expect(HandoffWalk.ease(c, 1) == 1)
        }
        // The refresh curve is front-loaded; the close curve starts slow.
        #expect(HandoffWalk.ease(.refresh, 0.3) > 0.7)
        #expect(HandoffWalk.ease(.close, 0.2) < 0.2, "under the straight line")
        // The open curve overshoots, and comes back.
        let peak = (1..<100).map { HandoffWalk.ease(.open, Double($0) / 100) }.max()!
        #expect(peak > 1)
    }
}

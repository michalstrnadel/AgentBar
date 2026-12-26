import Foundation
import Testing
@testable import AgentBar

/// The conductor: the character over the open island's rows. Where it looks, what face
/// each situation gets, how tall its band is, and that the face it is handed carries
/// every cue the resting character already reacts to.
@Suite struct ConductorTests {
    typealias G = ConductorGaze
    typealias S = Session.State

    // MARK: - Where it looks

    @Test func aWaitingRowBeatsEverything() {
        let rows: [(id: String, state: S)] = [("a", .thinking), ("b", .permission), ("c", .question)]
        let aim = G.aim(rows: rows, hovered: "a", reaction: "c", darting: "a")
        #expect(aim == G.Aim(row: "b", why: .waiting))
    }

    @Test func theFirstOfSeveralWaitingIsTheOne() {
        let rows: [(id: String, state: S)] = [("q", .question), ("p", .permission)]
        #expect(G.aim(rows: rows, hovered: nil, reaction: nil, darting: nil)?.row == "q")
    }

    @Test func aReactionBeatsThePointerOnlyWhileItPlays() {
        let rows: [(id: String, state: S)] = [("a", .done), ("b", .thinking)]
        #expect(G.aim(rows: rows, hovered: "b", reaction: "a", darting: nil) == G.Aim(row: "a", why: .reaction))
        #expect(G.aim(rows: rows, hovered: "b", reaction: nil, darting: nil) == G.Aim(row: "b", why: .hovered))
    }

    @Test func theHoveredRowBeatsADart() {
        let rows: [(id: String, state: S)] = [("a", .thinking), ("b", .tool), ("c", .thinking)]
        #expect(G.aim(rows: rows, hovered: "c", reaction: nil, darting: "a")?.row == "c")
        #expect(G.aim(rows: rows, hovered: nil, reaction: nil, darting: "a") == G.Aim(row: "a", why: .busy))
    }

    @Test func nothingToLookAtIsIdleLife() {
        let rows: [(id: String, state: S)] = [("a", .done)]
        #expect(G.aim(rows: rows, hovered: nil, reaction: nil, darting: nil) == nil)
        // A row that is not on screen is never looked at.
        #expect(G.aim(rows: rows, hovered: "gone", reaction: "gone", darting: "gone") == nil)
    }

    @Test func dartingNeedsSeveralBusyAndGoesRound() {
        #expect(G.dart(working: ["a", "b"], beat: 0) == nil)
        let three = ["a", "b", "c"]
        #expect((0..<4).map { G.dart(working: three, beat: $0) } == ["a", "b", "c", "a"])
    }

    @Test func directionReachesFurtherForLowerRows() {
        let eyes = CGPoint(x: 230, y: 300)
        let first = G.direction(from: eyes, to: CGPoint(x: 40, y: 260))
        let fourth = G.direction(from: eyes, to: CGPoint(x: 40, y: 140))
        #expect(first.x < -0.9 && fourth.x < -0.9)
        #expect(first.y < 0 && fourth.y < first.y)
        // Clamped to a full reach.
        let far = G.direction(from: eyes, to: CGPoint(x: 2000, y: -2000))
        #expect(far.x == 1 && far.y == -1)
    }

    // MARK: - The band

    @Test func theBandAddsAboutTwentyPointsAndNoMore() {
        #expect(G.extraHeight >= 20 && G.extraHeight <= 24)
        #expect(G.layout(header: true) == (CharacterArt.islandCanvas.height, G.rowsGap))
        #expect(G.layout(header: false) == (0, G.plainInset))
        // The band is the pill's height, so the eyes open out of the pill in place.
        #expect(G.bandHeight == IslandController.pillHeight)
    }

    @Test func theRestingPillHasNoTopInset() {
        // 1.75.0 gave the closed pill the open panel's 10 pt and pushed its content out.
        #expect(G.topInset(expanded: false, header: false) == 0)
        #expect(G.topInset(expanded: false, header: true) == 0)
        #expect(G.topInset(expanded: true, header: false) == G.plainInset)
        #expect(G.topInset(expanded: true, header: true) == G.rowsGap)
    }

    @Test func theBandIsTheNotchIslandsAlone() {
        #expect(G.shows(edge: false, game: false, enabled: true))
        #expect(!G.shows(edge: true, game: false, enabled: true))
        #expect(!G.shows(edge: false, game: true, enabled: true))
        #expect(!G.shows(edge: false, game: false, enabled: false))
    }

    // MARK: - What happened

    @Test func cuesFromRowChanges() {
        let old: [String: S] = ["a": .thinking, "b": .thinking, "c": .idle, "d": .tool, "e": .permission]
        let new: [(id: String, state: S)] = [("a", .done), ("b", .error), ("c", .thinking),
                                             ("d", .permission), ("e", .thinking), ("f", .question)]
        #expect(G.cues(from: old, to: new) == [.finished("a"), .failed("b"), .started("c"),
                                                 .waiting("d"), .waiting("f")])
    }

    @Test func aRowFirstSeenDoneIsNotNews() {
        #expect(G.cues(from: [:], to: [("a", .done)]).isEmpty)
        #expect(G.cues(from: ["a": .done], to: [("a", .done)]).isEmpty)
        // Answered and back to work is not a new start.
        #expect(G.cues(from: ["a": .permission], to: [("a", .thinking)]).isEmpty)
    }

    @Test func eachSituationHasItsFace() {
        let started = G.reaction(for: .started("a"))
        #expect(started.expression(at: 0.1) == .curious && started.row == "a" && !started.nod)
        let finished = G.reaction(for: .finished("a"))
        #expect(finished.expression(at: 0.1) == nil && finished.nod && finished.row == "a")
        let failed = G.reaction(for: .failed("a"))
        #expect(failed.expression(at: 0.1) == .oops && failed.row == "a")
        let waiting = G.reaction(for: .waiting("a"))
        #expect(waiting.expression(at: 0.05) == .alertWiden)
        #expect(waiting.expression(at: 0.4) == .alertBang)
        // The "!" is under a second: the row's amber is the signal.
        #expect(waiting.length < 1)
        #expect(waiting.expression(at: waiting.length + 0.01) == nil)
        let tripped = G.reaction(for: .tripped("a"))
        #expect(tripped.expression(at: 0.1) == .wide)
        #expect(tripped.expression(at: 0.5) == .suspicious)
        #expect(G.reaction(for: .tripped(nil)).row == nil)
    }

    @Test func everyReactionIsShort() {
        for cue in [G.Cue.started("a"), .finished("a"), .failed("a"), .waiting("a"), .tripped("a")] {
            #expect(G.reaction(for: cue).length <= 2)
        }
    }

    @Test func reactionStepsWakeAtEachChange() {
        let r = G.reaction(for: .tripped("a"))
        #expect(r.nextChange(after: 0) == 0.35)
        #expect(abs((r.nextChange(after: 0.4) ?? 0) - 1.55) < 1e-9)
        #expect(r.nextChange(after: 1.6) == nil)
    }

    @Test func oneReactionAtATimeByWeight() {
        let finished = G.reaction(for: .finished("a"))
        let failed = G.reaction(for: .failed("b"))
        let started = G.reaction(for: .started("c"))
        #expect(G.replaces(failed, finished, elapsed: 0.2))
        #expect(!G.replaces(started, finished, elapsed: 0.2))
        // Once it is over anything may follow.
        #expect(G.replaces(started, finished, elapsed: finished.length + 0.1))
        #expect(G.replaces(started, nil, elapsed: 0))
        #expect(G.replaces(G.reaction(for: .tripped(nil)), G.reaction(for: .waiting("a")), elapsed: 0.1))
    }

    // MARK: - The face it is handed

    /// A conductor as the driver makes one: present, summoned.
    private func conductor(reduceMotion: Bool = false, activity: CharacterState.Activity = .idle) -> CharacterState {
        var c = CharacterState(now: 0, activity: activity, reduceMotion: reduceMotion, seed: 7)
        c.summon(now: 0)
        c.advance(to: 1)
        return c
    }

    @Test func summonedWhileAnAgentHasTheMarkItDropsIn() {
        var c = CharacterState(now: 0, activity: .working, seed: 3)
        #expect(!c.visible)
        c.summon(now: 0)
        #expect(c.visible)
        #expect((c.pose(at: 0)?.slide ?? 0) > 0.9)
        c.advance(to: 1)
        #expect(c.pose(at: 1)?.slide == 0)
        #expect(c.phase == .present)
        // Under Reduce Motion it is simply there.
        var r = CharacterState(now: 0, activity: .working, reduceMotion: true, seed: 3)
        r.summon(now: 0)
        #expect(r.phase == .present && r.pose(at: 0)?.slide == 0)
    }

    @Test func conductLooksWithoutTheCuriousWiden() {
        var c = conductor()
        c.conduct(look: (-1, -0.5), expression: nil, now: 1)
        #expect(c.expression(at: 1.05) == .idle)
        let p = c.pose(at: 2)
        #expect((p?.dx ?? 0) < -7 && (p?.dy ?? 0) < -2)
        // Released, the eyes come home.
        c.conduct(look: nil, expression: nil, now: 2)
        c.advance(to: 3)
        #expect(c.pose(at: 3)?.dx == 0)
    }

    @Test func conductHoldsAFaceUntilReleased() {
        var c = conductor()
        c.conduct(look: (0.5, -0.5), expression: .oops, now: 1)
        #expect(c.expression(at: 1.2) == .oops)
        c.conduct(look: (0.5, -0.5), expression: nil, now: 1.9)
        #expect(c.expression(at: 2) == .idle)
    }

    @Test func theNodDipsAndComesBack() {
        var c = conductor()
        c.conduct(look: (-1, -0.2), expression: nil, now: 1)
        c.advance(to: 1.5)
        let before = c.pose(at: 1.5)?.dy ?? 0
        c.conductNod(now: 1.5)
        c.advance(to: 1.5 + CharacterState.Timing.conductNodDown)
        let dip = c.pose(at: 1.5 + CharacterState.Timing.conductNodDown)?.dy ?? 0
        #expect(dip < before - 2)
        c.advance(to: 2.2)
        #expect(abs((c.pose(at: 2.2)?.dy ?? 0) - before) < 0.01)
        // Settled, nothing is due but the ordinary life.
        let wake = c.nextWake(after: 2.2) ?? .infinity
        #expect(wake > 2.2 + CharacterState.Timing.frameStep)
    }

    @Test func reduceMotionCutsAndKeepsTheEyesStill() {
        var c = conductor(reduceMotion: true)
        c.conduct(look: (-1, -1), expression: .oops, now: 1)
        #expect(c.pose(at: 1)?.dx == 0 && c.pose(at: 1)?.dy == 0)
        #expect(c.expression(at: 1) == .oops)
        c.conductNod(now: 1)
        #expect(c.pose(at: 1.1)?.dy == 0)
    }

    @Test func stopAllIsFlatLinesOverEverything() {
        var c = conductor()
        c.conduct(look: (1, 0), expression: .oops, now: 1)
        c.paused(true, now: 1.1)
        #expect(c.expression(at: 1.2) == .onHold)
        #expect(c.pose(at: 1.2)?.dx == 0)
        c.paused(false, now: 2)
        // Resume: the eyes open from their lines with a blink.
        #expect(c.moments.current?.moment == .resume)
    }

    @Test func existingCuesPlayInTheHeader() {
        // Each of AgentBar's own cues, on a conductor that an agent's work would have
        // sent away under the notch: the header plays them all.
        var c = conductor(activity: .working)
        do { let ok = c.cue(.rewound, now: 1); #expect(ok) }
        #expect(c.moments.current?.moment == .rewound)
        c.advance(to: 3)
        do { let ok = c.cue(.proud, now: 3); #expect(ok) }
        #expect(c.expression(at: 3.1) == .happy)
        c.advance(to: 4)
        c.caffeinated(true, now: 4)
        c.advance(to: 6)
        #expect(c.expression(at: 6) == .caffeinated)
        c.tired(true, now: 6)
        c.caffeinated(false, now: 6)
        #expect(c.pose(at: 6.1)?.lid == .heavy)
        c.dragging(true, now: 7)
        #expect(c.expression(at: 7.05) == .wide)
        c.dragging(false, now: 7.5)
        do { let ok = c.cue(.nod, now: 7.5); #expect(ok) }
        c.menuOpen(true, now: 8.5)
        #expect((c.pose(at: 8.6)?.dy ?? 0) < 0)
    }

    @Test func quietLongEnoughItGetsSleepy() {
        var c = conductor()
        c.advance(to: CharacterState.Timing.sleepyAfter + 2)
        #expect(c.sleepy(at: CharacterState.Timing.sleepyAfter + 2))
        // Looking at a waiting row keeps it awake.
        var w = conductor()
        w.conduct(look: (-1, -0.3), expression: nil, now: 1)
        w.advance(to: CharacterState.Timing.sleepyAfter + 5)
        #expect(!w.sleepy(at: CharacterState.Timing.sleepyAfter + 5))
    }

    // MARK: - The edge

    // The image cache is the main thread's.
    @Test @MainActor func theEdgeEyesFitTheRestingDot() {
        #expect(CharacterArt.edgeCanvas.width <= EdgeLayout.dotWidth)
        #expect(CharacterArt.edgeCanvas.height <= EdgeLayout.dotHeight)
        // Both eyes, at rest, inside the canvas with room to look about.
        let s = CharacterArt.edgeScale
        let span = (CharacterArt.eyeHomes[1].x - CharacterArt.eyeHomes[0].x + 12) * s
        #expect(span + 2 * CGFloat(CharacterState.Timing.lookReachX) * s <= CharacterArt.edgeCanvas.width + 2)
        let image = CharacterArt.edgeEyes(CharacterFrame(), ink: .lime)
        #expect(image.size == CharacterArt.edgeCanvas)
    }
}

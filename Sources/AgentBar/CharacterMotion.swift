import Foundation

/// One drawable moment of the character: the sprung face, the blink, the slide.
struct CharacterFrame: Hashable {
    var face = CharacterFace.idle
    /// 1 is open; the blink squashes each eye about its middle.
    var openness: Double = 1
    /// 0 is in place; 1 is slid up all the way out of view.
    var slide: Double = 0
    /// How far round itself it has turned, 0 to 1.
    var turn: Double = 0
    /// What its eyes are, or what is over them.
    var guise = CharacterGuise.none
}

/// The character's behaviour (`CharacterState`) and its springs (`CharacterSprings`)
/// together: what the driver runs and what the tests and the offscreen renders step
/// through. Pure — the caller owns the clock.
///
/// The springs ask for frames only while a value is still moving; once every one has
/// settled, the next wake is the state's next event again and nothing ticks.
struct CharacterMotion {
    var state: CharacterState
    private var springs = CharacterSprings()
    private var lastStep: Double
    private var wasVisible = false

    /// Longer than this between steps (a display that slept, a surface that was hidden)
    /// and the face is put where it was going rather than integrated across the gap.
    static let maxGap = 0.25

    init(state: CharacterState, now: Double) {
        self.state = state
        lastStep = now
    }

    var visible: Bool { state.visible }
    var settled: Bool { springs.settled }

    /// Steps to `now` and says what to draw, or nil to hand the mark to the agent.
    mutating func frame(at now: Double) -> CharacterFrame? {
        state.advance(to: now)
        defer { lastStep = now }
        guard let pose = state.pose(at: now) else {
            wasVisible = false
            return nil
        }
        let target = CharacterFace.target(pose)
        let dt = now - lastStep
        if state.reduceMotion || !wasVisible || dt > Self.maxGap {
            // Reduce Motion cuts from face to face; an appearing face starts as aimed.
            springs.snap(to: target)
        } else {
            springs.target = target
            springs.step(dt)
        }
        wasVisible = true
        return CharacterFrame(face: springs.value.sanitized, openness: pose.openness, slide: pose.slide,
                              turn: pose.turn, guise: pose.guise)
    }

    /// When to step next: a frame while a spring is moving, else the state's next event.
    func nextWake(after now: Double) -> Double? {
        let event = state.nextWake(after: now)
        guard state.visible, !state.reduceMotion, !springs.settled else { return event }
        let frame = now + CharacterState.Timing.frameStep
        return min(event ?? frame, frame)
    }
}

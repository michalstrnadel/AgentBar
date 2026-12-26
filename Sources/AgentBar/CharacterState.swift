import Foundation

/// AgentBar's own character: the body that hangs from the top edge with two eyes. It
/// is the app's voice where no agent speaks — the menu bar item and the resting island
/// while nothing is working or waiting — and it hands the mark over to the agents' own
/// mascots the moment one starts.
///
/// This is the whole of its behaviour, as a pure state machine: given the time, what
/// the agents are doing, where the pointer is, Reduce Motion and how long it has been
/// quiet, it says what the face is aiming for (`Pose`: an expression, a gaze, a blink,
/// a slide) and when anything will next change (`nextWake`). The springs that carry
/// the face toward that aim are `CharacterMotion`'s; `CharacterDriver` runs it all and
/// `CharacterArt` draws it, so every value here can be tested with a clock in hand.
///
/// Offsets are in the glyph's own units (the 100 × 80 view box the eyes are drawn in),
/// so one pose reads the same at the menu bar's size and the island's.
struct CharacterState {
    /// Every number the motion is made of, in one place.
    enum Timing {
        /// A blink: shut over 90 ms (ease-in), held 40 ms, open over 140 ms (ease-out).
        static let blinkClose = 0.09
        static let blinkHold = 0.04
        static let blinkOpen = 0.14
        static var blinkLength: Double { blinkClose + blinkHold + blinkOpen }
        /// How open the eyes are at the bottom of a blink.
        static let blinkShut = 0.1
        /// Seconds between blinks, awake and sleepy.
        static let blinkEvery: ClosedRange<Double> = 3.5...9
        static let sleepyBlinkEvery: ClosedRange<Double> = 9...15
        /// One blink in five is a double; the second starts this long after the first ends.
        static let doubleBlinkChance = 0.2
        static let doubleBlinkGap = 0.18
        /// A glance: every 8–20 s the eyes shift a little to one side, hold, and come back.
        static let glanceEvery: ClosedRange<Double> = 8...20
        static let glanceHold: ClosedRange<Double> = 0.6...1.4
        /// Glyph units: about a point in the 16 pt menu bar mark.
        static let glanceReach: ClosedRange<Double> = 4...8
        /// The eyes move to a new place in 220 ms, and drift home in 500 ms.
        static let gazeMove = 0.22
        static let gazeReturn = 0.5
        /// How far the eyes go toward a pointer that is near, in glyph units.
        static let lookReachX = 8.0
        static let lookReachY = 5.0
        /// The conductor's nod at a finished row: this far down, this quickly, and back.
        static let conductNodDip = 3.0
        static let conductNodDown = 0.14
        /// Points from the mark within which a pointer is noticed (`CharacterDriver`).
        static let noticeRadius = 120.0
        /// A pointer arriving: the eyes widen, curious, for this long, then just track.
        static let curiousFor = 0.4
        /// Quiet this long, with the pointer away, and the lids come half down; this
        /// long and they close.
        static let sleepyAfter = 600.0
        /// At night (23:00–06:00) the lids come down sooner.
        static let nightSleepyAfter = 180.0
        static let asleepAfter = 1800.0
        /// Asleep, a slow breath now and then: up for half of it, back for the other.
        static let breathEvery: ClosedRange<Double> = 8...12
        static let breathIn = 1.5
        /// Handing over: the eyes look up and round, then up and out in 0.3 s.
        static let leavePrelude = 0.22
        static let leaveSlide = 0.3
        /// Coming back: a 2 s settle, then down in 0.4 s.
        static let settle = 2.0
        static let arriveSlide = 0.4
        /// The one moment: a turn that went well gets ^ ^ for this long on landing,
        /// with the body squashed for the first beat of it.
        static let happyFor = 1.2
        static let squashFor = 0.12
        /// Something waits on the person: the eyes widen, then make a "!", then the
        /// agent's own mark takes over with the request.
        static let alertWiden = 0.2
        static let alertFor = 0.75
        /// A turn failed: a flat squint, then the agent's mark with its red dot.
        static let oopsFor = 0.6
        /// Usage near a limit: blinks come this much further apart.
        static let tiredBlinkFactor = 1.4
        /// The menu bar item's menu open: the eyes look down this far into it.
        static let menuLook = 5.0
        /// Frame step while something is moving — never faster than 30 fps.
        static let frameStep = 1.0 / 30
    }

    enum Curve {
        static let gaze = Ease(0.22, 1, 0.36, 1)
        static let leave = Ease(0.45, 0, 0.2, 1)
        static let arrive = Ease(0.32, 1.22, 0.42, 1)
    }

    /// What the agents are doing, reduced to what the character cares about.
    enum Activity: Equatable {
        /// Nothing working, nothing waiting: the character's turn.
        case idle
        /// An agent is working: the character looks up and slides out of the way.
        case working
        /// Something is waiting on the person. The character announces it with a "!"
        /// and leaves; the request itself is the agent's mark to show.
        case waiting
        /// A turn failed. A squint, and the agent's mark with its red dot takes over.
        case failed
    }

    enum Lid: Hashable {
        case open
        /// A quarter down: usage near a limit.
        case heavy
        /// Half down: flat top, round bottom.
        case sleepy
        /// Closed to a thin line.
        case asleep
    }

    /// What the face is aiming for right now. The springs (`CharacterMotion`) carry the
    /// drawn face toward it; the blink and the slide are drawn exactly as given.
    struct Pose: Hashable {
        /// 1 is open; `Timing.blinkShut` is the bottom of a blink.
        var openness: Double = 1
        var lid: Lid = .open
        var expression: CharacterExpression = .idle
        /// Where the eyes look, glyph units; +y is up.
        var dx: Double = 0
        var dy: Double = 0
        /// 0 is in place; 1 is slid up all the way out of view.
        var slide: Double = 0
        /// Asleep, a breath in (1) or out (0): the body lengthens a unit.
        var breath: Double = 0
        /// The landing's squash: 1 for its beat, 0 otherwise; -1 is a stretch.
        var squash: Double = 0
        /// A scene's turn round itself, 0 to 1, and what it has on (`CharacterScenes`).
        var turn: Double = 0
        var guise = CharacterGuise.none
    }

    enum Phase: Equatable {
        case present
        /// Looking up and rounding, then sliding out.
        case leaving
        case hidden
        /// The last agent finished; the agent's mark stays until then.
        case settling(until: Double)
        /// Sliding back in.
        case entering
        /// A "!" or a squint, on screen until then, and then the agent's mark.
        case announcing(until: Double)
    }

    var reduceMotion: Bool {
        didSet { if reduceMotion, !oldValue { stillTheEyes() } }
    }
    private(set) var phase: Phase
    private var rng: SplitMix64

    private var blinkStart: Double?
    private var queuedBlinkAt: Double?
    private var nextBlinkAt: Double
    private var nextGlanceAt: Double
    private var glanceBackAt: Double?
    private var gaze: Tween
    private var slide: Tween
    private var looking = false
    private var lookTarget: (x: Double, y: Double) = (0, 0)
    /// The conductor's held face, and the end of its nod's dip.
    private var conductFace: CharacterExpression?
    private var nodBackAt: Double?
    /// What the conductor's eyes are, what they were, and when that changed.
    private var conductGuise: (now: CharacterGuise, was: CharacterGuise, since: Double) = (.none, .none, 0)
    /// The last time something happened: an agent, or the pointer nearby.
    private var lastStir: Double

    private var curiousUntil = -Double.infinity
    private var happyUntil: Double?
    private var squashAt: Double?
    private var announcement: (expression: CharacterExpression, start: Double)?
    private var breathStart: Double?
    private var nextBreathAt = Double.infinity
    /// The work that just ended went well: nothing failed between it starting and the
    /// last agent finishing. The one thing that earns the happy landing.
    private var workedClean = false
    private var earnedHappy = false
    /// What AgentBar is up to, held and momentary (`CharacterCues` sets it).
    private(set) var moments = CharacterMoments()
    /// A row under the conductor waits on the person: nothing plays over that.
    private(set) var asked = false

    /// For the tests: how many blinks have started, and how many of them were doubles.
    private(set) var blinks = 0
    private(set) var doubles = 0

    init(now: Double, activity: Activity = .idle, reduceMotion: Bool = false, seed: UInt64) {
        self.reduceMotion = reduceMotion
        rng = SplitMix64(seed: seed)
        phase = activity == .idle ? .present : .hidden
        lastStir = now
        gaze = Tween(at: (0, 0))
        slide = Tween(at: (activity == .idle ? 0 : 1, 0))
        nextBlinkAt = now
        nextGlanceAt = now
        nextBlinkAt = now + random(Timing.blinkEvery)
        nextGlanceAt = now + random(Timing.glanceEvery)
    }

    // MARK: - Inputs

    /// The agents changed what they are doing.
    mutating func activity(_ a: Activity, now: Double) {
        advance(to: now)
        lastStir = now
        if a != .idle { moments.interrupt() }
        switch a {
        case .waiting, .failed:
            if a == .failed { workedClean = false }
            // Announced only from a face on screen; otherwise the mark is already the agent's.
            guard phase == .present || phase == .entering else {
                if case .announcing = phase { return }
                hide(); return
            }
            clearMoments()
            stopGlance(now: now)
            gaze = Tween(at: (0, 0))
            slide = Tween(at: (0, 0))
            blinkStart = nil
            queuedBlinkAt = nil
            let length = a == .waiting ? Timing.alertFor : Timing.oopsFor
            announcement = (a == .waiting ? .alertWiden : .oops, now)
            phase = .announcing(until: now + length)
        case .working:
            workedClean = true
            switch phase {
            case .present:
                if reduceMotion { hide(); return }
                // Look up, round the eyes, then up and out.
                clearMoments()
                blinkStart = nil
                queuedBlinkAt = nil
                stopGlance(now: now)
                slide = Tween(from: slideValue(now), to: 1, start: now + Timing.leavePrelude,
                              duration: Timing.leaveSlide, curve: Curve.leave)
                phase = .leaving
            case .entering:
                // Changed its mind on the way down: straight back up.
                if reduceMotion { hide(); return }
                slide = Tween(from: slideValue(now), to: 1, start: now,
                              duration: Timing.leaveSlide, curve: Curve.leave)
                phase = .leaving
            case .settling, .announcing:
                hide()
            case .leaving, .hidden:
                break
            }
        case .idle:
            switch phase {
            case .hidden:
                earnedHappy = workedClean
                workedClean = false
                phase = .settling(until: now + Timing.settle)
            case .leaving:
                // Working for a moment and done again: come straight back down.
                enter(from: slideValue(now), at: now)
            case .announcing:
                // Answered before the "!" was done: the face simply stays.
                phase = .present
                announcement = nil
                restartSchedules(now: now)
            case .present, .entering, .settling:
                break
            }
        }
    }

    /// Where the pointer is, as a direction from the mark: each axis in -1…1, nil
    /// when it is not within `Timing.noticeRadius`.
    mutating func pointer(_ look: (x: Double, y: Double)?, now: Double) {
        track(look, curious: true, now: now)
    }

    /// The eyes toward a direction (each axis in -1…1), or home with nil. The pointer
    /// arriving widens them for a beat; the conductor's aim (`conduct`) does not.
    private mutating func track(_ look: (x: Double, y: Double)?, curious: Bool, now: Double) {
        advance(to: now)
        if let look {
            let arriving = !looking
            stir(now: now)
            looking = true
            stopGlance(now: now)
            if curious, arriving, phase == .present, happyUntil == nil, moments.current == nil, !moments.paused {
                curiousUntil = now + Timing.curiousFor
            }
            guard !reduceMotion, visible else { return }
            let target = (x: max(-1, min(1, look.x)) * Timing.lookReachX,
                          y: max(-1, min(1, look.y)) * Timing.lookReachY)
            // A pointer that barely moved does not restart the move.
            if abs(target.x - lookTarget.x) + abs(target.y - lookTarget.y) < 0.75,
               gaze.target == (lookTarget.x, lookTarget.y) { return }
            lookTarget = target
            nodBackAt = nil
            gaze = Tween(from: gazeValue(now), to: target, start: now,
                         duration: Timing.gazeMove, curve: Curve.gaze)
        } else if looking {
            looking = false
            lastStir = now
            lookTarget = (0, 0)
            nodBackAt = nil
            if !reduceMotion {
                gaze = Tween(from: gazeValue(now), to: (0, 0), start: now,
                             duration: Timing.gazeReturn, curve: Curve.gaze)
            }
        }
    }

    // MARK: - Conducting

    /// The open island's header (`ConductorGaze`): where to look, as a direction from
    /// the eyes, and a face to hold meanwhile (a squint at a failed turn), nil for none.
    /// Only a picture of what already happened; it never moves anything but the eyes.
    /// A `guise` (the greeting of an agent with a face of its own) comes and goes at the
    /// bottom of a blink.
    mutating func conduct(look: (x: Double, y: Double)?, expression: CharacterExpression?,
                          guise: CharacterGuise = .none, now: Double) {
        if guise != conductGuise.now {
            advance(to: now)
            conductGuise = (guise, conductGuise.now, now)
            if !reduceMotion { blinkStart = now; queuedBlinkAt = nil }
        }
        if expression != conductFace {
            advance(to: now)
            conductFace = expression
            if expression != nil { stir(now: now); stopGlance(now: now) }
        }
        track(look, curious: false, now: now)
    }

    /// A small nod where the eyes are looking: down a little and back.
    mutating func conductNod(now: Double) {
        advance(to: now)
        guard !reduceMotion, phase == .present, !moments.paused else { return }
        let at: (x: Double, y: Double) = looking ? lookTarget : (0, 0)
        gaze = Tween(from: gazeValue(now), to: (at.x, at.y - Timing.conductNodDip), start: now,
                     duration: Timing.conductNodDown, curve: Curve.gaze)
        nodBackAt = now + Timing.conductNodDown
    }

    /// The header came up: the face is put on screen however it was — dropped in from
    /// the top when it was away, kept as it is when it was already there.
    mutating func summon(now: Double) {
        advance(to: now)
        workedClean = false
        earnedHappy = false
        switch phase {
        case .present, .entering:
            break
        case .announcing:
            phase = .present
            announcement = nil
            restartSchedules(now: now)
        case .leaving, .hidden, .settling:
            let from = phase == .leaving ? slideValue(now) : 1
            if reduceMotion {
                phase = .present
                slide = Tween(at: (0, 0))
                restartSchedules(now: now)
            } else {
                enter(from: from, at: now)
            }
        }
    }

    // MARK: - Cues

    /// Something AgentBar did, momentary: played now when the face is its own, kept
    /// for later (one deep) when it means something later, dropped otherwise.
    @discardableResult
    mutating func cue(_ m: CharacterMoments.Moment, now: Double) -> Bool {
        advance(to: now)
        let canPlay = canPlayMoment
        guard moments.ask(m, now: now, canPlay: canPlay) else { return false }
        if canPlay, moments.current?.moment == m { startedMoment(now: now) }
        return true
    }

    /// Stop all came on or was lifted. Paused, the face is its own still flat lines;
    /// lifted, they open with a blink, or with the look out a tripwire left it (`.duck`).
    mutating func paused(_ on: Bool, now: Double) {
        advance(to: now)
        guard on != moments.paused else { return }
        moments.paused = on
        stir(now: now)
        if on {
            moments.clear()
            curiousUntil = -.infinity
            stopGlance(now: now)
        } else {
            cue(.resume, now: now)
        }
    }

    /// Keep Mac Awake: on, a quick double blink and no sleep while it lasts; off, the
    /// lids are free to come down again.
    mutating func caffeinated(_ on: Bool, now: Double) {
        advance(to: now)
        guard on != moments.caffeinated else { return }
        moments.caffeinated = on
        lastStir = now
        if on {
            breathStart = nil
            nextBreathAt = .infinity
            cue(.caffeinate, now: now)
        }
    }

    /// Usage near a limit: the lids a quarter down and the blinks slower.
    mutating func tired(_ on: Bool, now: Double) {
        advance(to: now)
        moments.tired = on
    }

    /// Low Power Mode: lids a quarter down, slower blinks and no looking about.
    mutating func saving(_ on: Bool, now: Double) {
        advance(to: now)
        guard on != moments.saving else { return }
        moments.saving = on
        if on { stopGlance(now: now) }
    }

    /// The conductor's: a request in the rows it stands over came, or the last went.
    /// It cuts short whatever plays, at once.
    mutating func asked(_ on: Bool, now: Double) {
        advance(to: now)
        guard on != asked else { return }
        asked = on
        if on { moments.interrupt() }
    }

    /// Night: sleepy after three minutes rather than ten.
    mutating func night(_ on: Bool, now: Double) {
        advance(to: now)
        moments.night = on
    }

    /// A drag over the island: wide eyes, and (`pointer`) they follow it.
    mutating func dragging(_ on: Bool, now: Double) {
        advance(to: now)
        guard on != moments.dragging else { return }
        moments.dragging = on
        stir(now: now)
        if on { stopGlance(now: now) }
    }

    /// The menu bar item's menu opened or closed.
    mutating func menuOpen(_ on: Bool, now: Double) {
        advance(to: now)
        guard on != moments.menuOpen else { return }
        moments.menuOpen = on
        stir(now: now)
        if on { stopGlance(now: now) }
    }

    /// A moment has the face: no blink of the ordinary kind until a while after it.
    private mutating func startedMoment(now: Double) {
        if let m = moments.current?.moment {
            nextBlinkAt = now + CharacterMoments.length(m) + random(Timing.blinkEvery)
        }
        blinkStart = nil
        queuedBlinkAt = nil
        curiousUntil = -.infinity
        stopGlance(now: now)
    }

    // MARK: - Time

    /// Runs every event due by `now`: blinks, glances, the settle, the end of a slide,
    /// the end of a moment. Safe to call late — a display that slept for an hour wakes
    /// to the right state.
    mutating func advance(to now: Double) {
        moments.dropStale(now: now)
        // Phases first, looped: a long gap can carry a settle straight through the
        // slide-in to present.
        var guardSteps = 0
        while guardSteps < 4 {
            guardSteps += 1
            switch phase {
            case .settling(let until) where now >= until:
                if reduceMotion {
                    phase = .present
                    slide = Tween(at: (0, 0))
                    restartSchedules(now: until)
                    land(at: until, now: now)
                } else {
                    enter(from: 1, at: until)
                }
                continue
            case .entering where slide.done(at: now):
                phase = .present
                land(at: slide.end, now: now)
                continue
            case .leaving where slide.done(at: now) && slide.target.x >= 1:
                hide()
                continue
            case .announcing(let until) where now >= until:
                hide()
                continue
            default:
                break
            }
            break
        }
        guard visible else { return }
        if let a = announcement, a.expression == .alertWiden, now >= a.start + Timing.alertWiden {
            announcement = (.alertBang, a.start)
        }
        if case .announcing = phase { return }

        if let n = nodBackAt, now >= n {
            nodBackAt = nil
            if !reduceMotion {
                gaze = Tween(from: gazeValue(now), to: looking ? lookTarget : (0, 0), start: now,
                             duration: Timing.gazeMove, curve: Curve.gaze)
            }
        }

        // The happy landing ends with a double blink, back to idle.
        if let h = happyUntil, now >= h {
            happyUntil = nil
            doubleBlink(at: h)
        }
        if let s = squashAt, now >= s + Timing.squashFor { squashAt = nil }
        // A moment kept for later plays once the face is its own again.
        let wasPlaying = moments.current != nil
        moments.advance(to: now, canPlay: canPlayMoment)
        if !wasPlaying, moments.current != nil { startedMoment(now: now) }

        // Breathing, asleep.
        if phase == .present, asleep(at: now) {
            let sleptAt = lastStir + Timing.asleepAfter
            if nextBreathAt < sleptAt || nextBreathAt == .infinity {
                nextBreathAt = sleptAt + random(Timing.breathEvery)
            }
            if let b = breathStart, now >= b + 2 * Timing.breathIn { breathStart = nil }
            if breathStart == nil, now >= nextBreathAt {
                breathStart = now - nextBreathAt < Timing.breathIn ? nextBreathAt : now
                nextBreathAt = breathStart! + random(Timing.breathEvery)
            }
        } else {
            breathStart = nil
        }

        // Blinks. Not with the eyes shut in sleep or crinkled with joy.
        if let b = blinkStart, now >= b + Timing.blinkLength { blinkStart = nil }
        if blinkStart == nil, let q = queuedBlinkAt, now >= q {
            queuedBlinkAt = nil
            blinkStart = now - q < Timing.blinkLength ? q : now
            blinks += 1
        }
        if phase == .present, blinkStart == nil, queuedBlinkAt == nil, now >= nextBlinkAt {
            if asleep(at: now) || happyUntil != nil || moments.current != nil {
                nextBlinkAt = now + random(Timing.sleepyBlinkEvery)
            } else {
                startBlink(at: now - nextBlinkAt < Timing.blinkLength ? nextBlinkAt : now, now: now)
            }
        }

        // Glances.
        guard phase == .present else { return }
        if let back = glanceBackAt, now >= back {
            glanceBackAt = nil
            gaze = Tween(from: gazeValue(now), to: (0, 0), start: now,
                         duration: Timing.gazeMove, curve: Curve.gaze)
            nextGlanceAt = now + random(Timing.glanceEvery)
        } else if glanceBackAt == nil, now >= nextGlanceAt {
            if glancesAllowed(now) {
                let side: Double = rng.unit() < 0.5 ? -1 : 1
                let reach = random(Timing.glanceReach)
                gaze = Tween(from: gazeValue(now), to: (side * reach, 0), start: now,
                             duration: Timing.gazeMove, curve: Curve.gaze)
                glanceBackAt = now + Timing.gazeMove + random(Timing.glanceHold)
            } else {
                nextGlanceAt = now + random(Timing.glanceEvery)
            }
        }
    }

    /// What the face is aiming for now, or nil when the character is not on screen and
    /// the agent's own mark is.
    func pose(at now: Double) -> Pose? {
        guard visible else { return nil }
        var p = Pose()
        let overlay = phase == .present ? moments.overlay(at: now, reduceMotion: reduceMotion) : nil
        p.openness = overlay?.openness ?? openness(at: now)
        p.expression = expression(at: now)
        if phase == .present, [.idle, .curious, .caffeinated, .wide].contains(p.expression) {
            p.lid = asleep(at: now) ? .asleep : sleepy(at: now) ? .sleepy
                : heavy ? .heavy : .open
        }
        if !reduceMotion {
            let g = gazeValue(now)
            p.dx = g.x
            p.dy = g.y
            if phase == .present {
                if moments.paused {
                    p.dx = 0; p.dy = 0
                } else if let o = overlay, o.dx != nil || o.dy != nil {
                    p.dx = o.dx ?? p.dx; p.dy = o.dy ?? p.dy
                } else if moments.menuOpen, !moments.dragging {
                    p.dx = 0; p.dy = -Timing.menuLook
                }
            }
            if let b = breathStart, now >= b, now < b + Timing.breathIn { p.breath = 1 }
            if let s = squashAt, now >= s, now < s + Timing.squashFor { p.squash = 1 }
            if let sq = overlay?.squash { p.squash = sq }
        }
        p.slide = overlay?.slide ?? slideValue(now)
        p.turn = overlay?.turn ?? 0
        if let g = overlay?.guise {
            p.guise = g
        } else if overlay == nil, phase == .present, !moments.paused {
            let g = conductGuise
            p.guise = !reduceMotion && now < g.since + CharacterScenes.swap ? g.was : g.now
        }
        return p
    }

    func expression(at now: Double) -> CharacterExpression {
        switch phase {
        case .announcing: return announcement?.expression ?? .idle
        case .leaving: return .round
        case .present:
            if moments.paused { return .onHold }
            if let e = moments.overlay(at: now, reduceMotion: reduceMotion)?.expression { return e }
            if let e = conductFace { return e }
            if let h = happyUntil, now < h { return .happy }
            if moments.dragging { return .wide }
            if now < curiousUntil { return .curious }
            if moments.caffeinated { return .caffeinated }
            return .idle
        default: return .idle
        }
    }

    /// When the pose next changes on its own, or nil when it never will without an
    /// input. A frame step only while one of its own curves is running (blink, gaze,
    /// slide); otherwise the next event. The springs ask for their own frames.
    func nextWake(after now: Double) -> Double? {
        switch phase {
        case .hidden: return nil
        case .settling(let until): return until
        case .announcing(let until):
            if let a = announcement, a.expression == .alertWiden { return a.start + Timing.alertWiden }
            return until
        default: break
        }
        if let b = blinkStart, now < b + Timing.blinkLength {
            return reduceMotion ? b + Timing.blinkLength : now + Timing.frameStep
        }
        if !reduceMotion, (gaze.running(at: now) || slide.running(at: now) || slide.pending(at: now)) {
            return now + Timing.frameStep
        }
        if phase == .present, let m = moments.nextWake(after: now, reduceMotion: reduceMotion),
           m <= now + Timing.frameStep + 1e-9 {
            return m
        }
        var next = [nextBlinkAt]
        if phase == .present, let m = moments.nextWake(after: now, reduceMotion: reduceMotion) { next.append(m) }
        if let q = queuedBlinkAt { next.append(q) }
        if let n = nodBackAt { next.append(n) }
        if phase == .leaving || phase == .entering { next.append(slide.end) }
        if phase == .present {
            if let back = glanceBackAt { next.append(back) } else if glancesAllowed(now) { next.append(nextGlanceAt) }
            if !looking, !sleepy(at: now), canTire { next.append(lastStir + sleepyAfter) }
            if !looking, !asleep(at: now), canTire { next.append(lastStir + Timing.asleepAfter) }
            if curiousUntil > now { next.append(curiousUntil) }
            if let h = happyUntil { next.append(h) }
            if let s = squashAt { next.append(s + Timing.squashFor) }
            if asleep(at: now), !reduceMotion {
                if let b = breathStart {
                    next.append(b + (now < b + Timing.breathIn ? Timing.breathIn : 2 * Timing.breathIn))
                } else if nextBreathAt < .infinity {
                    next.append(nextBreathAt)
                } else {
                    next.append(now + 0.001)
                }
            }
        }
        return next.filter { $0 > now - 1e-9 }.map { max($0, now + 0.001) }.min()
    }

    // MARK: - Reading

    var visible: Bool {
        switch phase {
        case .present, .leaving, .entering, .announcing: return true
        case .hidden, .settling: return false
        }
    }

    func sleepy(at now: Double) -> Bool {
        canTire && !looking && now - lastStir >= sleepyAfter
    }

    func asleep(at now: Double) -> Bool {
        canTire && !looking && now - lastStir >= Timing.asleepAfter
    }

    /// Caffeinated, paused or with a drag in hand, it does not get sleepy.
    private var canTire: Bool { !moments.caffeinated && !moments.paused && !moments.dragging }
    /// Near a limit or in Low Power Mode, and not kept awake.
    private var heavy: Bool { (moments.tired || moments.saving) && !moments.caffeinated }
    private var sleepyAfter: Double { moments.night ? Timing.nightSleepyAfter : Timing.sleepyAfter }

    /// A moment plays only over the character's own idle face: not mid-handover, not
    /// over the happy landing, never while paused.
    private var canPlayMoment: Bool { phase == .present && happyUntil == nil && !moments.paused && !asked }

    /// Openness at `now` from the blink in progress.
    func openness(at now: Double) -> Double {
        guard let b = blinkStart else { return 1 }
        return Self.blinkOpenness(elapsed: now - b, reduceMotion: reduceMotion)
    }

    /// The blink's shape over time: ease-in shut, hold, ease-out open. Under Reduce
    /// Motion an instant swap to shut and back, at the same rhythm.
    static func blinkOpenness(elapsed e: Double, reduceMotion: Bool) -> Double {
        let shut = Timing.blinkShut
        guard e >= 0, e < Timing.blinkLength else { return 1 }
        if reduceMotion { return shut }
        if e < Timing.blinkClose {
            let p = e / Timing.blinkClose
            return 1 - (1 - shut) * p * p
        }
        if e < Timing.blinkClose + Timing.blinkHold { return shut }
        let p = (e - Timing.blinkClose - Timing.blinkHold) / Timing.blinkOpen
        let q = 1 - (1 - p) * (1 - p)
        return shut + (1 - shut) * q
    }

    // MARK: - Internals

    private func glancesAllowed(_ now: Double) -> Bool {
        !reduceMotion && !looking && !sleepy(at: now) && happyUntil == nil
            && moments.current == nil && !moments.paused && !moments.saving && !moments.menuOpen && !moments.dragging
    }

    private func gazeValue(_ now: Double) -> (x: Double, y: Double) { gaze.value(at: now) }
    private func slideValue(_ now: Double) -> Double { slide.value(at: now).x }

    private mutating func random(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * rng.unit()
    }

    private mutating func startBlink(at t: Double, now: Double) {
        blinkStart = t
        blinks += 1
        if rng.unit() < Timing.doubleBlinkChance {
            doubles += 1
            queuedBlinkAt = t + Timing.blinkLength + Timing.doubleBlinkGap
        }
        let wait = random(sleepy(at: now) ? Timing.sleepyBlinkEvery : Timing.blinkEvery)
        nextBlinkAt = t + wait * (heavy ? Timing.tiredBlinkFactor : 1)
    }

    private mutating func doubleBlink(at t: Double) {
        blinkStart = t
        blinks += 1
        doubles += 1
        queuedBlinkAt = t + Timing.blinkLength + Timing.doubleBlinkGap
        nextBlinkAt = t + random(Timing.blinkEvery)
    }

    /// Down and in place: the earned landing gets its ^ ^ and the squash, any other a
    /// double blink. After a long run the stars are the landing's face (`.starry`).
    private mutating func land(at t: Double, now: Double) {
        if earnedHappy, moments.pending == .starry, !reduceMotion {
            earnedHappy = false
        } else if earnedHappy {
            earnedHappy = false
            happyUntil = t + Timing.happyFor
            squashAt = reduceMotion ? nil : t
        } else {
            doubleBlink(at: t)
        }
    }

    /// Something happened. A sleepy character wakes with a quick double blink.
    private mutating func stir(now: Double) {
        let wasSleepy = visible && phase == .present && sleepy(at: now)
        lastStir = now
        nextBreathAt = .infinity
        breathStart = nil
        guard wasSleepy else { return }
        doubleBlink(at: now)
    }

    private mutating func stopGlance(now: Double) {
        guard glanceBackAt != nil else { return }
        glanceBackAt = nil
        nextGlanceAt = now + random(Timing.glanceEvery)
    }

    private mutating func clearMoments() {
        curiousUntil = -.infinity
        happyUntil = nil
        squashAt = nil
        breathStart = nil
    }

    private mutating func enter(from: Double, at t: Double) {
        phase = .entering
        slide = Tween(from: (from, 0), to: (0, 0), start: t, duration: Timing.arriveSlide,
                      curve: Curve.arrive)
        restartSchedules(now: t)
    }

    private mutating func restartSchedules(now: Double) {
        gaze = Tween(at: looking && !reduceMotion ? lookTarget : (0, 0))
        blinkStart = nil
        queuedBlinkAt = nil
        glanceBackAt = nil
        clearMoments()
        nextBlinkAt = now + random(Timing.blinkEvery)
        nextGlanceAt = now + random(Timing.glanceEvery)
    }

    private mutating func hide() {
        phase = .hidden
        slide = Tween(at: (1, 0))
        gaze = Tween(at: (0, 0))
        blinkStart = nil
        queuedBlinkAt = nil
        glanceBackAt = nil
        announcement = nil
        clearMoments()
    }

    /// Reduce Motion came on: whatever was moving is where it ends up.
    private mutating func stillTheEyes() {
        gaze = Tween(at: (0, 0))
        glanceBackAt = nil
        squashAt = nil
        breathStart = nil
        switch phase {
        case .leaving: hide()
        case .entering: phase = .present; slide = Tween(at: (0, 0))
        default: break
        }
    }
}

// MARK: - Tween and easing

extension CharacterState {
    /// A value moving from one point to another over a stretch of time.
    struct Tween {
        var from: (x: Double, y: Double)
        var to: (x: Double, y: Double)
        var start: Double
        var duration: Double
        var curve: Ease

        init(at value: (x: Double, y: Double)) {
            from = value; to = value; start = 0; duration = 0; curve = Curve.gaze
        }

        init(from: (x: Double, y: Double), to: (x: Double, y: Double), start: Double,
             duration: Double, curve: Ease) {
            self.from = from; self.to = to; self.start = start
            self.duration = duration; self.curve = curve
        }

        init(from: Double, to: Double, start: Double, duration: Double, curve: Ease) {
            self.init(from: (from, 0), to: (to, 0), start: start, duration: duration, curve: curve)
        }

        var target: (x: Double, y: Double) { to }
        var end: Double { start + duration }

        func value(at now: Double) -> (x: Double, y: Double) {
            guard duration > 0, now < end else { return now < start ? from : to }
            guard now > start else { return from }
            let k = curve((now - start) / duration)
            return (from.x + (to.x - from.x) * k, from.y + (to.y - from.y) * k)
        }

        func running(at now: Double) -> Bool { duration > 0 && now >= start && now < end }
        func pending(at now: Double) -> Bool { duration > 0 && now < start }
        func done(at now: Double) -> Bool { duration <= 0 || now >= end }
    }

    /// A CSS-style cubic Bézier timing curve. The control points may overshoot in y
    /// (the slide back in does, by a hair); x stays within 0…1, so x(t) is monotone
    /// and a bisection finds t.
    struct Ease {
        let x1, y1, x2, y2: Double
        init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
            self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2
        }

        func callAsFunction(_ p: Double) -> Double {
            if p <= 0 { return 0 }
            if p >= 1 { return 1 }
            var lo = 0.0, hi = 1.0, t = p
            for _ in 0..<32 {
                let x = Self.bezier(t, x1, x2)
                if abs(x - p) < 1e-6 { break }
                if x < p { lo = t } else { hi = t }
                t = (lo + hi) / 2
            }
            return Self.bezier(t, y1, y2)
        }

        private static func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
    }
}

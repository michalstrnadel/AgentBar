import Foundation

/// The character's reactions to what AgentBar does (`CharacterCues` feeds them), as
/// pure data: the held states that colour its face for as long as they last, and the
/// short moments that play once and return to idle. `CharacterState` asks this what
/// to lay over its own pose; nothing here knows about a clock it was not handed.
///
/// What wins, highest first: an agent working or waiting (the handover, which is
/// `CharacterState`'s), then **paused**, then the moments, then the held faces
/// (caffeinated, tired) underneath them. A held state is never ended by a moment: the
/// moment plays over it and the held face is there again when it is done.
struct CharacterMoments {
    enum Moment: Hashable, CaseIterable {
        /// App start: closed lines, open, look left, right, centre, and a wink.
        case hello
        /// A rewind restored files: a quick look left and back, then a slow, relieved blink.
        case rewound
        /// A tripwire fired or a decoy was touched: a sideways squint.
        case suspicious
        /// Something was dropped on a row: a nod.
        case nod
        /// A usage limit reset: the eyes grow a little.
        case perk
        /// Over eight hours of agent time today: a big slow blink and a body stretch.
        case stretch
        /// Your Day opened: ^ ^, looking down toward it.
        case proud
        /// Keep Mac Awake turned on: a quick double blink.
        case caffeinate
        /// Stop all lifted: the eyes open from their flat lines and blink.
        case resume
    }

    enum Timing {
        /// Each moment at most once a minute.
        static let rateLimit = 60.0
        static let helloShut = 0.5
        static let helloLeft = 0.9
        static let helloRight = 1.35
        static let helloCentre = 1.8
        static let helloWink = 2.1
        static let helloFor = 2.4
        static let rewoundBack = 0.28
        static let rewoundBlink = 0.5
        static let rewoundFor = 1.2
        static let suspiciousFor = 1.5
        static let nodDown = 0.16
        static let nodFor = 0.4
        static let perkFor = 0.3
        static let stretchSquash = 0.3
        static let stretchUp = 0.95
        static let stretchFor = 1.7
        static let proudFor = 0.6
        static let proudBack = 0.85
        static let resumeBlink = 0.18
        static let resumeFor = 0.6
        /// A slow blink is an ordinary one stretched this much.
        static let slowBlink = 2.6
        /// How far the moments move the gaze, glyph units.
        static let glance = 8.0
        static let nodDip = 2.0
    }

    /// What a moment lays over the pose at an instant. Nil fields leave the pose alone.
    struct Overlay: Equatable {
        var expression: CharacterExpression?
        var dx: Double?
        var dy: Double?
        /// A blink of the moment's own, replacing the ordinary one.
        var openness: Double?
        /// -1 stretched, 0 neither, 1 squashed.
        var squash: Double?
    }

    // MARK: Held

    var paused = false
    var caffeinated = false
    var tired = false
    var night = false
    /// A drag is over the island: the eyes widen and follow it.
    var dragging = false
    /// The menu bar item's menu is open: the eyes look down into it.
    var menuOpen = false

    // MARK: Moments

    private(set) var current: (moment: Moment, start: Double)?
    private(set) var pending: Moment?
    private var lastAsked: [Moment: Double] = [:]

    /// Asks for a moment. Refused when the same one was asked within the rate limit, or
    /// while paused; played now when `canPlay`, otherwise kept — one deep, later asks
    /// dropped — for the next time it can. Live moments (`hello`, `nod`, `perk`,
    /// `proud`, `caffeinate`, `resume`) mean nothing later and are dropped instead of kept.
    @discardableResult
    mutating func ask(_ m: Moment, now: Double, canPlay: Bool) -> Bool {
        if let last = lastAsked[m], now - last < Timing.rateLimit { return false }
        guard !paused || m == .resume else { return false }
        if canPlay, current == nil {
            lastAsked[m] = now
            current = (m, now)
            return true
        }
        guard Self.keeps(m), pending == nil else { return false }
        lastAsked[m] = now
        pending = m
        return true
    }

    static func keeps(_ m: Moment) -> Bool {
        switch m {
        case .rewound, .suspicious, .stretch: return true
        // A hello after an hour of work is no hello: it plays at start or not at all.
        case .hello, .nod, .perk, .proud, .caffeinate, .resume: return false
        }
    }

    /// Ends what is over and starts what was kept, when it can play.
    mutating func advance(to now: Double, canPlay: Bool) {
        if let c = current, now >= c.start + Self.length(c.moment) { current = nil }
        if current == nil, canPlay, let p = pending {
            pending = nil
            current = (p, now)
        }
    }

    /// Dropped without playing: an agent took the mark.
    mutating func interrupt() { current = nil }

    /// Stop all: nothing plays or waits to.
    mutating func clear() { current = nil; pending = nil }

    static func length(_ m: Moment) -> Double {
        switch m {
        case .hello: return Timing.helloFor
        case .rewound: return Timing.rewoundFor
        case .suspicious: return Timing.suspiciousFor
        case .nod: return Timing.nodFor
        case .perk: return Timing.perkFor
        case .stretch: return Timing.stretchFor
        case .proud: return Timing.proudBack
        case .caffeinate: return 2 * CharacterState.Timing.blinkLength + CharacterState.Timing.doubleBlinkGap
        case .resume: return Timing.resumeFor
        }
    }

    /// What the moment playing lays over the pose now. Under Reduce Motion every moment
    /// is one ordinary blink.
    func overlay(at now: Double, reduceMotion: Bool) -> Overlay? {
        guard let c = current else { return nil }
        let t = now - c.start
        guard t >= 0, t < Self.length(c.moment) else { return nil }
        if reduceMotion {
            return Overlay(openness: CharacterState.blinkOpenness(elapsed: t, reduceMotion: true))
        }
        typealias T = Timing
        let blinkLength = CharacterState.Timing.blinkLength
        func blink(from s: Double, slow: Double = 1) -> Double? {
            let e = (t - s) / slow
            return e >= 0 && e < blinkLength ? CharacterState.blinkOpenness(elapsed: e, reduceMotion: false) : nil
        }
        switch c.moment {
        case .hello:
            if t < T.helloShut { return Overlay(expression: .shut) }
            if t < T.helloLeft { return Overlay(expression: .idle, dx: 0) }
            if t < T.helloRight { return Overlay(expression: .idle, dx: -T.glance, dy: 0) }
            if t < T.helloCentre { return Overlay(expression: .idle, dx: T.glance, dy: 0) }
            if t < T.helloWink { return Overlay(expression: .idle, dx: 0, dy: 0) }
            return Overlay(expression: .wink, dx: 0, dy: 0)
        case .rewound:
            if t < T.rewoundBack { return Overlay(expression: .idle, dx: -T.glance, dy: 0) }
            return Overlay(expression: .idle, dx: 0, dy: 0, openness: blink(from: T.rewoundBlink, slow: T.slowBlink))
        case .suspicious:
            // Toward the status items, right of the notch and of the menu bar mark's left.
            return Overlay(expression: .suspicious, dx: T.glance * 0.75, dy: 0)
        case .nod:
            return Overlay(dx: 0, dy: t < T.nodDown ? -T.nodDip : 0)
        case .perk:
            return Overlay(expression: .perk)
        case .stretch:
            let squash: Double = t < T.stretchSquash ? 1 : t < T.stretchUp ? -1 : 0
            return Overlay(expression: .idle, dx: 0, dy: 0,
                           openness: blink(from: T.stretchSquash, slow: T.slowBlink + 0.6), squash: squash)
        case .proud:
            if t < T.proudFor { return Overlay(expression: .happy, dx: 0, dy: -T.nodDip * 2) }
            return Overlay(expression: .idle, dx: 0, dy: 0)
        case .caffeinate:
            return Overlay(openness: blink(from: 0) ?? blink(from: blinkLength + CharacterState.Timing.doubleBlinkGap))
        case .resume:
            return Overlay(expression: .idle, openness: blink(from: T.resumeBlink))
        }
    }

    /// The next instant the overlay changes by itself: a frame step inside one of its
    /// blinks, otherwise its next key.
    func nextWake(after now: Double, reduceMotion: Bool) -> Double? {
        guard let c = current else { return nil }
        let t = now - c.start
        let end = c.start + Self.length(c.moment)
        if reduceMotion { return end }
        typealias T = Timing
        let blinkLength = CharacterState.Timing.blinkLength
        var keys: [Double]
        var blinks: [(Double, Double)] = []
        switch c.moment {
        case .hello: keys = [T.helloShut, T.helloLeft, T.helloRight, T.helloCentre, T.helloWink]
        case .rewound: keys = [T.rewoundBack, T.rewoundBlink]; blinks = [(T.rewoundBlink, T.slowBlink)]
        case .suspicious: keys = []
        case .nod: keys = [T.nodDown]
        case .perk: keys = []
        case .stretch: keys = [T.stretchSquash, T.stretchUp]; blinks = [(T.stretchSquash, T.slowBlink + 0.6)]
        case .proud: keys = [T.proudFor]
        case .caffeinate: keys = []; blinks = [(0, 1), (blinkLength + CharacterState.Timing.doubleBlinkGap, 1)]
        case .resume: keys = [T.resumeBlink]; blinks = [(T.resumeBlink, 1)]
        }
        for (s, slow) in blinks where t >= s && t < s + blinkLength * slow {
            return now + CharacterState.Timing.frameStep
        }
        let next = (keys + blinks.map(\.0)).map { c.start + $0 }.filter { $0 > now + 1e-9 } + [end]
        return next.min()
    }
}

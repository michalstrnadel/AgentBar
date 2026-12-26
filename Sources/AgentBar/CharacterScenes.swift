import Foundation

/// The longer moments, each a small scene: what the face, the body and the thing on it
/// do at every instant, and when they move. Pure, like the rest of `CharacterMoments`.
/// What sets each off on the Mac is `CharacterCues`' to say.
///
/// Eyes that turn into something else do it at the bottom of a blink, so nothing pops.
enum CharacterScenes {
    typealias Overlay = CharacterMoments.Overlay
    private static let blink = CharacterState.Timing.blinkLength
    /// The bottom of a blink, where one shape is swapped for another.
    static let swap = CharacterState.Timing.blinkClose + CharacterState.Timing.blinkHold / 2

    enum Timing {
        static let promptBack = 1.7
        static let promptFor = 2.0
        static let promptBeat = 0.4
        static let starryBack = 1.6
        static let starryTwinkle = 0.45
        static let starryFor = 2.5
        static let twirlStart = 0.06
        static let twirlEnd = 0.92
        static let twirlFor = 1.6
        static let duckUp = (start: 0.04, end: 0.16)
        static let duckPeek = (start: 0.8, end: 0.98)
        static let duckTurn = 1.4
        static let duckDown = (start: 1.85, end: 2.2)
        static let duckFor = 2.6
        /// How far out of view it still is while it peeks: the lower half of the eyes.
        static let duckHidden = 0.5
        static let shadesOn = (start: 0.0, end: 0.35)
        static let shadesSlip = (start: 1.2, end: 1.45)
        static let shadesBack = (start: 1.6, end: 1.9)
        static let shadesOff = (start: 2.9, end: 3.2)
        static let shadesFor = 3.4
        /// How deep the nod is.
        static let shadesLow = 8.0
        static let ghostOn = (start: 0.0, end: 0.4)
        static let ghostTurn = 1.0
        static let ghostBoo = (start: 1.6, end: 2.4)
        static let ghostOff = (start: 3.0, end: 3.35)
        static let ghostFor = 3.6
    }

    static func overlay(_ m: CharacterMoments.Moment, at t: Double) -> Overlay {
        typealias T = Timing
        switch m {
        case .prompt:
            let on = t >= swap && t < T.promptBack + swap
            let cursor = Int((t - swap) / T.promptBeat) % 2 == 0
            return Overlay(expression: .idle, dx: 0, dy: 0, openness: blinking(t, [0, T.promptBack]),
                           guise: on ? .prompt(cursor: cursor) : CharacterGuise.none)
        case .starry:
            let on = t >= swap && t < T.starryBack + swap
            let big = Int((t - swap) / T.starryTwinkle) % 2 == 0
            return Overlay(expression: t < T.starryBack + swap ? .wide : .happy, dx: 0, dy: 0,
                           openness: blinking(t, [0, T.starryBack]), squash: t < 0.12 ? 0.5 : 0,
                           guise: on ? .stars(radius: big ? CharacterGuise.starRadius : 10.5) : CharacterGuise.none)
        case .twirl:
            // Once round itself, and a moment to find the front.
            return Overlay(expression: t < T.twirlEnd ? .round : .happy, dx: 0, dy: t < T.twirlEnd ? -6 : 0,
                           squash: t < T.twirlStart ? 0.5 : t < T.twirlEnd - 0.1 ? -0.15 : t < T.twirlEnd + 0.06 ? 0.4 : 0,
                           turn: ease(t, T.twirlStart, T.twirlEnd))
        case .duck:
            // Up out of reach at once; then half of it comes back to see who is there.
            let hidden = ease(t, T.duckUp.start, T.duckUp.end)
                - (1 - T.duckHidden) * ease(t, T.duckPeek.start, T.duckPeek.end)
                - T.duckHidden * ease(t, T.duckDown.start, T.duckDown.end)
            let dx: Double = t < T.duckPeek.start || t >= T.duckDown.start ? 0 : t < T.duckTurn ? -8 : 8
            return Overlay(expression: t < T.duckPeek.start ? .wide : t < T.duckDown.end ? .suspicious : .idle,
                           dx: dx, dy: 0, openness: blinking(t, [T.duckDown.end + 0.05]), slide: hidden)
        case .shades:
            let low = ease(t, T.shadesSlip.start, T.shadesSlip.end) - ease(t, T.shadesBack.start, T.shadesBack.end)
            let y = away(on: T.shadesOn, off: T.shadesOff, t) + T.shadesLow * low
            // Cool about it: one slow nod.
            return Overlay(expression: .idle, dx: 0, dy: 0, guise: .shades(y: y))
        case .ghost:
            // Under a sheet, very quiet; and then.
            let boo = t >= T.ghostBoo.start && t < T.ghostBoo.end
            let y = away(on: T.ghostOn, off: T.ghostOff, t) - (boo ? 3 : 0)
            return Overlay(expression: boo ? .wide : .idle,
                           dx: boo || t < T.ghostOn.end || t > T.ghostBoo.end ? 0 : t < T.ghostTurn ? -3 : 3,
                           dy: boo ? 6 : 0, guise: .ghost(y: y, mouth: boo))
        default:
            return Overlay()
        }
    }

    static func length(_ m: CharacterMoments.Moment) -> Double {
        switch m {
        case .prompt: return Timing.promptFor
        case .starry: return Timing.starryFor
        case .twirl: return Timing.twirlFor
        case .duck: return Timing.duckFor
        case .shades: return Timing.shadesFor
        case .ghost: return Timing.ghostFor
        default: return 0
        }
    }

    /// When the scene next has to be drawn, `t` seconds in: a frame on while something
    /// in it moves, else its next change, else its end.
    static func next(_ m: CharacterMoments.Moment, after t: Double) -> Double {
        typealias T = Timing
        var moving: [(start: Double, end: Double)] = []
        var keys: [Double] = []
        func blinks(_ at: Double...) { for b in at { moving.append((b, b + blink)); keys.append(b + swap) } }
        func beats(_ every: Double, until: Double) { keys += stride(from: swap + every, to: until, by: every) }
        switch m {
        case .prompt: blinks(0, T.promptBack); beats(T.promptBeat, until: T.promptBack)
        case .starry: blinks(0, T.starryBack); beats(T.starryTwinkle, until: T.starryBack); keys.append(0.12)
        case .twirl: moving = [(T.twirlStart, T.twirlEnd)]; keys = [T.twirlEnd + 0.06]
        case .duck:
            moving = [T.duckUp, T.duckPeek, T.duckDown]; keys = [T.duckTurn]; blinks(T.duckDown.end + 0.05)
        case .shades: moving = [T.shadesOn, T.shadesSlip, T.shadesBack, T.shadesOff]
        case .ghost: moving = [T.ghostOn, T.ghostOff]; keys = [T.ghostTurn, T.ghostBoo.start, T.ghostBoo.end]
        default: break
        }
        let due = (keys + moving.flatMap { [$0.start, $0.end] } + [length(m)]).filter { $0 > t + 1e-6 }.min() ?? length(m)
        let runs = moving.contains { t >= $0.start - 1e-6 && t < $0.end - 1e-6 }
        return runs ? min(due, t + CharacterState.Timing.frameStep) : due
    }

    // MARK: - Curves

    /// 0 before `a`, 1 after `b`, eased between.
    static func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let k = max(0, min(1, (t - a) / (b - a)))
        return k * k * (3 - 2 * k)
    }

    /// Something that comes down from above the top edge, stays, and goes back up.
    private static func away(on: (start: Double, end: Double), off: (start: Double, end: Double), _ t: Double) -> Double {
        CharacterGuise.away * (1 - ease(t, on.start, on.end) + ease(t, off.start, off.end))
    }

    private static func blinking(_ t: Double, _ starts: [Double]) -> Double? {
        for s in starts where t >= s && t < s + blink {
            return CharacterState.blinkOpenness(elapsed: t - s, reduceMotion: false)
        }
        return nil
    }
}

import Foundation

/// The conductor: the character in a slim band at the top of the open island, its
/// eyes pointing at what matters in the rows under it. This is the whole of what it
/// decides, as pure functions — which row it looks at, what face a thing that just
/// happened gets, and how tall the band is — so every answer can be tested with a
/// clock in hand. `IslandController+Conductor` feeds it; `CharacterDriver` runs the
/// face (`CharacterState.conduct`); `CharacterArt` draws it like the resting eyes.
///
/// It reacts, never acts: every input is something that already happened in the rows,
/// and its only output is where the eyes look and what face they make. The gaze is
/// information — a request waiting on the person beats everything else.
enum ConductorGaze {
    // MARK: - The band

    /// The band is the resting pill's own height, so the eyes sit exactly where they
    /// were in the pill when the panel opens out of it: the same place, the same size.
    static let bandHeight: CGFloat = CharacterArt.islandCanvas.height
    /// The gap from the band to the first row, in place of the open panel's usual top
    /// inset.
    static let rowsGap: CGFloat = 2
    /// The open panel's top inset without the band.
    static let plainInset: CGFloat = 10

    /// What the band adds to the open panel's height.
    static var extraHeight: CGFloat { bandHeight + rowsGap - plainInset }

    /// The rows' top inset and the band's height: with the band, or without.
    static func layout(header: Bool) -> (band: CGFloat, inset: CGFloat) {
        header ? (bandHeight, rowsGap) : (0, plainInset)
    }

    /// The content's top inset in each mode. The resting pill has none: its mark and
    /// words sit on the pill's own centre line, and 1.75.0 pushed them 10 pt down and
    /// out of the pill by giving it the open panel's inset.
    static func topInset(expanded: Bool, header: Bool) -> CGFloat {
        expanded ? layout(header: header).inset : 0
    }

    /// Whether the open panel shows the band: the notch island (never an edge, which
    /// keeps its dot and its cards), not while a game or the Office has the panel,
    /// and only while the person has it switched on.
    static func shows(edge: Bool, game: Bool, enabled: Bool) -> Bool {
        !edge && !game && enabled
    }

    /// Settings ▸ General: the character in the open island. On by default.
    enum Prefs {
        static let key = "conductorEnabled"
        static var enabled: Bool {
            get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
            set { UserDefaults.standard.set(newValue, forKey: key) }
        }
    }

    // MARK: - What happened

    /// Something that just happened in the open island's rows.
    enum Cue: Equatable {
        /// A session went from quiet to working.
        case started(String)
        /// A session of an agent with a face of its own (`greeting`) came in, working.
        case arrived(String, CharacterGuise)
        /// A session started waiting on the person.
        case waiting(String)
        /// The request that came reaches far (`BlastRadius`, high).
        case farReaching(String)
        /// A turn finished well.
        case finished(String)
        /// A turn failed.
        case failed(String)
        /// A tripwire fired or a decoy was touched; the session, when it is known.
        case tripped(String?)
    }

    /// The face a cue gets: a few expressions in a row, each held a while, the eyes on
    /// the cue's row meanwhile, and a nod once they are there.
    struct Reaction: Equatable {
        struct Step: Equatable {
            var expression: CharacterExpression?
            var length: Double
        }
        var steps: [Step]
        var row: String?
        var nod: Bool = false
        /// One reaction at a time: a new one replaces a running one only at the same
        /// priority or higher.
        var priority: Int
        /// What the eyes are for the first of it.
        var guise: CharacterGuise = .none

        var length: Double { steps.reduce(0) { $0 + $1.length } }

        /// The face `elapsed` seconds in, or nil once it is over (or between faces).
        func expression(at elapsed: Double) -> CharacterExpression? {
            guard elapsed >= 0 else { return nil }
            var t = 0.0
            for s in steps {
                if elapsed < t + s.length { return s.expression }
                t += s.length
            }
            return nil
        }

        /// The next instant, in seconds from its start, the face changes by itself.
        func nextChange(after elapsed: Double) -> Double? {
            var t = 0.0
            for s in steps {
                t += s.length
                if t > elapsed + 1e-9 { return t }
            }
            return nil
        }
    }

    /// The agents whose own face the eyes can put on: Codex's is a prompt, Gemini's a
    /// star. Nil for everybody else, who gets the widened eyes.
    static func greeting(_ agentID: String) -> CharacterGuise? {
        switch agentID {
        case "codex": return .prompt(cursor: true)
        case "gemini": return .stars(radius: CharacterGuise.starRadius)
        default: return nil
        }
    }

    /// When the nod comes, once the eyes have reached the row.
    static let nodAfter = 0.26

    /// Situation to face. Short on purpose — the longest is under two seconds and a
    /// "!" stays under one: the request's own amber row is the signal, not the face.
    static func reaction(for cue: Cue) -> Reaction {
        switch cue {
        case .started(let id):
            // Attentive: the eyes widen a little toward the row that just began.
            return Reaction(steps: [.init(expression: .curious, length: 0.6)], row: id, priority: 1)
        case .arrived(let id, let guise):
            // Greeted in its own way: the eyes are its face, then on its row.
            return Reaction(steps: [.init(expression: .wide, length: 1.3)], row: id, priority: 1, guise: guise)
        case .finished(let id):
            // A glance at the row and a small nod.
            return Reaction(steps: [.init(expression: nil, length: 1.0)], row: id, nod: true, priority: 2)
        case .failed(let id):
            return Reaction(steps: [.init(expression: .oops, length: 0.9)], row: id, priority: 3)
        case .waiting(let id):
            return Reaction(steps: [.init(expression: .alertWiden, length: 0.2),
                                    .init(expression: .alertBang, length: 0.5)], row: id, priority: 4)
        case .farReaching(let id):
            // The same "!", and then it does not take its eyes off it: read this one.
            return Reaction(steps: [.init(expression: .alertWiden, length: 0.2),
                                    .init(expression: .alertBang, length: 0.5),
                                    .init(expression: .suspicious, length: 1.2)], row: id, priority: 4)
        case .tripped(let id):
            // Startled, then a hard look at whoever set it off.
            return Reaction(steps: [.init(expression: .wide, length: 0.35),
                                    .init(expression: .suspicious, length: 1.2)], row: id, priority: 5)
        }
    }

    /// Whether `next` may take the face from `current`, `elapsed` seconds into it.
    static func replaces(_ next: Reaction, _ current: Reaction?, elapsed: Double) -> Bool {
        guard let current, elapsed < current.length else { return true }
        return next.priority >= current.priority
    }

    /// What changed between two looks at the rows, oldest concern first. A session
    /// that was not there before only counts as starting or waiting — a finish needs
    /// a turn seen running.
    static func cues(from old: [String: Session.State], to new: [(id: String, state: Session.State)]) -> [Cue] {
        var out: [Cue] = []
        for (id, state) in new {
            let was = old[id]
            guard was != state else { continue }
            if state.waitsOnHuman, was?.waitsOnHuman != true {
                out.append(.waiting(id))
            } else if state.isWorking, !(was?.isWorking ?? false), !(was?.waitsOnHuman ?? false) {
                out.append(.started(id))
            } else if state == .error, was != nil {
                out.append(.failed(id))
            } else if state == .done, let was, was.isWorking || was.waitsOnHuman {
                out.append(.finished(id))
            }
        }
        return out
    }

    // MARK: - Where it looks

    enum Why: Equatable { case waiting, reaction, hovered, busy }

    struct Aim: Equatable {
        var row: String
        var why: Why
    }

    /// Which row the eyes are on: the first request waiting on the person beats
    /// everything; then a reaction still playing; then the row under the pointer;
    /// then, with several agents busy, the one being glanced at. Nil is idle life.
    static func aim(rows: [(id: String, state: Session.State)], hovered: String?,
                    reaction: String?, darting: String?) -> Aim? {
        let ids = Set(rows.map(\.id))
        if let w = rows.first(where: { $0.state.waitsOnHuman }) { return Aim(row: w.id, why: .waiting) }
        if let r = reaction, ids.contains(r) { return Aim(row: r, why: .reaction) }
        if let h = hovered, ids.contains(h) { return Aim(row: h, why: .hovered) }
        if let d = darting, ids.contains(d) { return Aim(row: d, why: .busy) }
        return nil
    }

    /// With this many agents working at once, the eyes go from one to the next now
    /// and then, rather than sit still over a busy panel.
    static let busyAt = 3
    /// Seconds between darts, and how long each look lasts.
    static let dartEvery = 6.0
    static let dartFor = 0.9

    /// The working row the `beat`th dart looks at, or nil when too few are busy.
    static func dart(working: [String], beat: Int) -> String? {
        guard working.count >= busyAt else { return nil }
        return working[((beat % working.count) + working.count) % working.count]
    }

    /// How far the eyes reach for a target this far off, in the panel's points: each
    /// axis in -1…1, +y up. The width and depth a target needs for a full reach are
    /// the panel's half-width and a few rows down, so the first row and the fourth
    /// read as different looks.
    static let reachX: Double = 200
    static let reachY: Double = 90

    static func direction(from eyes: CGPoint, to target: CGPoint) -> (x: Double, y: Double) {
        let dx = Double(target.x - eyes.x) / reachX
        let dy = Double(target.y - eyes.y) / reachY
        return (max(-1, min(1, dx)), max(-1, min(1, dy)))
    }
}

import Cocoa
import Testing
@testable import AgentBar

/// The character's scenes: which thing that happened gives which, what wins, how rarely
/// they come, that they stay inside the mark's own size and leave nothing running.
@Suite struct CharacterScenesTests {
    typealias Moment = CharacterMoments.Moment
    typealias T = CharacterState.Timing
    static let scenes: [Moment] = [.duck, .twirl, .prompt, .starry, .shades, .ghost]

    private func fresh(reduceMotion: Bool = false) -> CharacterState {
        CharacterState(now: 0, reduceMotion: reduceMotion, seed: 5)
    }

    private var prague: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Prague")!
        return c
    }
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date {
        prague.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    // MARK: - What gives which

    @Test func aTripwireThatStoppedEveryoneDucksOneThatRefusedACallSquints() {
        #expect(CharacterCues.moments(forEventKinds: ["trip"], stopped: true) == [.duck])
        #expect(CharacterCues.moments(forEventKinds: ["trip"]) == [.suspicious])
        #expect(CharacterCues.moments(forEventKinds: ["stop"], stopped: false).isEmpty)
    }

    @Test func aLongCleanRunLandsWithStars() {
        let start = date(2026, 12, 22, 10)   // a Tuesday
        var l = CharacterCues.Landings()
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        do { let m = l.activity(.working, at: at(0), calendar: prague); #expect(m == nil) }
        // A request answered on the way is the same run.
        _ = l.activity(.waiting, at: at(5), calendar: prague)
        _ = l.activity(.working, at: at(6), calendar: prague)
        do { let m = l.activity(.idle, at: at(16), calendar: prague); #expect(m == .starry) }
        // Short: nothing more than the ordinary landing.
        _ = l.activity(.working, at: at(20), calendar: prague)
        do { let m = l.activity(.idle, at: at(22), calendar: prague); #expect(m == nil) }
        // Failed on the way: nothing.
        _ = l.activity(.working, at: at(30), calendar: prague)
        _ = l.activity(.failed, at: at(60), calendar: prague)
        do { let m = l.activity(.idle, at: at(61), calendar: prague); #expect(m == nil) }
    }

    @Test func theDaysScenesComeAtALandingOnceThatDay() {
        func landing(_ l: inout CharacterCues.Landings, _ at: Date) -> Moment? {
            _ = l.activity(.working, at: at.addingTimeInterval(-60), calendar: prague)
            return l.activity(.idle, at: at, calendar: prague)
        }
        var l = CharacterCues.Landings()
        let friday = date(2026, 12, 18, 17)
        do { let m = landing(&l, date(2026, 12, 18, 11)); #expect(m == nil) }
        do { let m = landing(&l, friday); #expect(m == .shades) }
        // It could not play: still owed.
        do { let m = landing(&l, friday.addingTimeInterval(600)); #expect(m == .shades) }
        l.took(.shades, at: friday.addingTimeInterval(600), calendar: prague)
        do { let m = landing(&l, friday.addingTimeInterval(1200)); #expect(m == nil) }
        do { let m = landing(&l, date(2026, 12, 25, 17)); #expect(m == .shades) }
        do { let m = landing(&l, date(2026, 10, 31, 12)); #expect(m == .ghost) }
    }

    @Test func theRowsGreetAndTheFarRequestIsWatched() {
        #expect(ConductorGaze.greeting("codex") == .prompt(cursor: true))
        #expect(ConductorGaze.greeting("gemini") == .stars(radius: CharacterGuise.starRadius))
        #expect(ConductorGaze.greeting("claude") == nil)
        let r = ConductorGaze.reaction(for: .arrived("a", .prompt(cursor: true)))
        #expect(r.row == "a" && r.guise == .prompt(cursor: true) && r.length <= 2)
        let far = ConductorGaze.reaction(for: .farReaching("a"))
        #expect(far.expression(at: 0.4) == .alertBang && far.expression(at: 1) == .suspicious)
        #expect(far.length <= 2 && far.priority == ConductorGaze.reaction(for: .waiting("a")).priority)
        // A request takes the face from a greeting; a greeting never from a request.
        #expect(ConductorGaze.replaces(far, r, elapsed: 0.1))
        #expect(!ConductorGaze.replaces(r, far, elapsed: 0.1))
    }

    @Test func aGreetingComesAndGoesInABlink() {
        var c = CharacterState(now: 0, activity: .working, seed: 7)
        c.summon(now: 0)
        c.advance(to: 1)
        c.conduct(look: (-1, -0.3), expression: .wide, guise: .prompt(cursor: true), now: 1)
        #expect(c.pose(at: 1.02)?.guise == CharacterGuise.none)
        let shut = 1 + CharacterScenes.swap
        c.advance(to: shut + 0.001)
        #expect(c.pose(at: shut + 0.001)?.guise == .prompt(cursor: true))
        #expect((c.pose(at: shut + 0.001)?.openness ?? 1) < 0.2)
        c.conduct(look: nil, expression: nil, now: 2.3)
        c.advance(to: 3)
        #expect(c.pose(at: 3)?.guise == CharacterGuise.none)
    }

    // MARK: - What wins

    @Test func anAgentOrARequestCutsEverySceneShortAtOnce() {
        for m in Self.scenes {
            for a in [CharacterState.Activity.waiting, .working] {
                var c = fresh()
                do { let ok = c.cue(m, now: 1); #expect(ok) }
                c.activity(a, now: 1.6)
                let p = c.pose(at: 1.6)
                #expect(p?.guise == CharacterGuise.none && p?.turn == 0, "\(m)")
                #expect(p?.expression == (a == .waiting ? .alertWiden : .round), "\(m)")
                #expect(c.moments.current == nil)
            }
        }
    }

    @Test func overTheRowsARequestCutsItShortAndNothingStartsWhileItWaits() {
        for m in Self.scenes {
            var c = CharacterState(now: 0, activity: .working, seed: 7)
            c.summon(now: 0)
            c.advance(to: 1)
            c.cue(m, now: 1)
            c.asked(true, now: 1.6)
            c.conduct(look: (-1, -1), expression: .alertWiden, now: 1.6)
            #expect(c.expression(at: 1.61) == .alertWiden, "\(m)")
            #expect(c.pose(at: 1.61)?.guise == CharacterGuise.none && c.pose(at: 1.61)?.slide == 0)
            c.cue(.proud, now: 2)
            #expect(c.moments.current == nil)
        }
    }

    @Test func afterATripwireItLooksOutOnceTheStopIsLifted() {
        // The stop first, then the news of the tripwire; and the other way round.
        for stopFirst in [true, false] {
            var c = fresh()
            if !stopFirst { c.activity(.working, now: 0.5); c.cue(.duck, now: 1); c.activity(.idle, now: 1.1) }
            c.paused(true, now: 1.2)
            if stopFirst { c.cue(.duck, now: 2) }
            c.advance(to: 60)
            #expect(c.expression(at: 60) == .onHold)
            c.paused(false, now: 60)
            #expect(c.moments.current?.moment == .duck, "stopFirst \(stopFirst)")
        }
    }

    @Test func theTripwireTakesTheOnePlaceInTheQueue() {
        var c = fresh()
        c.activity(.working, now: 1)
        c.advance(to: 3)
        c.cue(.starry, now: 3)
        do { let ok = c.cue(.duck, now: 3); #expect(ok) }
        #expect(c.moments.pending == .duck)
    }

    @Test func theStarsAreTheLandingAndAStaleOneIsDropped() {
        var c = fresh()
        c.activity(.working, now: 1)
        c.advance(to: 1000)
        c.cue(.starry, now: 1000)
        c.activity(.idle, now: 1000)
        let landed = 1000 + T.settle + T.arriveSlide
        c.advance(to: landed + 0.01)
        c.advance(to: landed + 0.3)
        #expect(c.moments.current?.moment == .starry)
        #expect(c.pose(at: landed + 0.3)?.guise == .stars(radius: CharacterGuise.starRadius))

        // An agent started again before it was down; that landing is long past.
        var s = fresh()
        s.activity(.working, now: 1)
        s.cue(.starry, now: 1000)
        s.activity(.idle, now: 1000)
        s.activity(.working, now: 1001)
        s.activity(.idle, now: 1400)
        s.advance(to: 1400 + T.settle + T.arriveSlide + 0.01)
        #expect(s.expression(at: 1400 + T.settle + T.arriveSlide + 0.01) == .happy)
        #expect(s.moments.current == nil && s.moments.pending == nil)
    }

    // MARK: - How rarely

    @Test func quietBetweenPlayfulScenes() {
        typealias M = CharacterMoments.Timing
        var c = fresh()
        do { let ok = c.cue(.twirl, now: 1); #expect(ok) }
        do { let ok = c.cue(.prompt, now: 100); #expect(!ok) }
        do { let ok = c.cue(.prompt, now: 2 + M.quiet); #expect(ok) }
        // News is not held back by it.
        do { let ok = c.cue(.duck, now: 10 + M.quiet); #expect(ok) }
        do { let ok = c.cue(.starry, now: 1000); #expect(ok) }
        do { let ok = c.cue(.starry, now: 1000 + M.starryRest - 1); #expect(!ok) }
        do { let ok = c.cue(.starry, now: 1000 + M.starryRest + 1); #expect(ok) }
    }

    @Test func lowPowerModeTakesItEasy() {
        var c = fresh()
        c.saving(true, now: 1)
        #expect(c.pose(at: 1.1)?.lid == .heavy)
        for m in CharacterMoments.playful { let ok = c.cue(m, now: 2); #expect(!ok) }
        // No looking about, and awake wins over it.
        var now = 2.0
        while now < 300 {
            c.advance(to: now)
            #expect(c.pose(at: now)?.dx == 0)
            now = max(c.nextWake(after: now) ?? 300, now + 0.001)
        }
        c.caffeinated(true, now: 300)
        #expect(c.pose(at: 301)?.lid == .open)
    }

    // MARK: - Cost and size

    @Test func aSceneEndsWhereItBeganAndLeavesNothingRunning() {
        for m in Self.scenes {
            var c = CharacterMotion(state: fresh(), now: 0)
            _ = c.frame(at: 0)
            c.state.cue(m, now: 1)
            var now = 1.0, frames = 0
            while let next = c.nextWake(after: now), next < 1 + CharacterMoments.length(m) + 1.2, frames < 500 {
                now = next
                _ = c.frame(at: now)
                frames += 1
            }
            #expect(c.settled && c.nextWake(after: now)! - now > 0.5, "\(m)")
            // Not a frame more than 30 a second while it moves.
            #expect(Double(frames) <= (CharacterMoments.length(m) + 1.2) * 31, "\(m): \(frames)")
            let f = c.frame(at: now)!
            #expect(f.guise == CharacterGuise.none && f.turn == 0 && f.slide == 0 && f.face == .idle, "\(m)")
        }
    }

    @Test func reduceMotionIsOneBlinkAndThePlainFace() {
        for m in Self.scenes {
            var c = fresh(reduceMotion: true)
            c.cue(m, now: 1)
            let p = c.pose(at: 1.05)!
            #expect(p.guise == CharacterGuise.none && p.slide == 0 && p.turn == 0 && p.openness < 1, "\(m)")
            #expect(abs(c.nextWake(after: 1.05)! - (1 + CharacterMoments.length(m))) < 1e-9, "\(m)")
        }
    }

    /// Every frame of a scene, as the driver would draw it.
    static func frames(_ m: Moment, every step: Double = 1.0 / 30) -> [CharacterFrame] {
        var c = CharacterMotion(state: CharacterState(now: 0, seed: 5), now: 0)
        _ = c.frame(at: 0.9)
        c.state.cue(m, now: 1)
        return stride(from: 1.0, to: 1 + CharacterMoments.length(m), by: step).compactMap { c.frame(at: $0) }
    }

    @Test @MainActor func nothingGrowsTheMark() {
        let menu = CharacterArt.menuBarImage(CharacterFrame()).size
        for m in Self.scenes {
            for f in Self.frames(m, every: 0.1) {
                #expect(CharacterArt.menuBarImage(CharacterArt.menuBarFrame(f)).size == menu)
                #expect(CharacterArt.islandEyes(CharacterArt.islandFrame(f), ink: .lime).size == CharacterArt.islandCanvas)
                #expect(CharacterArt.edgeEyes(CharacterArt.edgeFrame(f), ink: .lime).size == CharacterArt.edgeCanvas)
            }
        }
        // The sheet and the glasses are whole inside the narrowest canvas, the edge dot's.
        let room = CharacterArt.edgeCanvas.width / CharacterArt.edgeScale
        #expect(CharacterArt.ghostSheet(y: 0).boundingBoxOfPath.width <= room)
        #expect(CharacterArt.shades(y: 0).boundingBoxOfPath.width <= room + 4)
    }

    // MARK: - To look at

    /// `AGENTBAR_SHOTS=<folder>`: every scene on every surface, enlarged and at true size.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AGENTBAR_SHOTS"] != nil)) @MainActor func contactSheets() throws {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AGENTBAR_SHOTS"]!)
        let columns = 12
        for (name, zoom) in [("scenes-enlarged", CGFloat(5)), ("scenes-true-size", 1)] {
            for dark in [true, false] {
                let bar = NSColor(white: dark ? 0.13 : 0.93, alpha: 1)
                var rows: [[(NSImage, NSColor)]] = []
                for m in Self.scenes {
                    let all = Self.frames(m)
                    let picked = (0 ..< columns).map { all[min(all.count - 1, Int((Double($0) + 0.5) / Double(columns) * Double(all.count)))] }
                    rows.append(picked.map { (Self.tinted(CharacterArt.menuBarImage(CharacterArt.menuBarFrame($0)), dark ? .white : .black), bar) })
                    if zoom > 1 || dark { rows.append(picked.map { (CharacterArt.menuBarImage(CharacterArt.menuBarFrame($0), color: true), bar) }) }
                    rows.append(picked.map { (CharacterArt.islandEyes(CharacterArt.islandFrame($0), ink: dark ? .white : .lime), .black) })
                    rows.append(picked.map { (CharacterArt.edgeEyes(CharacterArt.edgeFrame($0), ink: dark ? .white : .lime), .black) })
                }
                try Self.sheet(rows, zoom: zoom).write(to: out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    private static func tinted(_ i: NSImage, _ c: NSColor) -> NSImage {
        NSImage(size: i.size, flipped: false) { r in
            i.draw(in: r); c.set(); r.fill(using: .sourceIn); return true
        }
    }

    private static func sheet(_ rows: [[(NSImage, NSColor)]], zoom: CGFloat) throws -> Data {
        let cell = NSSize(width: 34 * zoom, height: 32 * zoom), px: CGFloat = zoom > 1 ? 1 : 2
        let size = NSSize(width: cell.width * CGFloat(rows[0].count), height: cell.height * CGFloat(rows.count))
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * px), pixelsHigh: Int(size.height * px),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .none
        for (y, row) in rows.enumerated() {
            for (x, item) in row.enumerated() {
                let r = NSRect(x: CGFloat(x) * cell.width, y: size.height - CGFloat(y + 1) * cell.height, width: cell.width, height: cell.height)
                item.1.set(); r.fill()
                let s = NSSize(width: item.0.size.width * zoom, height: item.0.size.height * zoom)
                item.0.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
            }
        }
        NSGraphicsContext.current?.flushGraphics()
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}

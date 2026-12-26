import Cocoa

/// Dirt Loop in the island: `DirtScene` draws the ride, the keys give gas, brake and the
/// rider's weight, and its clock runs only while it is played, as `BreakGameView`'s does.
/// The list of tracks and the end of a ride are drawn here, over the same picture.
final class DirtLoopView: NSView, IslandGame {
    static let size = NSSize(width: 432, height: 470)
    /// The part of the title the hills show in.
    private static let window = CGRect(x: 0, y: 236, width: 432, height: 234)

    var game = DirtLoop()
    private(set) var paused = false
    /// The picked row: the tracks, and last the one without an end.
    private(set) var pick: Int
    private(set) var newBest = false
    private(set) var lessons: DirtLessons
    private var scene = DirtScene()
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    private var held: Set<UInt16> = []
    private var recorded = false
    private let defaults: UserDefaults
    /// The ride behind the title.
    private var demo = DirtLoop(), demoScene = DirtScene(), demoRider = DirtRider(showy: true)
    /// Set by tests and pictures; the system's switch otherwise.
    var stillOverride: Bool?

    var onClose: (() -> Void)?
    var onWantsKeys: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pick = DirtLoop.Prefs.next(defaults)
        lessons = DirtLessons(known: DirtLoop.Prefs.known(defaults))
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Dirt Loop: ride a bike over hills against the clock. Up is gas, Down brakes, Left and Right lean, Escape closes.")
        restartDemo()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { Self.size }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isFlipped: Bool { false }

    var score: Int { game.track.endless ? game.metres : game.flips }
    var clockExists: Bool { timer != nil }
    private var still: Bool { stillOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: - The clock

    func resume() {
        paused = false
        last = CACurrentMediaTime()
        needsDisplay = true
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func pause() {
        guard !paused else { return }
        paused = true
        held = []
        game.input = .init()
        stop()
        needsDisplay = true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = now - last
        last = now
        advance(dt: dt)
    }

    /// One frame, for the timer, the tests and the pictures.
    func advance(dt: Double) {
        guard !paused else { return }
        if game.phase == .title {
            if !still { runDemo(dt) }
            return
        }
        if game.phase == .over { return }
        let ev = game.step(dt: dt)
        scene.update(game, ev, dt: dt, still: still)
        if ev.back { scene.place(); scene.update(game, .init(), dt: 0, still: still) }
        if lessons.update(game, dt: dt) { DirtLoop.Prefs.learn(defaults) }
        if ev.finished || (ev.over && game.track.endless), !recorded {
            recorded = true
            newBest = game.record(defaults)
            say(result)
        }
        sound(ev)
        needsDisplay = true
    }

    private func sound(_ ev: DirtLoop.Events) {
        let s = SoundCenter.shared
        if ev.fell { s.playGame(.lost) }
        else if ev.finished { s.playGame(newBest ? .perfect : .roundClear) }
        else if ev.flips > 0 { s.playGame(.token) }
        else if ev.flag { s.playGame(.hit) }
        else if ev.landed > 6 { s.playGame(.thump) }
    }

    private func restartDemo() {
        demo.start(.openIssues)
        demoRider = DirtRider(showy: true)
        demoScene.place()
        demoScene.update(demo, .init(), dt: 0, still: still)
    }

    private func runDemo(_ dt: Double) {
        demo.input = demoRider.input(for: demo)
        let ev = demo.step(dt: dt)
        demoScene.update(demo, ev, dt: dt, still: still)
        if ev.back { demoScene.place() }
        if demo.phase == .over { restartDemo() }
        needsDisplay = true
    }

    // MARK: - Starting

    private static var rows: Int { DirtTrack.all.count + 1 }

    func start(_ row: Int) {
        pick = min(max(row, 0), Self.rows - 1)
        if pick < DirtTrack.all.count { game.start(DirtTrack.all[pick]) } else { game.startEndless(seed: .random(in: 1 ... .max)) }
        begin()
        say("\(game.track.name). Hold Up to ride.")
    }

    private func again() { game.again(seed: .random(in: 1 ... .max)); begin() }

    private func begin() {
        held = []; recorded = false; newBest = false
        scene = DirtScene()
        scene.update(game, .init(), dt: 0, still: still)
        needsDisplay = true
    }

    private func toTracks() {
        game = DirtLoop()
        restartDemo()
        needsDisplay = true
    }

    /// The track after this one; after the last, the list.
    private func next() {
        if game.track.endless { again() } else if pick + 1 < Self.rows { start(pick + 1) } else { toTracks() }
    }

    // MARK: - Keys

    private static let gas: Set<UInt16> = [126, 13], brake: Set<UInt16> = [125, 1]
    private static let back: Set<UInt16> = [123, 0], forward: Set<UInt16> = [124, 2]

    private func applyKeys() {
        game.input.gas = !held.isDisjoint(with: Self.gas)
        game.input.brake = !held.isDisjoint(with: Self.brake)
        game.input.lean = (held.isDisjoint(with: Self.back) ? 0 : 1) - (held.isDisjoint(with: Self.forward) ? 0 : 1)
    }

    override func keyDown(with event: NSEvent) {
        let k = event.keyCode
        if k == 53 { onClose?(); return }                       // Esc
        if paused {
            switch k {
            case 49, 35, 36, 76: onWantsKeys?(); resume()       // Space, P, Return
            case 17: resume(); toTracks()                       // T
            default: break
            }
            return
        }
        switch game.phase {
        case .title:
            switch k {
            case 126, 13: choose(pick - 1)
            case 125, 1: choose(pick + 1)
            case 36, 76, 49: start(pick)
            default:
                if let n = event.characters.flatMap(Int.init), (1...Self.rows).contains(n) { start(n - 1) } else { super.keyDown(with: event) }
            }
        case .over:
            switch k {
            case 36, 76, 49: next()
            case 15: again()                                    // R
            case 17: toTracks()
            default: super.keyDown(with: event)
            }
        default:
            switch k {
            case 35: pause()
            case 15: if !event.isARepeat, !game.track.endless { game.toFlag(); scene.place() }
            case 17: toTracks()
            default:
                guard Self.gas.union(Self.brake).union(Self.back).union(Self.forward).contains(k) else { super.keyDown(with: event); return }
                held.insert(k)
                applyKeys()
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        held.remove(event.keyCode)
        applyKeys()
    }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    private func choose(_ row: Int) {
        pick = min(max(row, 0), Self.rows - 1)
        needsDisplay = true
        say(Self.spoken(pick, defaults))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if closeRect.contains(p) { onClose?(); return }
        onWantsKeys?()
        if paused { resume(); return }
        switch game.phase {
        case .title: if let r = (0..<Self.rows).first(where: { rowRect($0).contains(p) }) { start(r) }
        case .over: if let c = choices.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(p) }) { c.act() }
        default: break
        }
    }

    // MARK: - Drawing

    private static let ink = DirtScene.gray[7], quiet = DirtScene.gray[6], faint = CGColor(gray: 0.5, alpha: 1)
    private var closeRect: NSRect { NSRect(x: Self.size.width - 60, y: 10, width: 48, height: 20) }
    private func rowRect(_ i: Int) -> NSRect { NSRect(x: 8, y: 208 - CGFloat(i) * 26, width: Self.size.width - 16, height: 26) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(.black); ctx.fill(bounds)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 8, cornerHeight: 8, transform: nil)); ctx.clip()
        if game.phase == .title { drawTitle(ctx) } else { drawRide(ctx) }
        if paused {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.6)); ctx.fill(bounds)
            DirtScene.text(ctx, "Paused", at: CGPoint(x: bounds.midX, y: 240), size: 24, bold: true, color: Self.ink, align: 0.5)
            DirtScene.text(ctx, "Click or press Space to go on", at: CGPoint(x: bounds.midX, y: 216), size: 13, color: Self.quiet, align: 0.5)
        }
        ctx.restoreGState()
    }

    private func drawTitle(_ ctx: CGContext) {
        demoScene.draw(demo, in: ctx, Self.window, focus: 0.36, still: still)
        DirtScene.text(ctx, "Dirt Loop", at: CGPoint(x: 18, y: 434), size: 22, bold: true, color: Self.ink)
        DirtScene.text(ctx, "\(DirtLoop.Prefs.allStars(defaults)) of \(DirtTrack.all.count * 3) stars", at: CGPoint(x: bounds.width - 18, y: 436), size: 13, color: Self.quiet, align: 1)
        for i in 0..<Self.rows {
            let r = rowRect(i), y = r.minY + 8, on = i == pick
            if on { DirtScene.round(ctx, r, 7, DirtScene.gray[3]) }
            DirtScene.text(ctx, i < DirtTrack.all.count ? DirtTrack.all[i].name : DirtTrack.infiniteName, at: CGPoint(x: 18, y: y), size: 13, bold: on, color: on ? Self.ink : Self.quiet)
            if i < DirtTrack.all.count {
                let t = DirtTrack.all[i]
                DirtScene.stars(DirtLoop.Prefs.stars(t, defaults), in: ctx, x: 250, mid: r.midY, size: 11)
                DirtScene.text(ctx, DirtLoop.Prefs.best(t, defaults).map(DirtLoop.say) ?? "–", at: CGPoint(x: r.maxX - 10, y: y), size: 13, color: Self.quiet, align: 1)
            } else {
                let m = DirtLoop.Prefs.metres(defaults)
                DirtScene.text(ctx, m > 0 ? "\(m) m" : "–", at: CGPoint(x: r.maxX - 10, y: y), size: 13, color: Self.quiet, align: 1)
            }
        }
        foot(ctx, "Arrows and Return, or a click")
    }

    private func drawRide(_ ctx: CGContext) {
        // The ride stands on a black strip that carries the keys.
        scene.draw(game, in: ctx, CGRect(x: 0, y: 36, width: bounds.width, height: bounds.height - 36), focus: 0.37, still: still)
        DirtScene.board(game, in: ctx, CGRect(x: 18, y: 0, width: bounds.width - 36, height: bounds.height - 14))
        if game.phase == .over { drawEnd(ctx); return }
        if let l = lessons.now, !paused { drawLesson(ctx, l) }
        foot(ctx, game.track.endless ? "P pause    T tracks" : "R back to the flag    P pause    T tracks")
    }

    private func foot(_ ctx: CGContext, _ s: String) {
        DirtScene.text(ctx, s, at: CGPoint(x: 18, y: 16), size: 11, color: Self.faint)
        DirtScene.text(ctx, "Esc close", at: CGPoint(x: bounds.width - 18, y: 16), size: 11, color: Self.faint, align: 1)
    }

    /// A key as it looks on the keyboard, with what it does beside it.
    private func drawLesson(_ ctx: CGContext, _ l: DirtLessons.Lesson) {
        let keys: [(String, String)] = l == .gas ? [("↑", "gas"), ("↓", "brake")] : [("←", "lean back"), ("→", "lean forward")]
        var x: CGFloat = l == .gas ? 130 : 84
        for (key, what) in keys {
            DirtScene.round(ctx, CGRect(x: x, y: 330, width: 28, height: 28), 6, DirtScene.gray[4])
            DirtScene.text(ctx, key, at: CGPoint(x: x + 14, y: 338), size: 15, bold: true, color: Self.ink, align: 0.5)
            x += 36 + DirtScene.text(ctx, what, at: CGPoint(x: x + 36, y: 339), size: 14, color: Self.ink) + 26
        }
    }

    private var result: String {
        let t = game.track.endless ? "\(game.metres) metres" : "\(DirtLoop.say(game.seconds)), \(game.track.stars(game.seconds)) of 3 stars"
        return "\(game.track.name). \(t)\(newBest ? ", a new best" : "")."
    }

    private struct Choice { var title: String, key: String, rect: NSRect, act: () -> Void }
    private var choices: [Choice] {
        let end = game.track.endless
        let all: [(String, String, () -> Void)] = (end ? [] : [("Next track", "Return", { [weak self] in self?.next() })])
            + [(end ? "Ride again" : "Again", end ? "Return" : "R", { [weak self] in self?.again() }), ("Tracks", "T", { [weak self] in self?.toTracks() })]
        return all.enumerated().map { Choice(title: $1.0, key: $1.1, rect: NSRect(x: 106, y: 184 - CGFloat($0) * 24, width: 220, height: 20), act: $1.2) }
    }

    private func drawEnd(_ ctx: CGContext) {
        let r = CGRect(x: 86, y: 116, width: 260, height: 214), end = game.track.endless
        DirtScene.round(ctx, r, 14, CGColor(gray: 0.07, alpha: 1))
        ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.setStrokeColor(CGColor(gray: 0.2, alpha: 1)); ctx.setLineWidth(1); ctx.strokePath()
        DirtScene.text(ctx, game.track.name, at: CGPoint(x: 106, y: 298), size: 13, color: Self.quiet)
        DirtScene.text(ctx, end ? "\(game.metres) m" : DirtLoop.say(game.seconds), at: CGPoint(x: 106, y: 262), size: 30, bold: true, color: Self.ink)
        if !end { DirtScene.stars(game.track.stars(game.seconds), in: ctx, x: 258, mid: 273, size: 18) }
        let best = end ? "\(DirtLoop.Prefs.metres(defaults)) m" : DirtLoop.Prefs.best(game.track, defaults).map(DirtLoop.say) ?? "–"
        DirtScene.text(ctx, ([newBest ? "A new best" : "Best \(best)"] + (game.made.isEmpty ? [] : [game.made])).joined(separator: ", "),
                       at: CGPoint(x: 106, y: 238), size: 13, color: Self.quiet)
        for (i, c) in choices.enumerated() {
            DirtScene.text(ctx, c.title, at: CGPoint(x: c.rect.minX, y: c.rect.minY + 5), size: 14, bold: i == 0, color: i == 0 ? DirtScene.lime : Self.ink)
            DirtScene.text(ctx, c.key, at: CGPoint(x: c.rect.maxX, y: c.rect.minY + 5), size: 12, color: Self.faint, align: 1)
        }
        foot(ctx, "")
    }

    // MARK: - Said aloud

    private static func spoken(_ row: Int, _ d: UserDefaults) -> String {
        guard row < DirtTrack.all.count else {
            let m = DirtLoop.Prefs.metres(d)
            return DirtTrack.infiniteName + (m > 0 ? ", best \(m) metres" : ", a track without an end")
        }
        let t = DirtTrack.all[row]
        guard let b = DirtLoop.Prefs.best(t, d) else { return "\(t.name), not finished yet" }
        return "\(t.name), best \(DirtLoop.say(b)), \(t.stars(b)) of 3 stars"
    }

    private func say(_ s: String) {
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    override func accessibilityValue() -> Any? {
        if paused { return "Paused" }
        switch game.phase {
        case .title: return Self.spoken(pick, defaults)
        case .over: return result
        default: return "\(game.track.name), \(Int(game.progress * 100)) percent"
        }
    }

    /// The rows of the list and the choices at the end, each a button of its own.
    private final class Spot: NSAccessibilityElement {
        var act: (() -> Void)?
        override func accessibilityPerformPress() -> Bool { act?(); return act != nil }
    }
    override func accessibilityChildren() -> [Any]? {
        func spot(_ label: String, _ r: NSRect, _ act: @escaping () -> Void) -> Spot {
            let s = Spot()
            s.setAccessibilityRole(.button); s.setAccessibilityLabel(label); s.setAccessibilityParent(self)
            s.setAccessibilityFrameInParentSpace(r); s.act = act
            return s
        }
        let close = spot("Close", closeRect) { [weak self] in self?.onClose?() }
        switch game.phase {
        case .title: return (0..<Self.rows).map { i in spot(Self.spoken(i, defaults), rowRect(i)) { [weak self] in self?.start(i) } } + [close]
        case .over: return choices.map { spot($0.title, $0.rect, $0.act) } + [close]
        default: return [close]
        }
    }

    // MARK: - Looking at it without a panel

    /// Eight moments: the list, the first lesson, a climb, a flip, a landing, a fall, the
    /// line and the end. `AgentBar --render-dirt-loop out.png`.
    static func renderForVerification(to url: URL) -> Bool {
        let suite = "agentbar-dirt-render-\(getpid())"
        guard let d = UserDefaults(suiteName: suite) else { return false }
        defer { d.removePersistentDomain(forName: suite) }
        func view(_ track: Int?, _ showy: Bool = false, until done: (DirtLoop) -> Bool = { _ in true }) -> DirtLoopView {
            let v = DirtLoopView(defaults: d)
            guard let track else { for _ in 0..<570 { v.advance(dt: 1.0 / 60) }; return v }
            v.start(track)
            v.ride(DirtRider(showy: showy), until: done)
            return v
        }
        let shots = [
            { _ = DirtLoop.Prefs.record(20.51, .firstCommit, d); _ = DirtLoop.Prefs.record(29.2, .openIssues, d); return view(nil) }(),
            view(0) { $0.phase == .ready },
            view(0) { $0.progress > 0.09 },
            view(1, true) { abs($0.turned) > 2.6 },
            view(1, true) { $0.flips > 0 },
            { let v = view(0) { $0.clock > 1 }
              for _ in 0..<600 { if case .fallen(let t) = v.game.phase, t > 0.35 { break }; v.game.input = DirtInput(gas: true, lean: 1); v.advance(dt: 1.0 / 60) }
              return v }(),
            view(0) { if case .finished(let t) = $0.phase { return t > 0.12 }; return false },
            view(1, true) { $0.phase == .over },
        ]
        let gap: CGFloat = 16, cols = 4, rows = 2
        let total = NSSize(width: (size.width + gap) * CGFloat(cols) - gap, height: (size.height + gap) * CGFloat(rows) - gap)
        let image = NSImage(size: total)
        image.lockFocus()
        NSColor(white: 0.25, alpha: 1).setFill()
        NSRect(origin: .zero, size: total).fill()
        for (i, v) in shots.enumerated() {
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            rep.draw(in: NSRect(x: CGFloat(i % cols) * (size.width + gap), y: CGFloat(rows - 1 - i / cols) * (size.height + gap), width: size.width, height: size.height))
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }

    /// Ridden by itself, frame by frame, until `done`.
    func ride(_ rider: DirtRider, until done: (DirtLoop) -> Bool) {
        var rider = rider
        for _ in 0..<12_000 where !done(game) {
            game.input = rider.input(for: game)
            advance(dt: 1.0 / 60)
        }
    }
}

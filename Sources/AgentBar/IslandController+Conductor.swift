import Cocoa

/// The conductor in the open island (`ConductorGaze`): the character's eyes in a slim
/// band over the rows, pointing at what matters in them. This file only feeds it —
/// which rows there are, where they sit, what just happened in them — and puts the band
/// up and down with the panel. It is a picture: the band takes no click (a click on it
/// is a click on the panel's black), opens nothing and answers nothing.
extension IslandController {
    /// What the conductor is in the middle of, for this island.
    struct ConductorRun {
        /// The header's sink is registered with the driver.
        var up = false
        var frame: CharacterFrame?
        /// What each row was last time, for what changed (`ConductorGaze.cues`).
        var seen: [String: Session.State] = [:]
        /// Every session and request seen while the band was up: each is greeted once.
        var known: Set<String> = []
        var reaction: (reaction: ConductorGaze.Reaction, start: Double)?
        var stepWork: DispatchWorkItem?
        var nodWork: DispatchWorkItem?
        var dartTimer: Timer?
        var beat = 0
        var darting: (row: String, until: Double)?
        var hovered: String?
        var pointer: NSPoint?
        /// What was last sent to the driver, so an unchanged aim costs nothing.
        var sent: String?
        /// The panel is folding back into the pill with the band still up, the eyes
        /// travelling to where the pill's mark will be.
        var folding = false
        var foldTurn = 0
    }

    private static var now: Double { CACurrentMediaTime() }
    private var conductorSink: String { "conductor." + placement.rawValue }

    /// Whether this island's open panel carries the band now.
    var conductorWanted: Bool {
        character != nil && !atEdge
            && ConductorGaze.shows(edge: atEdge, game: breakShown, enabled: ConductorGaze.Prefs.enabled)
    }

    // MARK: - Layout

    /// Called by `layout` with the shape it is about to take, before the rows are set.
    /// Returns the rows' top inset.
    func layoutConductor(expanded: Bool, animated: Bool) -> CGFloat {
        let wanted = expanded && conductorWanted
        let travel = animated && !reduceMotion
        if wanted {
            let opening = !conductorRun.up || conductorRun.folding
            // From the pill's eyes: the band starts where the pill's mark was.
            let fromPill = opening && lastLaidMode == .collapsed && characterFrame != nil
            let offset = fromPill ? (pill.markOffsetX ?? 0) : 0
            conductorRun.folding = false
            conductorRun.foldTurn += 1
            pill.alphaValue = 1
            content.setHeader(conductorHeader, height: ConductorGaze.bandHeight)
            if opening {
                if !conductorRun.up { conductorHeader.place(offset: travel ? offset : 0) }
                startConducting()
                if travel { conductorHeader.travel(to: 0, duration: 0.4) } else { conductorHeader.place(offset: 0) }
            }
            return ConductorGaze.topInset(expanded: true, header: true)
        }
        guard conductorRun.up, !conductorRun.folding else {
            if !conductorRun.up { content.setHeader(nil, height: 0) }
            return ConductorGaze.topInset(expanded: expanded, header: false)
        }
        // Closing into a pill that shows the eyes: the band stays up while the panel
        // folds, the eyes travel to the pill's mark, and only then does the pill take
        // the face back — the same face, so nothing jumps.
        if !expanded, travel, characterFrame != nil, !atEdge {
            conductorRun.folding = true
            conductorRun.foldTurn += 1
            let turn = conductorRun.foldTurn
            // The pill under the folding band would show its count beside a pair of
            // eyes that are not its own yet: it comes in when they land.
            pill.alphaValue = 0
            DispatchQueue.main.async { [weak self] in
                guard let self, self.conductorRun.folding, self.conductorRun.foldTurn == turn else { return }
                self.conductorHeader.travel(to: self.pill.markOffsetX ?? 0, duration: Self.closeDuration)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeDuration) { [weak self] in
                guard let self, self.conductorRun.folding, self.conductorRun.foldTurn == turn else { return }
                self.conductorRun.folding = false
                self.content.setHeader(nil, height: 0)
                self.stopConducting()
                self.pill.alphaValue = 1
                if self.mode == .collapsed, self.flash == nil { self.pill.update(mark: self.pillMark) }
            }
            return 0
        }
        content.setHeader(nil, height: 0)
        stopConducting()
        return ConductorGaze.topInset(expanded: expanded, header: false)
    }

    /// The pill keeps its mark to itself while the band is folding into it.
    var conductorHoldsPillMark: Bool { conductorRun.folding }

    // MARK: - Running

    private func startConducting() {
        guard !conductorRun.up, let character else { return }
        conductorRun.up = true
        conductorRun.sent = nil
        conductorRun.reaction = nil
        conductorRun.darting = nil
        // What is on screen as the panel opens is the starting point, not news.
        conductorRun.seen = Dictionary(visibleSessions.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        conductorRun.known.formUnion(visibleSessions.map(\.id) + requests.map(\.identity))
        character.conduct(conductorSink) { [weak self] frame in
            guard let self else { return }
            let snapped = frame.map(CharacterArt.islandFrame)
            guard snapped != self.conductorRun.frame else { return }
            self.conductorRun.frame = snapped
            self.conductorHeader.show(snapped)
        }
        updateDarting()
        DispatchQueue.main.async { [weak self] in self?.conductorAim() }
    }

    func stopConducting() {
        guard conductorRun.up else { return }
        conductorRun.up = false
        conductorRun.folding = false
        pill.alphaValue = 1
        conductorRun.stepWork?.cancel()
        conductorRun.nodWork?.cancel()
        conductorRun.dartTimer?.invalidate()
        conductorRun.dartTimer = nil
        conductorRun.reaction = nil
        conductorRun.darting = nil
        conductorRun.hovered = nil
        conductorRun.pointer = nil
        conductorRun.frame = nil
        character?.conduct(conductorSink, draw: nil)
    }

    /// The character's colour changed: the band draws its current face again.
    func conductorRecolour() {
        conductorHeader.show(conductorRun.frame, force: true)
    }

    // MARK: - What happened

    /// The rows changed (`apply`): anything that just happened gets its face.
    func conductorObserve() {
        guard conductorRun.up else { return }
        let rows = visibleSessions.map { (id: $0.id, state: $0.state) }
        let cues = conductorFarCues() + ConductorGaze.cues(from: conductorRun.seen, to: rows).map(conductorGreeting)
        conductorRun.known.formUnion(rows.map(\.id) + requests.map(\.identity))
        conductorRun.seen = Dictionary(rows.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        // The weightiest thing that happened, one at a time.
        // Of two of the same weight the first: a request known to reach far.
        if let best = cues.map(ConductorGaze.reaction(for:)).max(by: { $0.priority < $1.priority }) {
            react(best)
        }
        updateDarting()
        conductorAim()
    }

    /// A start, as the greeting when it is a session's first and its agent has one.
    private func conductorGreeting(_ cue: ConductorGaze.Cue) -> ConductorGaze.Cue {
        guard case .started(let id) = cue, !conductorRun.known.contains(id),
              let agent = visibleSessions.first(where: { $0.id == id })?.agentID,
              let guise = ConductorGaze.greeting(agent) else { return cue }
        return .arrived(id, guise)
    }

    /// Requests that came since the last look and reach far, on the rows they are in.
    private func conductorFarCues() -> [ConductorGaze.Cue] {
        requests.filter { r in
            !conductorRun.known.contains(r.identity) && visibleSessions.contains { $0.id == r.sessionId }
                && BlastRadius.severity(of: BlastRadius.chips(for: r, cwd: r.cwd)) >= .high
        }.map { .farReaching($0.sessionId) }
    }

    /// A tripwire fired (`EventsIngest`): startled, then a look at the row whose
    /// checkout it was in, when there is one on screen.
    func conductorTripped(tops: [String]) {
        guard conductorRun.up else { return }
        let id = visibleSessions.first { s in
            tops.contains { !$0.isEmpty && (s.cwd == $0 || s.cwd.hasPrefix($0 + "/")) }
        }?.id
        react(ConductorGaze.reaction(for: .tripped(id)))
        conductorAim()
    }

    private func react(_ r: ConductorGaze.Reaction) {
        let now = Self.now
        let elapsed = conductorRun.reaction.map { now - $0.start } ?? 0
        guard ConductorGaze.replaces(r, conductorRun.reaction?.reaction, elapsed: elapsed) else { return }
        conductorRun.reaction = (r, now)
        conductorRun.nodWork?.cancel()
        if r.nod {
            let work = DispatchWorkItem { [weak self] in self?.character?.nod() }
            conductorRun.nodWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + ConductorGaze.nodAfter, execute: work)
        }
        scheduleReactionStep()
    }

    /// One wake at the reaction's next change of face, the last at its end.
    private func scheduleReactionStep() {
        conductorRun.stepWork?.cancel()
        guard let running = conductorRun.reaction else { return }
        let elapsed = Self.now - running.start
        guard let next = running.reaction.nextChange(after: elapsed) else {
            conductorRun.reaction = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let r = self.conductorRun.reaction, Self.now - r.start >= r.reaction.length - 1e-3 {
                self.conductorRun.reaction = nil
            }
            self.conductorAim()
            self.scheduleReactionStep()
        }
        conductorRun.stepWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, next - elapsed), execute: work)
    }

    /// Several agents busy and nothing waiting: now and then a look along the rows.
    /// A one-shot every few seconds, only while that is so; never under Reduce Motion.
    private func updateDarting() {
        let working = visibleSessions.filter { $0.state.isWorking }.map(\.id)
        let busy = conductorRun.up && !reduceMotion && working.count >= ConductorGaze.busyAt
            && !visibleSessions.contains { $0.state.waitsOnHuman }
        if !busy {
            conductorRun.dartTimer?.invalidate()
            conductorRun.dartTimer = nil
            conductorRun.darting = nil
            return
        }
        guard conductorRun.dartTimer == nil else { return }
        let timer = Timer(timeInterval: ConductorGaze.dartEvery, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.conductorRun.dartTimer = nil
            let working = self.visibleSessions.filter { $0.state.isWorking }.map(\.id)
            if let id = ConductorGaze.dart(working: working, beat: self.conductorRun.beat) {
                self.conductorRun.beat += 1
                self.conductorRun.darting = (id, Self.now + ConductorGaze.dartFor)
                self.conductorAim()
                DispatchQueue.main.asyncAfter(deadline: .now() + ConductorGaze.dartFor + 0.01) { [weak self] in
                    self?.conductorAim()
                }
            }
            self.updateDarting()
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        conductorRun.dartTimer = timer
    }

    // MARK: - Where it looks

    /// The pointer poll's share: which row the pointer is over.
    func conductorPointer(_ mouse: NSPoint) {
        guard conductorRun.up, mode == .expanded, !conductorRun.folding else { return }
        let local = content.convert(panel.convertPoint(fromScreen: mouse), from: nil)
        let over = content.bounds.contains(local) ? sessionRow(at: local) : nil
        conductorRun.hovered = over
        conductorRun.pointer = over == nil ? nil : local
        conductorAim()
    }

    /// Works out the aim and the face and hands them to the driver when they changed.
    func conductorAim() {
        guard conductorRun.up, let character else { return }
        let now = Self.now
        if let d = conductorRun.darting, now >= d.until { conductorRun.darting = nil }
        let reaction = conductorRun.reaction.flatMap { now - $0.start < $0.reaction.length ? $0 : nil }
        let rows = visibleSessions.prefix(Self.maxRows).map { (id: $0.id, state: $0.state) }
        let aim = ConductorGaze.aim(rows: Array(rows), hovered: conductorRun.hovered,
                                    reaction: reaction?.reaction.row, darting: conductorRun.darting?.row)
        let expression = reaction.flatMap { $0.reaction.expression(at: now - $0.start) }
        var look: (x: Double, y: Double)?
        if let aim, let target = target(of: aim) {
            look = ConductorGaze.direction(from: conductorHeader.eyesCentre(in: content), to: target)
        }
        // Rounded to what reads as a different look, so a still pointer sends nothing.
        let where_ = look.map { "\(Int(($0.x * 12).rounded())),\(Int(($0.y * 12).rounded()))" } ?? "-"
        // Nobody is greeted while somebody waits.
        let guise = aim?.why == .waiting ? .none : reaction?.reaction.guise ?? .none
        let sent = "\(where_)|\(String(describing: expression))|\(guise)"
        guard sent != conductorRun.sent else { return }
        conductorRun.sent = sent
        character.aim(look, expression: expression, guise: guise)
    }

    /// The point on the panel the eyes go to for a row: where the pointer is along a
    /// hovered row, the agent's mark on any other.
    private func target(of aim: ConductorGaze.Aim) -> NSPoint? {
        guard let row = content.rows.first(where: { $0.identifier == IslandContentView.rowID(aim.row) })
                as? IslandRowView else { return nil }
        let frame = row.convert(row.bounds, to: content)
        if aim.why == .hovered, let pointer = conductorRun.pointer { return NSPoint(x: pointer.x, y: frame.midY) }
        let mark = row.mascot
        return mark.convert(NSPoint(x: mark.bounds.midX, y: mark.bounds.midY), to: content)
    }

    private func sessionRow(at local: NSPoint) -> String? {
        for v in content.rows {
            guard let id = v.identifier?.rawValue, id.hasPrefix("session.") else { continue }
            if v.convert(v.bounds, to: content).contains(local) { return String(id.dropFirst("session.".count)) }
        }
        return nil
    }
}

/// The band itself: the eyes, drawn by `CharacterArt` exactly as the resting pill draws
/// them, on the panel's black. Nothing else — no rule, no tint, no label.
final class ConductorHeaderView: NSView {
    private let eyes = NSImageView()
    private var centreX: NSLayoutConstraint!
    private var frameShown: CharacterFrame?

    override init(frame: NSRect) {
        super.init(frame: frame)
        eyes.imageScaling = .scaleNone
        eyes.translatesAutoresizingMaskIntoConstraints = false
        addSubview(eyes)
        centreX = eyes.centerXAnchor.constraint(equalTo: centerXAnchor)
        NSLayoutConstraint.activate([
            centreX,
            eyes.centerYAnchor.constraint(equalTo: centerYAnchor),
            eyes.widthAnchor.constraint(equalToConstant: CharacterArt.islandCanvas.width),
            eyes.heightAnchor.constraint(equalToConstant: CharacterArt.islandCanvas.height),
        ])
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A picture: the click goes to the panel under it, as on any of its black.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ frame: CharacterFrame?, force: Bool = false) {
        guard force || frame != frameShown else { return }
        frameShown = frame
        eyes.image = frame.map { CharacterArt.islandEyes($0) }
    }

    /// Where the eyes sit across the band, from its centre.
    func place(offset: CGFloat) {
        centreX.constant = offset
        needsLayout = true
    }

    func travel(to offset: CGFloat, duration: TimeInterval) {
        guard centreX.constant != offset else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            ctx.allowsImplicitAnimation = true
            centreX.animator().constant = offset
        }
    }

    /// The eyes' resting centre in `view`'s coordinates: where the gaze is measured from.
    func eyesCentre(in view: NSView) -> NSPoint {
        guard window != nil else {
            return NSPoint(x: view.bounds.midX, y: view.bounds.maxY - ConductorGaze.bandHeight / 2)
        }
        return convert(NSPoint(x: bounds.midX + centreX.constant, y: bounds.midY), to: view)
    }
}

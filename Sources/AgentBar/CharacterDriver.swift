import Cocoa

/// Runs the character (`CharacterMotion`: its behaviour and its springs) for the surfaces that show it: the menu bar item
/// and the island under the notch. Like `MascotDriver` it is surface-agnostic — it
/// publishes a pose, or nil to hand the mark back to the agents' mascot, to any
/// number of named sinks, and each surface draws it its own way (`CharacterArt`).
///
/// It costs nothing it does not have to. There is no frame loop at rest: one one-shot
/// timer waits for the next scheduled event (a blink, a glance, the lids coming down),
/// and frames are stepped at 30 fps only while something is moving — a curve running, or
/// a spring not yet settled. The pointer is
/// read with `NSEvent.mouseLocation` — no event monitor, nothing to ask permission
/// for — twice a second, ten times while it is near the top of the screen, and only
/// while the character is on screen. Nothing runs while the display sleeps, the
/// screen is locked, or no surface showing it is up.
///
/// The open island's header (`ConductorGaze`) runs a second copy of the same motion,
/// started from the resting face, on the same terms: frames only while it moves,
/// nothing while no header is up or nobody could see it.
///
/// It draws, and that is all: it takes no click, opens nothing and answers nothing.
final class CharacterDriver {
    typealias Sink = (CharacterFrame?) -> Void

    private struct Surface {
        /// Whether the surface is on screen and would show the character now.
        let shown: () -> Bool
        /// Where the eyes are on screen, for the pointer to be measured from.
        let anchor: () -> NSPoint?
        let draw: Sink
    }

    private var surfaces: [String: Surface] = [:]
    private var motion: CharacterMotion
    private var published: CharacterFrame??
    private let wake = Wake()
    /// The conductor (`ConductorGaze`): the same face in the open island's header,
    /// run as a second copy of the motion so it can stay while agents work, when the
    /// resting face has handed the mark over. Nil while no header is up.
    private var conductor: CharacterMotion?
    private var headers: [String: Sink] = [:]
    private var conductorPublished: CharacterFrame??
    private let conductorWake = Wake()
    private var pollTimer: Timer?
    /// The next pointer read's wait: fast while the pointer is near a mark.
    private var pollInterval = CharacterDriver.farPoll
    /// Whether any session waits on the person, for the conductor: it stands over the
    /// rows while agents work, so `activity` alone does not say.
    private var asking = false
    private var displayAsleep = false
    private var lastActive: Bool?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// Pointer reads: near the top of the screen, and anywhere else.
    static let nearPoll: TimeInterval = 0.1
    static let farPoll: TimeInterval = 0.5
    /// In Low Power Mode a far pointer is looked for this seldom.
    static let savingPoll: TimeInterval = 2
    /// How far below an anchor the fast poll starts, beyond the notice radius.
    static let nearBand = CharacterState.Timing.noticeRadius + 80

    private static var now: Double { CACurrentMediaTime() }
    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        motion = CharacterMotion(state: CharacterState(now: Self.now, reduceMotion: Self.reduceMotion,
                                                       seed: UInt64.random(in: 1...UInt64.max)),
                                 now: Self.now)
        let ws = NSWorkspace.shared.notificationCenter
        let dnc = DistributedNotificationCenter.default()
        let watch: [(NotificationCenter, Notification.Name, (CharacterDriver) -> Void)] = [
            (ws, NSWorkspace.screensDidSleepNotification, { $0.displayAsleep = true }),
            (ws, NSWorkspace.screensDidWakeNotification, { $0.displayAsleep = false }),
            (ws, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, { _ in }),
            (dnc, .init("com.apple.screenIsLocked"), { _ in }),
            (dnc, .init("com.apple.screenIsUnlocked"), { _ in }),
        ]
        for (center, name, change) in watch {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                change(self)
                self.tick()
            }
            observers.append((center, token))
        }
    }

    deinit {
        wake.cancel()
        conductorWake.cancel()
        pollTimer?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
    }

    // MARK: - Surfaces

    /// Register a surface, or drop it with nil. It is handed the current pose at once.
    func sink(_ name: String, shown: @escaping () -> Bool = { true },
              anchor: @escaping () -> NSPoint? = { nil }, draw: Sink?) {
        guard let draw else {
            surfaces[name] = nil
            tick()
            return
        }
        surfaces[name] = Surface(shown: shown, anchor: anchor, draw: draw)
        if let published { draw(published) }
        tick()
    }

    /// A surface came on screen or went away. Cheap enough to call on every rebuild:
    /// it only does anything when that changes whether the character should run.
    func surfacesChanged() {
        guard active != lastActive else { return }
        tick()
    }

    // MARK: - Input

    func update(sessions: [Session]) {
        let a: CharacterState.Activity
        if sessions.contains(where: { $0.state.isWorking }) {
            a = .working
        } else if sessions.contains(where: { $0.state.waitsOnHuman }) {
            a = .waiting
        } else if sessions.contains(where: { $0.state == .error }) {
            // Announced with a squint, then the agent's red mark: it is news.
            a = .failed
        } else {
            a = .idle
        }
        let asks = sessions.contains { $0.state.waitsOnHuman }
        if asks != asking {
            asking = asks
            if conductor != nil { conductor!.state.asked(asks, now: Self.now); tick() }
        }
        guard a != activity else { return }
        activity = a
        motion.state.activity(a, now: Self.now)
        tick()
    }
    private(set) var activity: CharacterState.Activity = .idle {
        didSet { onActivity?(activity) }
    }
    /// What the agents are doing changed (`CharacterCues` keeps the day's agent time).
    var onActivity: ((CharacterState.Activity) -> Void)?

    /// A cue (`CharacterCues`): applied to the state now, then drawn — to the
    /// conductor's too, while one is up, unless `conductor` is false (a cue the open
    /// island plays its own way).
    func cue(conductor alsoConductor: Bool = true, _ apply: (inout CharacterState, Double) -> Void) {
        let now = Self.now
        apply(&motion.state, now)
        if alsoConductor, conductor != nil { apply(&conductor!.state, now) }
        tick()
    }

    // MARK: - Conductor

    /// Put up the open island's header, or take it down with nil. Up, it starts from
    /// the resting face exactly as it is — the same blink, the same gaze — so opening
    /// the panel carries the face over rather than starting a new one; a face that was
    /// away (an agent had the mark) drops in from the top. Down, a resting face that is
    /// on screen takes the conductor's back, so closing carries it over too.
    func conduct(_ name: String, draw: Sink?) {
        let now = Self.now
        let wasUp = !headers.isEmpty
        headers[name] = draw
        if !wasUp, !headers.isEmpty {
            var c = motion
            c.state.conduct(look: nil, expression: nil, now: now)
            c.state.summon(now: now)
            c.state.asked(asking, now: now)
            conductor = c
            conductorPublished = nil
        } else if wasUp, headers.isEmpty, var c = conductor {
            c.state.conduct(look: nil, expression: nil, now: now)
            c.state.asked(false, now: now)
            if activity == .idle, motion.state.phase == .present, c.state.phase == .present {
                motion = c
            }
            conductor = nil
            conductorPublished = nil
        }
        if let draw, let f = conductorPublished { draw(f) }
        tick()
    }

    /// Where the conductor looks and the face it holds (`ConductorGaze`).
    func aim(_ look: (x: Double, y: Double)?, expression: CharacterExpression?, guise: CharacterGuise = .none) {
        guard conductor != nil else { return }
        conductor!.state.conduct(look: look, expression: expression, guise: guise, now: Self.now)
        tick()
    }

    /// The conductor's nod, where it is looking.
    func nod() {
        guard conductor != nil else { return }
        conductor!.state.conductNod(now: Self.now)
        tick()
    }

    // MARK: - Running

    /// Whether anything should move: a surface is up and someone could see it.
    private var active: Bool {
        !displayAsleep && !ScreenLock.shared.isLocked && surfaces.values.contains { $0.shown() }
    }

    /// Whether the conductor should move: a header is up and someone could see it.
    private var conductorActive: Bool {
        !displayAsleep && !ScreenLock.shared.isLocked && !headers.isEmpty
    }

    private func tick() {
        let now = Self.now
        let rm = Self.reduceMotion
        if rm != motion.state.reduceMotion { motion.state.reduceMotion = rm }
        publish(motion.frame(at: now))
        let on = active
        lastActive = on
        wake.schedule(on ? motion.nextWake(after: now) : nil, now: now) { [weak self] in self?.tick() }
        schedulePoll(on && motion.visible)
        if conductor != nil {
            if rm != conductor!.state.reduceMotion { conductor!.state.reduceMotion = rm }
            let frame = conductor!.frame(at: now)
            if conductorPublished == nil || conductorPublished! != frame {
                conductorPublished = .some(frame)
                for draw in headers.values { draw(frame) }
            }
        }
        let next = conductor != nil && conductorActive ? conductor!.nextWake(after: now) : nil
        conductorWake.schedule(next, now: now) { [weak self] in self?.tick() }
    }

    private func publish(_ frame: CharacterFrame?) {
        if let published, published == frame { return }
        published = .some(frame)
        for s in surfaces.values { s.draw(frame) }
    }

    /// One timer for the next thing due. Kept when the time it is set for has not
    /// moved, so a burst of store ticks does not churn it.
    private final class Wake {
        private var timer: Timer?
        private var fireAt: Double?

        func cancel() { timer?.invalidate(); timer = nil; fireAt = nil }

        func schedule(_ at: Double?, now: Double, fire: @escaping () -> Void) {
            guard let at else { cancel(); return }
            if timer != nil, let f = fireAt, abs(f - at) < 0.002 { return }
            timer?.invalidate()
            fireAt = at
            let wait = max(0.001, at - now)
            let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                self?.timer = nil
                self?.fireAt = nil
                fire()
            }
            // Frames want to land on time; the slow events can drift a little and
            // share a wake with whatever else the system has.
            t.tolerance = wait > 0.5 ? 0.1 : 0.004
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func schedulePoll(_ on: Bool) {
        guard on else { pollTimer?.invalidate(); pollTimer = nil; return }
        guard pollTimer == nil else { return }
        armPoll(after: pollInterval)
    }

    private func armPoll(after interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.pollTimer = nil
            self?.poll()
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        guard active, motion.visible else { return }
        let mouse = NSEvent.mouseLocation
        let anchors = surfaces.values.filter { $0.shown() }.compactMap { $0.anchor() }
        var look = Self.look(pointer: mouse, anchors: anchors)
        // A drag in hand is followed wherever it is.
        if motion.state.moments.dragging, look.direction == nil,
           let toward = Self.toward(pointer: mouse, anchors: anchors) {
            look = (toward, true)
        }
        // Reduce Motion does no tracking, so it never needs the fast read.
        pollInterval = look.near && !Self.reduceMotion ? Self.nearPoll
            : motion.state.moments.saving ? Self.savingPoll : Self.farPoll
        motion.state.pointer(look.direction, now: Self.now)
        tick()
    }

    /// The direction from the nearest anchor to the pointer, however far it is.
    static func toward(pointer: NSPoint, anchors: [NSPoint]) -> (x: Double, y: Double)? {
        guard let a = anchors.min(by: { hypot($0.x - pointer.x, $0.y - pointer.y)
                                            < hypot($1.x - pointer.x, $1.y - pointer.y) }) else { return nil }
        let dx = Double(pointer.x - a.x), dy = Double(pointer.y - a.y)
        let d = max(1, hypot(dx, dy))
        return (dx / d, dy / d)
    }

    /// Where the pointer is from the nearest anchor: a direction for the eyes when it
    /// is within the notice radius, and whether it is close enough for the fast poll.
    static func look(pointer: NSPoint, anchors: [NSPoint])
        -> (direction: (x: Double, y: Double)?, near: Bool) {
        let radius = CharacterState.Timing.noticeRadius
        guard let a = anchors.min(by: { hypot($0.x - pointer.x, $0.y - pointer.y)
                                            < hypot($1.x - pointer.x, $1.y - pointer.y) })
        else { return (nil, false) }
        let dx = Double(pointer.x - a.x), dy = Double(pointer.y - a.y)
        let distance = hypot(dx, dy)
        let near = distance <= nearBand
        guard distance <= radius else { return (nil, near) }
        // Full reach half way out; a pointer right on the mark looks nearly straight on.
        let span = radius / 2
        return ((max(-1, min(1, dx / span)), max(-1, min(1, dy / span))), near)
    }
}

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
    private var eventTimer: Timer?
    private var eventFireAt: Double?
    private var pollTimer: Timer?
    /// The next pointer read's wait: fast while the pointer is near a mark.
    private var pollInterval = CharacterDriver.farPoll
    private var displayAsleep = false
    private var lastActive: Bool?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// Pointer reads: near the top of the screen, and anywhere else.
    static let nearPoll: TimeInterval = 0.1
    static let farPoll: TimeInterval = 0.5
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
        eventTimer?.invalidate()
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

    /// A cue (`CharacterCues`): applied to the state now, then drawn.
    func cue(_ apply: (inout CharacterState, Double) -> Void) {
        apply(&motion.state, Self.now)
        tick()
    }

    // MARK: - Running

    /// Whether anything should move: a surface is up and someone could see it.
    private var active: Bool {
        !displayAsleep && !ScreenLock.shared.isLocked && surfaces.values.contains { $0.shown() }
    }

    private func tick() {
        let now = Self.now
        let rm = Self.reduceMotion
        if rm != motion.state.reduceMotion { motion.state.reduceMotion = rm }
        publish(motion.frame(at: now))
        let on = active
        lastActive = on
        scheduleEvent(on ? motion.nextWake(after: now) : nil, now: now)
        schedulePoll(on && motion.visible)
    }

    private func publish(_ frame: CharacterFrame?) {
        if let published, published == frame { return }
        published = .some(frame)
        for s in surfaces.values { s.draw(frame) }
    }

    /// One timer for the next thing due. Kept when the time it is set for has not
    /// moved, so a burst of store ticks does not churn it.
    private func scheduleEvent(_ at: Double?, now: Double) {
        guard let at else {
            eventTimer?.invalidate(); eventTimer = nil; eventFireAt = nil
            return
        }
        if eventTimer != nil, let fire = eventFireAt, abs(fire - at) < 0.002 { return }
        eventTimer?.invalidate()
        eventFireAt = at
        let wait = max(0.001, at - now)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            self?.eventTimer = nil
            self?.eventFireAt = nil
            self?.tick()
        }
        // Frames want to land on time; the slow events can drift a little and share
        // a wake with whatever else the system has.
        timer.tolerance = wait > 0.5 ? 0.1 : 0.004
        RunLoop.main.add(timer, forMode: .common)
        eventTimer = timer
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
        pollInterval = look.near && !Self.reduceMotion ? Self.nearPoll : Self.farPoll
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

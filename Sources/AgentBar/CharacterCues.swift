import Cocoa

/// Ties the character's face to what AgentBar does: it listens to the stores and
/// notifications that already exist and tells `CharacterState` (through the driver)
/// what happened. Each cue is a held face (paused, caffeinated, tired, night, a drag in
/// hand, the menu open) or a short moment (`CharacterMoments`).
///
/// It reacts and never acts. Nothing here opens, focuses, answers or changes anything:
/// every input is something that already happened, and the only output is a face. A
/// moment plays only over the character's own idle face — never over a request, which
/// is the agent's mark to show — and the state machine decides that, not this file.
final class CharacterCues {
    enum Drag { case entered, left, dropped }

    /// Posted by the island's rows as a file is dragged over them (`DropToAgent`).
    static let dragged = Notification.Name("AgentBarCharacterDrag")
    static func drag(_ d: Drag) {
        NotificationCenter.default.post(name: dragged, object: nil, userInfo: ["drag": d])
    }

    /// Any provider's window this full or more, and the character looks tired.
    static let nearLimit = 90.0
    /// A window that was near its limit and is now under this has reset.
    static let resetBelow = 50.0
    /// Agent time in a day past which it stretches, once.
    static let longDay: TimeInterval = 8 * 3600

    private let driver: CharacterDriver
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var nightTimer: Timer?
    private var near: Set<String> = []
    private var day = AgentDay()

    init(driver: CharacterDriver) {
        self.driver = driver
        let nc = NotificationCenter.default
        let watch: [(Notification.Name, (CharacterCues, Notification) -> Void)] = [
            (PauseSwitch.didChange, { c, _ in c.pauseChanged() }),
            (UsagePane.changed, { c, _ in c.usageChanged() }),
            (EventsIngest.ingested, { c, n in c.ingested(n.userInfo?["kinds"] as? [String] ?? []) }),
            (Self.dragged, { c, n in (n.userInfo?["drag"] as? Drag).map(c.dragged) }),
            (NSMenu.didBeginTrackingNotification, { c, n in c.menu(n, open: true) }),
            (NSMenu.didEndTrackingNotification, { c, n in c.menu(n, open: false) }),
            (NSWindow.didBecomeKeyNotification, { c, n in c.windowKey(n) }),
        ]
        for (name, react) in watch {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let self else { return }
                react(self, n)
            }
            observers.append((nc, token))
        }
        driver.onActivity = { [weak self] a in self?.activityChanged(a) }

        pauseChanged()
        keepAwakeChanged()
        usageChanged()
        nightChanged()
        // Waking up with the app: closed lines, open, a look around and a wink.
        driver.cue { $0.cue(.hello, now: $1) }
    }

    deinit {
        nightTimer?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
    }

    // MARK: - Held

    /// Keep Mac Awake changed (main's `KeepAwake.onChange` passes it on).
    func keepAwakeChanged() {
        let on = KeepAwake.shared.isOn
        driver.cue { $0.caffeinated(on, now: $1) }
    }

    private func pauseChanged() {
        let on = PauseSwitch.shared.isPaused
        driver.cue { $0.paused(on, now: $1) }
    }

    private func usageChanged() {
        let windows = UsageCenter.shared.readings.filter { !$0.isStale() }.flatMap { r in
            r.windows.map { ("\(r.provider)|\($0.name)", $0.usedPercent) }
        }
        let change = Self.usage(windows, wasNear: near)
        near = change.near
        driver.cue { state, now in
            state.tired(!change.near.isEmpty, now: now)
            if change.reset { state.cue(.perk, now: now) }
        }
    }

    /// Which windows are near their limit now, and whether one that was has reset.
    static func usage(_ windows: [(key: String, percent: Double)], wasNear: Set<String>)
        -> (near: Set<String>, reset: Bool) {
        let near = Set(windows.filter { $0.percent >= nearLimit }.map(\.key))
        let reset = windows.contains { wasNear.contains($0.key) && $0.percent < resetBelow }
        return (near, reset)
    }

    private func nightChanged() {
        let now = Date()
        let on = Self.isNight(now)
        driver.cue { $0.night(on, now: $1) }
        nightTimer?.invalidate()
        let next = Self.nextNightChange(after: now)
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in self?.nightChanged() }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        nightTimer = timer
    }

    /// 23:00 to 06:00, local.
    static func isNight(_ date: Date, calendar: Calendar = .current) -> Bool {
        let h = calendar.component(.hour, from: date)
        return h >= 23 || h < 6
    }

    static func nextNightChange(after date: Date, calendar: Calendar = .current) -> Date {
        let hours = isNight(date, calendar: calendar) ? 6 : 23
        return calendar.nextDate(after: date, matching: DateComponents(hour: hours, minute: 0, second: 0),
                                 matchingPolicy: .nextTime) ?? date.addingTimeInterval(3600)
    }

    // MARK: - Moments

    private func ingested(_ kinds: [String]) {
        for m in Self.moments(forEventKinds: kinds) {
            // The open island's header plays a tripwire its own way, at the row that
            // set it off (`ConductorGaze.Cue.tripped`).
            driver.cue(conductor: m != .suspicious) { $0.cue(m, now: $1) }
        }
    }

    /// A rewind that restored files, or a tripwire (the canary's decoy included). A
    /// tripwire stops everyone, so its squint is kept for when the agents are idle again.
    static func moments(forEventKinds kinds: [String]) -> [CharacterMoments.Moment] {
        var out: [CharacterMoments.Moment] = []
        if kinds.contains("trip") { out.append(.suspicious) }
        if kinds.contains("rewind") { out.append(.rewound) }
        return out
    }

    private func dragged(_ d: Drag) {
        driver.cue { state, now in
            switch d {
            case .entered: state.dragging(true, now: now)
            case .left: state.dragging(false, now: now)
            case .dropped:
                state.dragging(false, now: now)
                state.cue(.nod, now: now)
            }
        }
    }

    /// The menu bar item's own menu, not a submenu and not anyone else's.
    private func menu(_ n: Notification, open: Bool) {
        guard let menu = n.object as? NSMenu, menu.supermenu == nil,
              menu.delegate is StatusItemController else { return }
        driver.cue { $0.menuOpen(open, now: $1) }
    }

    private func windowKey(_ n: Notification) {
        guard let w = n.object as? NSWindow, w.delegate is WrapWindow else { return }
        driver.cue { $0.cue(.proud, now: $1) }
    }

    private func activityChanged(_ a: CharacterState.Activity) {
        guard day.activity(working: a == .working, at: Date()) else { return }
        driver.cue { $0.cue(.stretch, now: $1) }
    }

    /// Agent time today, as the character saw it: the stretches with any agent working,
    /// summed since local midnight (or since the app started, if that was later).
    struct AgentDay {
        private(set) var key = ""
        private(set) var worked: TimeInterval = 0
        private var since: Date?
        private var stretched = false

        /// Records the change; true once a day, at the first idle after the day's
        /// agent time went past `longDay`.
        mutating func activity(working: Bool, at now: Date, calendar: Calendar = .current) -> Bool {
            let today = DayLog.key(now.timeIntervalSince1970, calendar)
            if today != key {
                // A stretch that ran over midnight counts from midnight.
                let midnight = calendar.startOfDay(for: now)
                key = today
                worked = 0
                stretched = false
                if since != nil { since = midnight }
            }
            if working {
                if since == nil { since = now }
                return false
            }
            if let s = since { worked += now.timeIntervalSince(s) }
            since = nil
            guard !stretched, worked >= CharacterCues.longDay else { return false }
            stretched = true
            return true
        }
    }
}

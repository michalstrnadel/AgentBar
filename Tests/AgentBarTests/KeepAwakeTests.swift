import Foundation
import IOKit.ps
import Testing
@testable import AgentBar

private func session(_ fields: [String: Any]) throws -> Session {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ka-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    var o: [String: Any] = ["agent": "claude", "state": "thinking", "started": true, "ts": 1_000,
                            "project": "AgentBar", "pid": 4242]
    o.merge(fields) { $1 }
    try JSONSerialization.data(withJSONObject: o).write(to: url)
    return try #require(Session(fileURL: url))
}

private let t0 = Date(timeIntervalSince1970: 1_000)

private func inputs(_ mode: KeepAwakeMode?, _ sessions: [Session] = [], now: Date = t0,
                    lastWorkAt: Date? = nil, battery: BatteryReading? = nil,
                    active: Bool = true, settings: KeepAwakeSettings = KeepAwakeSettings(),
                    lowPower: Bool = false, locked: Bool = false, trigger: TriggerHold? = nil)
    -> KeepAwakePolicy.Inputs {
    KeepAwakePolicy.Inputs(mode: mode, sessions: sessions, now: now, lastWorkAt: lastWorkAt,
                           battery: battery, userSessionActive: active, settings: settings,
                           lowPower: lowPower, screenLocked: locked, trigger: trigger)
}

/// Keep Mac Awake: what holds the Mac up, for how long, and what lets it go.
@Suite struct KeepAwakePolicyTests {
    @Test func offHoldsNothing() {
        let d = KeepAwakePolicy.decide(inputs(nil))
        #expect(d.assertion == .none)
        #expect(!d.isOn)
        #expect(KeepAwakePolicy.nextEvaluation(inputs(nil)) == nil)
    }

    @Test func onlyLocalLiveWorkCounts() throws {
        #expect(KeepAwakePolicy.isLocalWork(try session([:]), now: t0))
        #expect(KeepAwakePolicy.isLocalWork(try session(["state": "tool"]), now: t0))
        for fields: [String: Any] in [["state": "done"], ["state": "idle"], ["state": "error"],
                                      ["entrypoint": "cloud"]] {
            #expect(!KeepAwakePolicy.isLocalWork(try session(fields), now: t0), "\(fields)")
        }
        var decayed = try session([:])
        decayed.decayed = true
        #expect(!KeepAwakePolicy.isLocalWork(decayed, now: t0))
    }

    /// A request waiting on you is mid-work, but only for so long.
    @Test func aWaitingRequestCountsUntilItsCap() throws {
        let waiting = try session(["state": "permission", "ts": 1_000])
        #expect(KeepAwakePolicy.isLocalWork(waiting, now: t0.addingTimeInterval(29 * 60)))
        #expect(!KeepAwakePolicy.isLocalWork(waiting, now: t0.addingTimeInterval(31 * 60)))
        let next = KeepAwakePolicy.nextEvaluation(inputs(.whileAgentsWork, [waiting]))
        #expect(next == t0.addingTimeInterval(KeepAwakePolicy.humanWaitCap))
    }

    @Test func whileAgentsWorkHoldsWhileWorkingAndForTheGraceAfter() throws {
        let working = try session([:])
        let d = KeepAwakePolicy.decide(inputs(.whileAgentsWork, [working, try session(["state": "tool"])]))
        #expect(d.assertion == .system)
        #expect(d.working == 2)
        #expect(d.reason == "Awake while 2 agents work")

        let done = try session(["state": "done"])
        let inGrace = KeepAwakePolicy.decide(inputs(.whileAgentsWork, [done], now: t0.addingTimeInterval(120),
                                                    lastWorkAt: t0))
        #expect(inGrace.assertion == .system)
        #expect(inGrace.endsAt == t0.addingTimeInterval(KeepAwakePolicy.grace))
        #expect(inGrace.reason == "Agents done · sleeps in 3 min")

        let after = KeepAwakePolicy.decide(inputs(.whileAgentsWork, [done],
                                                  now: t0.addingTimeInterval(KeepAwakePolicy.grace + 1),
                                                  lastWorkAt: t0))
        #expect(after.assertion == .none)
        #expect(after.reason == "Waiting for an agent to start")
        #expect(!after.expired, "the mode stays armed for the next agent")
    }

    /// Wall clock, not a countdown: a deadline that passed while the Mac slept
    /// ends the mode on the first look after waking.
    @Test func aDeadlineExpiresOnTheWallClock() {
        let end = t0.addingTimeInterval(3600)
        let running = KeepAwakePolicy.decide(inputs(.until(end), now: t0.addingTimeInterval(18 * 60)))
        #expect(running.assertion == .system)
        #expect(running.endsAt == end)
        #expect(running.reason.hasSuffix("· 42 min left"))
        let woke = KeepAwakePolicy.decide(inputs(.until(end), now: t0.addingTimeInterval(5 * 3600)))
        #expect(woke.expired)
        #expect(woke.assertion == .none)
    }

    @Test func indefiniteHoldsUntilTurnedOff() {
        let d = KeepAwakePolicy.decide(inputs(.indefinite))
        #expect(d.assertion == .system)
        #expect(d.endsAt == nil)
        #expect(KeepAwakePolicy.nextEvaluation(inputs(.indefinite)) == nil)
    }

    @Test func theDisplayStaysOnWhenAskedOrWhenTheNudgeRuns() {
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, settings: .init(keepDisplayOn: true))).assertion
                == .systemAndDisplay)
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, settings: .init(nudge: true))).assertion
                == .systemAndDisplay)
    }

    /// Paused, not ended: the mode stays, and a pause never holds the Mac up.
    @Test func batteryPausesOnlyOnBatteryBelowTheFloor() {
        let low = BatteryReading(onBattery: true, percent: 15)
        let paused = KeepAwakePolicy.decide(inputs(.indefinite, battery: low))
        #expect(paused.paused == .battery(15))
        #expect(paused.assertion == .none)
        #expect(paused.reason == "Paused — battery at 15%")
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, battery: .init(onBattery: false, percent: 15)))
                .assertion == .system, "plugged in")
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, battery: .init(onBattery: true, percent: 20)))
                .assertion == .system, "at the floor is not below it")
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, battery: nil)).assertion == .system, "no battery")
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, battery: low, settings: .init(batteryGuard: false)))
                .assertion == .system, "guard off")
    }

    @Test func anotherUserPauses() {
        let d = KeepAwakePolicy.decide(inputs(.indefinite, active: false))
        #expect(d.paused == .otherUser)
        #expect(d.assertion == .none)
    }

    @Test func theNextLookIsTheEarliestBoundary() {
        let end = t0.addingTimeInterval(3600)
        #expect(KeepAwakePolicy.nextEvaluation(inputs(.until(end))) == t0.addingTimeInterval(60),
                "the countdown's next minute comes before the deadline")
        let nearEnd = t0.addingTimeInterval(3590)
        #expect(KeepAwakePolicy.nextEvaluation(inputs(.until(end), now: nearEnd)) == end)
    }

    @Test func words() {
        #expect(KeepAwakePolicy.left(30) == "under a minute left")
        #expect(KeepAwakePolicy.left(42 * 60) == "42 min left")
        #expect(KeepAwakePolicy.left(80 * 60) == "1 h 20 min left")
        #expect(KeepAwakePolicy.left(120 * 60) == "2 h left")
        #expect(KeepAwakePolicy.badge(42 * 60) == "42m")
        #expect(KeepAwakePolicy.badge(80 * 60) == "1h 20m")
        #expect(KeepAwakePolicy.clock(18 * 60) == "18:00")
        #expect(KeepAwakePolicy.clock(9 * 60 + 5) == "09:05")
    }

    /// "Until 18:00" picked at 19:00 is tomorrow evening, not a mode already over.
    @Test func untilATimeIsItsNextOccurrence() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "Europe/Prague"))
        let at = { (h: Int, m: Int) in
            cal.date(from: DateComponents(year: 2026, month: 10, day: 8, hour: h, minute: m))!
        }
        #expect(KeepAwakePolicy.nextOccurrence(of: 18 * 60, after: at(9, 0), calendar: cal) == at(18, 0))
        #expect(KeepAwakePolicy.nextOccurrence(of: 18 * 60, after: at(19, 0), calendar: cal)
                == cal.date(byAdding: .day, value: 1, to: at(18, 0)))
        #expect(KeepAwakePolicy.nextOccurrence(of: 18 * 60, after: at(18, 0), calendar: cal)
                == cal.date(byAdding: .day, value: 1, to: at(18, 0)), "exactly now is already past")
    }

    @Test func choicesBecomeModes() {
        #expect(KeepAwakeChoice.fifteenMinutes.mode(now: t0, untilMinutes: 0) == .until(t0.addingTimeInterval(900)))
        #expect(KeepAwakeChoice.thirtyMinutes.mode(now: t0, untilMinutes: 0) == .until(t0.addingTimeInterval(1800)))
        #expect(KeepAwakeChoice.matching(.until(t0), lastChoice: .fifteenMinutes) == .fifteenMinutes)
        #expect(KeepAwakeChoice.oneHour.mode(now: t0, untilMinutes: 0) == .until(t0.addingTimeInterval(3600)))
        #expect(KeepAwakeChoice.twoHours.mode(now: t0, untilMinutes: 0) == .until(t0.addingTimeInterval(7200)))
        #expect(KeepAwakeChoice.whileAgentsWork.mode(now: t0, untilMinutes: 0) == .whileAgentsWork)
        #expect(KeepAwakeChoice.indefinite.mode(now: t0, untilMinutes: 0) == .indefinite)
        #expect(KeepAwakeChoice.matching(.until(t0), lastChoice: .twoHours) == .twoHours)
        #expect(KeepAwakeChoice.matching(.until(t0), lastChoice: .indefinite) == .untilTime)
        #expect(KeepAwakeChoice.matching(nil, lastChoice: .twoHours) == nil)
    }
}

@Suite struct KeepAwakePrefsTests {
    private func suite() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "agentbar-keepawake-\(UUID().uuidString)"))
    }

    @Test func defaults() throws {
        let d = try suite()
        #expect(KeepAwakePrefs.lastChoice(d) == .whileAgentsWork)
        #expect(KeepAwakePrefs.untilMinutes(d) == 18 * 60)
        #expect(KeepAwakePrefs.settings(d) == KeepAwakeSettings(keepDisplayOn: false, batteryGuard: true,
                                                                batteryFloor: 20, nudge: false))
        #expect(KeepAwakePrefs.settings(d).pauseInLowPower)
        #expect(!KeepAwakePrefs.settings(d).lockWhenAway, "a screen asked to stay on is not locked unasked")
        #expect(KeepAwakePrefs.settings(d).lockAfter == 600)
        #expect(!KeepAwakePrefs.settings(d).sleepWhenDone)
        #expect(!KeepAwakePrefs.shortcut(d), "no chord is claimed until asked for")
        #expect(KeepAwakePrefs.triggers(d) == KeepAwakeTriggerSettings(), "no trigger until switched on")
        #expect(!KeepAwakePrefs.lid(d))
        #expect(KeepAwakePrefs.mode(d) == nil)
        #expect(KeepAwakePrefs.keyboardDark(d), "the keys go dark unless that is switched off")
        KeepAwakePrefs.setKeyboardDark(false, d)
        #expect(!KeepAwakePrefs.keyboardDark(d))
    }

    @Test func roundTrips() throws {
        let d = try suite()
        KeepAwakePrefs.setLastChoice(.twoHours, d)
        KeepAwakePrefs.setUntilMinutes(21 * 60 + 30, d)
        KeepAwakePrefs.setKeepDisplayOn(true, d)
        KeepAwakePrefs.setBatteryGuard(false, d)
        KeepAwakePrefs.setBatteryFloor(30, d)
        KeepAwakePrefs.setNudge(true, d)
        KeepAwakePrefs.setLid(true, d)
        #expect(KeepAwakePrefs.lastChoice(d) == .twoHours)
        #expect(KeepAwakePrefs.untilMinutes(d) == 21 * 60 + 30)
        #expect(KeepAwakePrefs.settings(d) == KeepAwakeSettings(keepDisplayOn: true, batteryGuard: false,
                                                                batteryFloor: 30, nudge: true))
        #expect(KeepAwakePrefs.lid(d))
        for mode: KeepAwakeMode in [.whileAgentsWork, .indefinite, .until(t0)] {
            KeepAwakePrefs.setMode(mode, d)
            #expect(KeepAwakePrefs.mode(d) == mode)
        }
        KeepAwakePrefs.setMode(nil, d)
        #expect(KeepAwakePrefs.mode(d) == nil)
    }

    @Test func outOfRangeValuesFallBack() throws {
        let d = try suite()
        KeepAwakePrefs.setBatteryFloor(37, d)
        #expect(KeepAwakePrefs.settings(d).batteryFloor == 20)
        KeepAwakePrefs.setUntilMinutes(5000, d)
        #expect(KeepAwakePrefs.untilMinutes(d) == 1439)
        d.set("nonsense", forKey: "keepAwakeLastChoice")
        #expect(KeepAwakePrefs.lastChoice(d) == .whileAgentsWork)
    }
}

/// Our own nudge must not convince AgentBar that you never leave.
@Suite struct InputIdleNudgeTests {
    @Test func withoutANudgeTheSystemIsRight() {
        #expect(InputIdle.humanIdle(system: 42, nudge: nil, now: t0) == 42)
    }

    @Test func nothingSinceTheNudgeMeansStillAway() {
        let nudge = (at: t0, idleBefore: TimeInterval(240))
        // 30 s after our nudge, the system clock says 30 s: that was us.
        #expect(InputIdle.humanIdle(system: 30, nudge: nudge, now: t0.addingTimeInterval(30)) == 270)
    }

    @Test func aRealInputAfterTheNudgeWins() {
        let nudge = (at: t0, idleBefore: TimeInterval(240))
        // The person touched the trackpad 5 s ago, 25 s after the nudge.
        #expect(InputIdle.humanIdle(system: 5, nudge: nudge, now: t0.addingTimeInterval(30)) == 5)
    }

    @Test func theNudgeWaitsForFourMinutesAndThePermission() {
        #expect(!PresenceNudge.shouldNudge(systemIdle: 200, trusted: true))
        #expect(PresenceNudge.shouldNudge(systemIdle: 240, trusted: true))
        #expect(!PresenceNudge.shouldNudge(systemIdle: 600, trusted: false))
    }
}

@Suite struct PowerSourceTests {
    @Test func readsPercentAndSource() {
        let onBattery: [String: Any] = [kIOPSCurrentCapacityKey: 18, kIOPSMaxCapacityKey: 100,
                                        kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue]
        #expect(PowerSource.reading(from: onBattery) == BatteryReading(onBattery: true, percent: 18))
        let charging: [String: Any] = [kIOPSCurrentCapacityKey: 50, kIOPSMaxCapacityKey: 200,
                                       kIOPSPowerSourceStateKey: kIOPSACPowerValue]
        #expect(PowerSource.reading(from: charging) == BatteryReading(onBattery: false, percent: 25))
        #expect(PowerSource.reading(from: [:]) == nil)
        #expect(PowerSource.reading(from: [kIOPSCurrentCapacityKey: 5, kIOPSMaxCapacityKey: 0]) == nil)
    }
}

/// The closed-lid mode's root command is built here; it is never run in a test.
@Suite struct LidSleepTests {
    @Test func theRootCommandDisablesSleepUnderAWatcher() {
        let script = LidSleep.rootScript(pid: 4242, stopFile: "/Users/me/.agentbar/awake-lid.stop",
                                         deadline: 1_900_000_000)
        #expect(script.hasPrefix("/usr/bin/pmset -a disablesleep 1 && "))
        #expect(script.contains("/bin/kill -0 4242"))
        #expect(script.contains("1900000000"))
        #expect(script.contains("/usr/bin/pmset -a disablesleep 0"))
        #expect(script.contains("/Users/me/.agentbar/awake-lid.stop"))
    }

    /// Regression: the session ended (battery, heat, deadline, a crash) with the lid
    /// closed and the Mac stayed up in the bag — macOS sleeps on the lid's event,
    /// which came while sleep was off. The watcher now sleeps it as it lets go.
    @Test func theWatcherSleepsAClosedMacAsItTurnsSleepBackOn() throws {
        let script = LidSleep.rootScript(pid: 4242, stopFile: "/s", deadline: 1)
        let restore = try #require(script.range(of: "pmset -a disablesleep 0"))
        let sleep = try #require(script.range(of: "pmset sleepnow"))
        #expect(restore.upperBound <= sleep.lowerBound, "sleep comes back on first")
        #expect(script.contains("AppleClamshellState..=.Yes"))
        #expect(script.contains("AppleClamshellCausesSleep..=.Yes"),
                "a Mac running closed on an external display is left alone")
        #expect(!script.contains("/tmp"), "root writes no file at a guessable path")
    }

    @Test func sleepTurnedBackOnUnderneathIsNoticedBeforeTheDeadlineOnly() {
        let now = Date()
        let later = now.addingTimeInterval(600)
        #expect(LidSleep.wasTurnedOffUnderneath(isOn: true, deadline: later, now: now, sleepDisabled: false))
        #expect(!LidSleep.wasTurnedOffUnderneath(isOn: true, deadline: later, now: now, sleepDisabled: true))
        #expect(!LidSleep.wasTurnedOffUnderneath(isOn: true, deadline: now, now: later, sleepDisabled: false),
                "past the deadline the watcher did it")
        #expect(!LidSleep.wasTurnedOffUnderneath(isOn: false, deadline: later, now: now, sleepDisabled: false))
    }

    /// A path with a quote in it cannot break out of its quoting.
    @Test func pathsAreQuotedForTheShell() {
        #expect(LidSleep.shellQuote("/Users/o'neil/x") == #"'/Users/o'\''neil/x'"#)
        #expect(LidSleep.shellQuote("/a b") == "'/a b'")
        #expect(LidSleep.appleScriptLiteral(#"say "hi" \ there"#) == #""say \"hi\" \\ there""#)
    }

    @Test func aLeftoverIsOnlyAMarkerWithSleepStillOffFromSomebodyElse() {
        #expect(LidSleep.isLeftover(markerExists: true, sleepDisabled: true, ownSession: false))
        #expect(!LidSleep.isLeftover(markerExists: true, sleepDisabled: true, ownSession: true))
        #expect(!LidSleep.isLeftover(markerExists: true, sleepDisabled: false, ownSession: false))
        #expect(!LidSleep.isLeftover(markerExists: false, sleepDisabled: true, ownSession: false),
                "somebody else's disablesleep is not ours to undo")
    }

    /// Regression: sleep stayed disabled for four days with no marker and no
    /// watcher, and nothing said so. Not ours to call a leftover — but said.
    @Test func sleepOffWithNoMarkerIsStillSaid() {
        #expect(LidSleep.isSleepOffElsewhere(markerExists: false, sleepDisabled: true, ownSession: false))
        #expect(!LidSleep.isSleepOffElsewhere(markerExists: true, sleepDisabled: true, ownSession: false),
                "that one is a leftover")
        #expect(!LidSleep.isSleepOffElsewhere(markerExists: false, sleepDisabled: true, ownSession: true))
        #expect(!LidSleep.isSleepOffElsewhere(markerExists: false, sleepDisabled: false, ownSession: false))
    }

    /// A shutdown kills the watcher before its next poll; the setting would
    /// survive the reboot.
    @Test func aKilledWatcherTurnsSleepBackOn() throws {
        let script = LidSleep.rootScript(pid: 4242, stopFile: "/s", deadline: 1)
        let trap = try #require(script.range(of: #"trap "/usr/bin/pmset -a disablesleep 0; exit 0" TERM INT"#))
        let loop = try #require(script.range(of: "while :"))
        #expect(trap.upperBound <= loop.lowerBound)
    }
}

@Suite struct KeyboardLightPolicyTests {
    @Test func darkOnlyWhileKeptAwakeAndAway() {
        #expect(!KeyboardLightPolicy.shouldBeDark(active: false, humanIdle: 3600, dark: false))
        #expect(!KeyboardLightPolicy.shouldBeDark(active: false, humanIdle: 3600, dark: true),
                "Keep Awake ending gives the light back")
        #expect(!KeyboardLightPolicy.shouldBeDark(active: true, humanIdle: 29, dark: false))
        #expect(KeyboardLightPolicy.shouldBeDark(active: true, humanIdle: 30, dark: false))
    }

    @Test func theFirstKeystrokeBringsItBack() {
        #expect(KeyboardLightPolicy.shouldBeDark(active: true, humanIdle: 5, dark: true),
                "once dark it stays dark until the person is back, not merely under the threshold")
        #expect(!KeyboardLightPolicy.shouldBeDark(active: true, humanIdle: 0.3, dark: true))
    }

    @Test func ourOwnNudgeDoesNotCountAsComingBack() {
        // Four minutes away, then the nudge resets the system clock to zero.
        let idle = InputIdle.humanIdle(system: 0.2, nudge: (Date(), 240), now: Date())
        #expect(KeyboardLightPolicy.shouldBeDark(active: true, humanIdle: idle, dark: true))
    }
}

@Suite struct KeepAwakeBeyondTests {
    private let xcode = TriggerHold(trigger: .app("com.apple.dt.Xcode"), mode: .indefinite, because: "Xcode is running")

    @Test func onlyWhilePluggedInPausesOnAnyBattery() {
        let always = KeepAwakeSettings(batteryFloor: KeepAwakePolicy.anyBattery)
        let d = KeepAwakePolicy.decide(inputs(.indefinite, battery: .init(onBattery: true, percent: 98),
                                              settings: always))
        #expect(d.paused == .battery(98))
        #expect(d.reason == "Paused — on battery")
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, battery: .init(onBattery: false, percent: 98),
                                              settings: always)).assertion == .system)
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, battery: nil, settings: always)).assertion == .system,
                "a desktop is always plugged in")
    }

    @Test func lowPowerModePausesOnlyWhenAskedTo() {
        let d = KeepAwakePolicy.decide(inputs(.indefinite, lowPower: true))
        #expect(d.paused == .lowPower)
        #expect(d.reason == "Paused — Low Power Mode")
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, settings: .init(pauseInLowPower: false), lowPower: true))
                .assertion == .system)
    }

    @Test func aLockedScreenMaySleepWhileTheMacWorks() {
        let lit = KeepAwakeSettings(keepDisplayOn: true)
        #expect(KeepAwakePolicy.decide(inputs(.indefinite, settings: lit)).assertion == .systemAndDisplay)
        let locked = KeepAwakePolicy.decide(inputs(.indefinite, settings: lit, locked: true))
        #expect(locked.assertion == .system)
        #expect(locked.reason == "Awake until you turn it off · locked")
    }

    @Test func locksOnceWhenYouLeaveAndOnlyWhileTheScreenIsHeld() {
        var lit = KeepAwakeSettings(keepDisplayOn: true)
        #expect(!KeepAwakePolicy.shouldLock(KeepAwakePolicy.decide(inputs(.indefinite, settings: lit)),
                                            settings: lit, humanIdle: 3600, locked: false),
                "never unless switched on")
        lit.lockWhenAway = true
        let held = KeepAwakePolicy.decide(inputs(.indefinite, settings: lit))
        #expect(!KeepAwakePolicy.shouldLock(held, settings: lit, humanIdle: 599, locked: false))
        #expect(KeepAwakePolicy.shouldLock(held, settings: lit, humanIdle: 600, locked: false))
        #expect(!KeepAwakePolicy.shouldLock(held, settings: lit, humanIdle: 3600, locked: true), "already locked")
        var off = lit
        off.lockWhenAway = false
        #expect(!KeepAwakePolicy.shouldLock(held, settings: off, humanIdle: 3600, locked: false))
        let dark = KeepAwakeSettings()
        let systemOnly = KeepAwakePolicy.decide(inputs(.indefinite, settings: dark))
        #expect(!KeepAwakePolicy.shouldLock(systemOnly, settings: dark, humanIdle: 3600, locked: false),
                "the screen is macOS's to lock when AgentBar is not holding it on")
        // Four minutes of absence, then our own nudge: the human clock still says away.
        let idle = InputIdle.humanIdle(system: 1, nudge: (Date(), 600), now: Date())
        #expect(KeepAwakePolicy.shouldLock(held, settings: lit, humanIdle: idle, locked: false))
    }

    @Test func sleepsOnlyWhenTheAgentsAreDoneAndNobodyIsHere() {
        let on = KeepAwakeSettings(sleepWhenDone: true)
        let done = t0.addingTimeInterval(-KeepAwakePolicy.grace)
        func sleep(_ mode: KeepAwakeMode?, _ s: KeepAwakeSettings = on, working: Int = 0, last: Date? = done,
                   idle: TimeInterval = 600) -> Bool {
            KeepAwakePolicy.shouldSleepNow(mode: mode, settings: s, working: working, lastWorkAt: last,
                                           humanIdle: idle, now: t0)
        }
        #expect(sleep(.whileAgentsWork))
        #expect(!sleep(.whileAgentsWork, KeepAwakeSettings()), "off unless switched on")
        #expect(!sleep(.whileAgentsWork, working: 1), "an agent still works")
        #expect(!sleep(.whileAgentsWork, last: nil), "no work was ever seen")
        #expect(!sleep(.whileAgentsWork, last: t0.addingTimeInterval(-60)), "still in the grace")
        #expect(!sleep(.whileAgentsWork, idle: 30), "someone is using the Mac")
        #expect(!sleep(.indefinite) && !sleep(.until(t0.addingTimeInterval(60))), "only while agents work")
    }

    @Test func aTriggerHoldsWithoutAClickAndSaysWhich() {
        let d = KeepAwakePolicy.decide(inputs(nil, trigger: xcode))
        #expect(d.assertion == .system)
        #expect(d.trigger == xcode)
        #expect(d.reason == "Awake while Xcode is running")
        // A click beats a trigger: the mode speaks, and no trigger is named.
        let clicked = KeepAwakePolicy.decide(inputs(.until(t0.addingTimeInterval(600)), trigger: xcode))
        #expect(clicked.trigger == nil)
        #expect(clicked.reason.hasPrefix("Awake until"))
        // Pauses still apply to a trigger.
        #expect(KeepAwakePolicy.decide(inputs(nil, lowPower: true, trigger: xcode)).paused == .lowPower)
    }

    @Test func theAgentsTriggerIsOffUntilAnAgentWorks() throws {
        let agents = TriggerHold(trigger: .agents, mode: .whileAgentsWork, because: "an agent works")
        let idle = KeepAwakePolicy.decide(inputs(nil, trigger: agents))
        #expect(idle == KeepAwakeDecision(), "armed is not on: no cup, no row, no assertion")
        let working = KeepAwakePolicy.decide(inputs(nil, [try session([:])], trigger: agents))
        #expect(working.assertion == .system)
        #expect(working.reason == "Awake while 1 agent works · started by itself")
        let grace = KeepAwakePolicy.decide(inputs(nil, lastWorkAt: t0.addingTimeInterval(-60), trigger: agents))
        #expect(grace.isOn, "the grace after the last turn holds too")
    }
}

@Suite struct KeepAwakeTriggerPolicyTests {
    private func name(_ id: String) -> String { id == "com.apple.dt.Xcode" ? "Xcode" : id }

    @Test func eachConditionHoldsAndReleases() {
        let s = KeepAwakeTriggerSettings(charger: true, display: true, apps: ["com.apple.dt.Xcode"])
        var c = KeepAwakeTriggerConditions()
        #expect(KeepAwakeTriggerPolicy.hold(s, c, snoozed: [], appName: name) == nil)
        c.pluggedIn = true
        #expect(KeepAwakeTriggerPolicy.hold(s, c, snoozed: [], appName: name)?.trigger == .charger)
        c.externalDisplay = true
        #expect(KeepAwakeTriggerPolicy.hold(s, c, snoozed: [], appName: name)?.trigger == .display)
        c.runningApps = ["com.apple.dt.Xcode", "com.other"]
        let app = KeepAwakeTriggerPolicy.hold(s, c, snoozed: [], appName: name)
        #expect(app?.trigger == .app("com.apple.dt.Xcode"))
        #expect(app?.because == "Xcode is running")
        #expect(app?.mode == .indefinite)
    }

    @Test func switchedOffTriggersNeverHold() {
        let c = KeepAwakeTriggerConditions(pluggedIn: true, externalDisplay: true, runningApps: ["x"],
                                           agentsWorking: true)
        #expect(KeepAwakeTriggerPolicy.hold(KeepAwakeTriggerSettings(), c, snoozed: [], appName: name) == nil)
    }

    @Test func theAgentsTriggerIsArmedAllTheTimeAndComesLast() {
        let s = KeepAwakeTriggerSettings(agents: true, charger: true)
        #expect(KeepAwakeTriggerPolicy.hold(s, .init(), snoozed: [], appName: name)?.mode == .whileAgentsWork)
        #expect(KeepAwakeTriggerPolicy.hold(s, .init(pluggedIn: true), snoozed: [], appName: name)?.trigger
                == .charger, "a condition that is true now speaks first")
    }

    @Test func aSnoozeLastsUntilItsConditionGoesAway() {
        let s = KeepAwakeTriggerSettings(charger: true)
        let plugged = KeepAwakeTriggerConditions(pluggedIn: true)
        #expect(KeepAwakeTriggerPolicy.hold(s, plugged, snoozed: [.charger], appName: name) == nil)
        #expect(KeepAwakeTriggerPolicy.liftSnoozes([.charger], plugged) == [.charger], "still plugged in")
        #expect(KeepAwakeTriggerPolicy.liftSnoozes([.charger], .init()).isEmpty, "unplugged: armed again")
        #expect(KeepAwakeTriggerPolicy.liftSnoozes([.agents], .init(agentsWorking: true)) == [.agents])
    }

    @Test func triggersRoundTripWithoutDuplicates() throws {
        let d = try #require(UserDefaults(suiteName: "agentbar-triggers-\(UUID().uuidString)"))
        KeepAwakePrefs.setTriggers(.init(agents: true, display: true, apps: ["a", "b", "a"], asking: true), d)
        #expect(KeepAwakePrefs.triggers(d) == .init(agents: true, display: true, apps: ["a", "b"], asking: true))
    }

    @Test func anAppAskingToStayAwakeHoldsAndNamesIt() {
        let s = KeepAwakeTriggerSettings(charger: true, asking: true)
        var c = KeepAwakeTriggerConditions(pluggedIn: true)
        #expect(KeepAwakeTriggerPolicy.hold(s, c, snoozed: [], appName: name)?.trigger == .charger)
        c.asking = ["Final Cut Pro"]
        let one = KeepAwakeTriggerPolicy.hold(s, c, snoozed: [], appName: name)
        #expect(one?.trigger == .asking)
        #expect(one?.because == "Final Cut Pro asks to stay awake")
        c.asking = ["caffeinate", "Safari"]
        #expect(KeepAwakeTriggerPolicy.hold(s, c, snoozed: [], appName: name)?.because
                == "caffeinate and 1 more asks to stay awake")
        #expect(KeepAwakeTriggerPolicy.hold(s, c, snoozed: [.asking], appName: name)?.trigger == .charger)
        #expect(KeepAwakeTriggerPolicy.liftSnoozes([.asking], .init()).isEmpty, "the export ended: armed again")
        #expect(KeepAwakeTriggerPolicy.hold(.init(), c, snoozed: [], appName: name) == nil, "off until switched on")
    }
}

@Suite struct AppSleepRequestsTests {
    private let idle = ["AssertType": "PreventUserIdleSystemSleep"]
    private let display = ["AssertType": "PreventUserIdleDisplaySleep"]

    @Test func systemDaemonsDoNotCountAppleAppsDo() {
        #expect(AppSleepRequests.owner(path: "/usr/sbin/coreaudiod") == nil)
        #expect(AppSleepRequests.owner(path: "/System/Library/CoreServices/powerd.bundle/powerd") == nil)
        #expect(AppSleepRequests.owner(path: "/System/Applications/Photos.app/Contents/MacOS/Photos")
                == "/System/Applications/Photos.app")
        #expect(AppSleepRequests.owner(path: "/Applications/Safari.app/Contents/XPCServices/x.xpc/Contents/MacOS/x")
                == "/Applications/Safari.app", "a helper stands for its app")
        #expect(AppSleepRequests.owner(path: "/usr/bin/caffeinate") == "/usr/bin/caffeinate")
        #expect(AppSleepRequests.owner(path: "") == nil)
    }

    @Test func onlySleepRequestsFromOthersCount() {
        let paths: [Int32: String] = [1: "/Applications/Final Cut Pro.app/Contents/MacOS/Final Cut Pro",
                                      2: "/usr/bin/caffeinate", 3: "/usr/sbin/coreaudiod",
                                      4: "/Applications/IINA.app/Contents/MacOS/IINA",
                                      5: "/Applications/AgentBar.app/Contents/MacOS/AgentBar",
                                      6: "/usr/bin/caffeinate"]
        let parents: [Int32: String] = [2: "/bin/zsh", 6: "/Users/me/.local/share/claude/versions/2.1.296"]
        let names = AppSleepRequests.asking([1: [idle], 2: [idle], 3: [idle], 4: [display], 5: [idle], 6: [idle]],
                                            ownPID: 5, path: { paths[$0] ?? "" },
                                            parentPath: { parents[$0] ?? "/sbin/launchd" })
        #expect(names == ["caffeinate", "Final Cut Pro"], "a video holding only the screen is not work")
        #expect(AppSleepRequests.asking([6: [idle]], ownPID: 5, path: { paths[$0] ?? "" },
                                        parentPath: { parents[$0] ?? "" }).isEmpty,
                "Claude Code's own caffeinate is agent work, which the hooks already see")
    }
}

@Suite struct AwakeLogTests {
    private func file() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("awake-\(UUID().uuidString).jsonl")
    }

    @Test func aStretchIsWrittenAtStartAndEndAndTheLastLineWins() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let log = AwakeLog(url: url)
        log.holding(.agents, now: t0)
        log.holding(.agents, now: t0.addingTimeInterval(60))  // same kind, same stretch
        log.holding(nil, now: t0.addingTimeInterval(3600))
        let all = AwakeLog.read(url: url)
        #expect(all.count == 1)
        #expect(all.first?.start == t0)
        #expect(all.first?.end == t0.addingTimeInterval(3600))
        #expect(all.first?.kind == .agents)
    }

    @Test func aTornLineCostsOnlyItself() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let ok = #"{"end":2000,"id":"a","kind":"timed","start":1000}"#
        try (ok + "\n" + #"{"end":30"# + "\n").write(to: url, atomically: true, encoding: .utf8)
        #expect(AwakeLog.read(url: url).map(\.id) == ["a"])
    }

    @Test func stretchesAreClippedToTheRange() {
        let s = [AwakeLog.Stretch(id: "a", start: t0, end: t0.addingTimeInterval(7200), kind: .agents),
                 AwakeLog.Stretch(id: "b", start: t0.addingTimeInterval(7200), end: t0.addingTimeInterval(9000),
                                  kind: .timed)]
        let range = DateInterval(start: t0.addingTimeInterval(3600), end: t0.addingTimeInterval(8000))
        let total = AwakeLog.total(s, in: range)
        #expect(total.all == 3600 + 800)
        #expect(total.agents == 3600)
    }

    @Test func pruneDropsAMonthOldStretch() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let now = t0.addingTimeInterval(40 * 86_400)
        let log = AwakeLog(url: url)
        log.holding(.timed, now: t0)
        log.holding(nil, now: t0.addingTimeInterval(60))
        log.holding(.agents, now: now.addingTimeInterval(-60))
        log.holding(nil, now: now)
        AwakeLog.prune(url: url, now: now)
        #expect(AwakeLog.read(url: url).map(\.kind) == [.agents])
    }
}

/// The countdown: picking "For 15 Minutes" has to show, to the second, how long
/// is left — 1.48.0 to 1.52.0 showed it nowhere you would look.
@Suite struct KeepAwakeStatusLineTests {
    private func line(_ mode: KeepAwakeMode?, _ sessions: [Session] = [], now: Date = t0,
                      since: Date? = t0, lastWorkAt: Date? = nil, battery: BatteryReading? = nil,
                      trigger: TriggerHold? = nil) -> KeepAwakeStatusLine {
        let d = KeepAwakePolicy.decide(inputs(mode, sessions, now: now, lastWorkAt: lastWorkAt,
                                              battery: battery, trigger: trigger))
        return KeepAwakeStatusLine.make(mode: mode, decision: d, since: since, lastWorkAt: lastWorkAt)
    }

    @Test func aClockFace() {
        #expect(KeepAwakePolicy.countdown(15 * 60) == "15:00")
        #expect(KeepAwakePolicy.countdown(14 * 60 + 59.2) == "15:00", "rounded up: never 0:00 while it holds")
        #expect(KeepAwakePolicy.countdown(65) == "1:05")
        #expect(KeepAwakePolicy.countdown(0.4) == "0:01")
        #expect(KeepAwakePolicy.countdown(-3) == "0:00")
        #expect(KeepAwakePolicy.countdown(3723) == "1:02:03")
    }

    @Test func aTimedChoiceCountsDownWithABar() {
        let end = t0.addingTimeInterval(15 * 60)
        let l = line(.until(end), now: t0.addingTimeInterval(5 * 60))
        #expect(l.on)
        #expect(l.endsAt == end)
        #expect(l.headline(now: t0.addingTimeInterval(5 * 60)) == "10:00 left")
        #expect(l.headline(now: t0.addingTimeInterval(5 * 60 + 1)) == "9:59 left")
        #expect(l.remainingFraction(now: t0.addingTimeInterval(5 * 60)) == 2.0 / 3)
        #expect(l.detail.hasPrefix("Until "))
        // No start (a relaunch from an older build): still counts, draws no bar.
        let noStart = line(.until(end), since: nil)
        #expect(noStart.headline(now: t0) == "15:00 left")
        #expect(noStart.remainingFraction(now: t0) == nil)
    }

    @Test func indefiniteCountsUp() {
        let l = line(.indefinite, now: t0.addingTimeInterval(3723))
        #expect(l.headline(now: t0.addingTimeInterval(3723.9)) == "On for 1:02:03")
        #expect(l.endsAt == nil)
        #expect(l.remainingFraction(now: t0) == nil)
        #expect(l.detail == "Until you turn it off")
    }

    @Test func agentsWorkingSayWhyAndTheGraceCountsDown() throws {
        let working = line(.whileAgentsWork, [try session([:])])
        #expect(working.clock == .none)
        #expect(working.headline(now: t0) == "Awake while 1 agent works")

        let done = line(.whileAgentsWork, [try session(["state": "done"])],
                        now: t0.addingTimeInterval(60), lastWorkAt: t0)
        #expect(done.title == "Agents done")
        #expect(done.headline(now: t0.addingTimeInterval(60)) == "4:00 left")
        #expect(done.remainingFraction(now: t0.addingTimeInterval(60)) == 0.8)

        let armed = line(.whileAgentsWork, now: t0.addingTimeInterval(3600))
        #expect(armed.headline(now: t0) == "Waiting for an agent to start")
    }

    @Test func pausedOffAndTriggersCountNothing() {
        let paused = line(.until(t0.addingTimeInterval(600)), battery: BatteryReading(onBattery: true, percent: 5))
        #expect(paused.paused)
        #expect(paused.clock == .none)
        #expect(paused.headline(now: t0) == "Paused — battery at 5%")
        #expect(line(nil) == .off)
        let held = line(nil, since: nil,
                        trigger: TriggerHold(trigger: .charger, mode: .indefinite, because: "the charger is in"))
        #expect(held.on)
        #expect(held.clock == .none, "no click started it, so there is nothing to count from")
        #expect(held.headline(now: t0) == "Awake while the charger is in")
    }
}

/// 3 h, 8 h and "Other…", a deadline that does not cut working agents off, what
/// happens when it ends, the reminder, closed-lid on battery and the CPU trigger.
@Suite struct KeepAwakeTimedTests {
    private func suite() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "agentbar-keepawake-timed-\(UUID().uuidString)"))
    }

    @Test func longerSpansAndOtherBecomeDeadlines() {
        #expect(KeepAwakeChoice.threeHours.mode(now: t0, untilMinutes: 0) == .until(t0.addingTimeInterval(3 * 3600)))
        #expect(KeepAwakeChoice.eightHours.mode(now: t0, untilMinutes: 0) == .until(t0.addingTimeInterval(8 * 3600)))
        #expect(KeepAwakeChoice.other.mode(now: t0, untilMinutes: 0, customMinutes: 95)
                == .until(t0.addingTimeInterval(95 * 60)))
        #expect(KeepAwakeChoice.matching(.until(t0), lastChoice: .other) == .other)
        #expect(KeepAwakeChoice.matching(.until(t0), lastChoice: .eightHours) == .eightHours)
        #expect(KeepAwakeChoice.other.title(untilMinutes: 0) == "Other…")
        #expect(KeepAwakeChoice.other.title(untilMinutes: 0, customMinutes: 90) == "For 1 h 30 min")
        #expect(KeepAwakeChoice.threeHours.title(untilMinutes: 0) == "For 3 Hours")
    }

    /// The menu's order, and the stored names a saved last choice is read back by.
    @Test func theOrderIsTheMenusAndOldNamesStillRead() throws {
        #expect(KeepAwakeChoice.allCases == [.whileAgentsWork, .fifteenMinutes, .thirtyMinutes, .oneHour, .twoHours,
                                             .threeHours, .eightHours, .untilTime, .other, .indefinite])
        for raw in ["whileAgentsWork", "fifteenMinutes", "thirtyMinutes", "oneHour", "twoHours", "untilTime",
                    "indefinite"] {
            #expect(KeepAwakeChoice(rawValue: raw) != nil, "\(raw)")
        }
        let d = try suite()
        KeepAwakePrefs.setLastChoice(.other, d)
        KeepAwakePrefs.setCustomMinutes(150, d)
        #expect(KeepAwakePrefs.lastChoice(d) == .other)
        #expect(KeepAwakePrefs.customMinutes(d) == 150)
        KeepAwakePrefs.setCustomMinutes(0, d)
        #expect(KeepAwakePrefs.customMinutes(d) == 1)
        KeepAwakePrefs.setCustomMinutes(99_999, d)
        #expect(KeepAwakePrefs.customMinutes(d) == 24 * 60)
        #expect(KeepAwakePrefs.customMinutes(try suite()) == 90)
    }

    @Test func thePickerTakesHoursAndMinutes() {
        #expect(KeepAwakeDurationPicker.minutes(hours: 2, minutes: 15) == 135)
        #expect(KeepAwakeDurationPicker.minutes(hours: 0, minutes: 0) == nil, "nothing is not a span")
        #expect(KeepAwakeDurationPicker.minutes(hours: 25, minutes: 0) == nil, "a day at most")
    }

    @Test func finishWorkAndTheEndActionDefaultAndRoundTrip() throws {
        let d = try suite()
        #expect(KeepAwakePrefs.settings(d).finishWork, "on unless switched off")
        #expect(KeepAwakePrefs.settings(d).endAction == .nothing)
        KeepAwakePrefs.setFinishWork(false, d)
        KeepAwakePrefs.setEndAction(.sleep, d)
        #expect(!KeepAwakePrefs.settings(d).finishWork)
        #expect(KeepAwakePrefs.settings(d).endAction == .sleep)
        d.set("nonsense", forKey: "keepAwakeEndAction")
        #expect(KeepAwakePrefs.settings(d).endAction == .nothing)
    }

    /// The deadline comes while an agent works: the Mac stays up until it is done,
    /// then for the grace, then the mode ends.
    @Test func aDeadlineHoldsOnForWorkingAgents() throws {
        let end = t0.addingTimeInterval(3600)
        let working = try session([:])
        let past = end.addingTimeInterval(120)
        let held = KeepAwakePolicy.decide(inputs(.until(end), [working, try session(["state": "tool"])],
                                                 now: past, lastWorkAt: past))
        #expect(held.assertion == .system)
        #expect(!held.expired)
        #expect(held.overtime == end)
        #expect(held.endsAt == nil, "nothing to count down while they work")
        #expect(held.reason == "Awake past \(KeepAwakePolicy.clock(end)) · 2 agents still working")

        let done = try session(["state": "done"])
        let grace = KeepAwakePolicy.decide(inputs(.until(end), [done], now: past.addingTimeInterval(60),
                                                  lastWorkAt: past))
        #expect(grace.assertion == .system)
        #expect(grace.endsAt == past.addingTimeInterval(KeepAwakePolicy.grace))
        #expect(grace.reason.hasPrefix("Awake past \(KeepAwakePolicy.clock(end)) · agents done"))

        let over = KeepAwakePolicy.decide(inputs(.until(end), [done],
                                                 now: past.addingTimeInterval(KeepAwakePolicy.grace + 1),
                                                 lastWorkAt: past))
        #expect(over.expired)
    }

    @Test func workThatStoppedBeforeTheDeadlineEarnsNoGrace() throws {
        let end = t0.addingTimeInterval(3600)
        let d = KeepAwakePolicy.decide(inputs(.until(end), [try session(["state": "done"])],
                                              now: end.addingTimeInterval(10), lastWorkAt: end.addingTimeInterval(-60)))
        #expect(d.expired)
    }

    @Test func switchedOffOrLetSleepTheDeadlineEndsOnTime() throws {
        let end = t0.addingTimeInterval(3600)
        let working = try session([:])
        let past = end.addingTimeInterval(1)
        var off = KeepAwakeSettings()
        off.finishWork = false
        #expect(KeepAwakePolicy.decide(inputs(.until(end), [working], now: past, settings: off)).expired)
        var letSleep = inputs(.until(end), [working], now: past)
        letSleep.letSleepAt = end
        #expect(KeepAwakePolicy.decide(letSleep).expired)
        letSleep.letSleepAt = end.addingTimeInterval(-3600)
        #expect(!KeepAwakePolicy.decide(letSleep).expired, "only the deadline it was said about")
    }

    /// A request nobody answers holds a deadline over for half an hour, not all night.
    @Test func aWaitingRequestHoldsAnOvertimeOnlyUntilItsCap() throws {
        let end = t0.addingTimeInterval(600)
        let waiting = try session(["state": "permission", "ts": 1_000])
        let i = inputs(.until(end), [waiting], now: end.addingTimeInterval(60), lastWorkAt: end.addingTimeInterval(60))
        #expect(KeepAwakePolicy.decide(i).overtime == end)
        #expect(KeepAwakePolicy.nextEvaluation(i) == t0.addingTimeInterval(KeepAwakePolicy.humanWaitCap))
    }

    @Test func theStatusLineSaysItIsPastTheDeadline() throws {
        let end = t0.addingTimeInterval(3600)
        let past = end.addingTimeInterval(60)
        let d = KeepAwakePolicy.decide(inputs(.until(end), [try session([:])], now: past, lastWorkAt: past))
        let l = KeepAwakeStatusLine.make(mode: .until(end), decision: d, since: t0, lastWorkAt: past)
        #expect(l.clock == .none)
        #expect(l.title == d.reason)
        #expect(l.detail.hasPrefix("Past \(KeepAwakePolicy.clock(end))"))
    }

    @Test func theReminderComesOnceInTheLastFiveMinutesWhileAgentsWork() {
        let end = t0.addingTimeInterval(3600)
        let near = end.addingTimeInterval(-4 * 60)
        #expect(KeepAwakePolicy.shouldRemind(mode: .until(end), working: 1, reminded: nil, now: near))
        #expect(!KeepAwakePolicy.shouldRemind(mode: .until(end), working: 0, reminded: nil, now: near),
                "an ending that cuts nothing off is not news")
        #expect(!KeepAwakePolicy.shouldRemind(mode: .until(end), working: 1, reminded: end, now: near), "once")
        #expect(KeepAwakePolicy.shouldRemind(mode: .until(end), working: 1, reminded: end.addingTimeInterval(-900),
                                             now: near), "a new deadline earns a new reminder")
        #expect(!KeepAwakePolicy.shouldRemind(mode: .until(end), working: 1, reminded: nil,
                                              now: end.addingTimeInterval(-6 * 60)), "too early")
        #expect(!KeepAwakePolicy.shouldRemind(mode: .until(end), working: 1, reminded: nil, now: end), "too late")
        #expect(!KeepAwakePolicy.shouldRemind(mode: .indefinite, working: 1, reminded: nil, now: near))
        #expect(KeepAwakePolicy.nextEvaluation(inputs(.until(end), now: end.addingTimeInterval(-5 * 60 - 30)))
                == end.addingTimeInterval(-5 * 60), "the look lands on the five-minute mark")
    }

    @Test func theReminderSaysWhatWillHappen() {
        let end = t0.addingTimeInterval(3600)
        let on = Notifier.awakeEndingText(end: end, working: 2, carriesOn: true)
        #expect(on.title == "Keep Awake ends at \(KeepAwakePolicy.clock(end))")
        #expect(on.body == "2 agents are still working. The Mac stays up until they finish, then sleeps.")
        #expect(Notifier.awakeEndingText(end: end, working: 1, carriesOn: false).body
                == "An agent is still working, and the Mac may sleep under them.")
    }

    /// "Sleep once agents are done": not under a working agent, not under a person
    /// at the keyboard, and given up when the person comes back.
    @Test func sleepAtTheEndWaitsForTheAgentsAndForNobodyToBeThere() {
        let end = t0
        let later = end.addingTimeInterval(20 * 60)
        #expect(KeepAwakePolicy.sleepAtEnd(endedAt: end, working: 1, lastWorkAt: later, humanIdle: 30 * 60,
                                           now: later) == .wait)
        #expect(KeepAwakePolicy.sleepAtEnd(endedAt: end, working: 0, lastWorkAt: later.addingTimeInterval(-60),
                                           humanIdle: 30 * 60, now: later) == .wait, "the grace first")
        #expect(KeepAwakePolicy.sleepAtEnd(endedAt: end, working: 0, lastWorkAt: end, humanIdle: 30 * 60,
                                           now: later) == .now)
        #expect(KeepAwakePolicy.sleepAtEnd(endedAt: end, working: 0, lastWorkAt: nil, humanIdle: 60,
                                           now: later) == .cancel, "someone used the Mac after it ended")
        #expect(KeepAwakePolicy.sleepAtEnd(endedAt: end, working: 0, lastWorkAt: nil, humanIdle: 2 * 60,
                                           now: end.addingTimeInterval(1)) == .wait,
                "left two minutes before the end: waits for the grace")
    }

    @Test func closedLidOnBatteryEndsInsteadOfPausing() {
        let low = BatteryReading(onBattery: true, percent: 15)
        let paused = KeepAwakePolicy.decide(inputs(.indefinite, battery: low))
        #expect(KeepAwakePolicy.endsOnBattery(lidOn: true, paused))
        #expect(!KeepAwakePolicy.endsOnBattery(lidOn: false, paused), "the lid open, a pause as before")
        let lowPower = KeepAwakePolicy.decide(inputs(.indefinite, lowPower: true))
        #expect(!KeepAwakePolicy.endsOnBattery(lidOn: true, lowPower))
        #expect(!KeepAwakePolicy.endsOnBattery(lidOn: true, KeepAwakePolicy.decide(inputs(.indefinite))))
    }

    @Test func theCPUMustStayBusyForTwoMinutesBothWays() {
        var m = CPUBusyMeter()
        var now = t0
        func step(_ p: Double) -> Bool {
            defer { now = now.addingTimeInterval(CPUBusyMeter.interval) }
            return m.step(percent: p, threshold: 60, now: now)
        }
        #expect(!step(90))
        #expect(!step(90))
        #expect(!step(30), "a dip starts the wait over")
        for _ in 0..<4 { #expect(!step(90)) }
        #expect(step(90), "two minutes above")
        #expect(step(10))
        #expect(step(10))
        #expect(step(10))
        #expect(step(10))
        #expect(!step(10), "two minutes below")
    }

    @Test func theLoadIsTheBusyShareBetweenTwoReadings() {
        let a = CPULoad.Ticks(busy: 100, total: 1000)
        #expect(CPULoad.percent(from: a, to: .init(busy: 400, total: 1500)) == 60)
        #expect(CPULoad.percent(from: a, to: a) == nil)
        #expect(CPULoad.ticks() != nil, "this Mac answers")
    }

    @Test func theCPUTriggerHoldsAndNamesItself() throws {
        var s = KeepAwakeTriggerSettings()
        s.cpu = true
        #expect(s.any)
        #expect(KeepAwakeTriggerPolicy.hold(s, .init(), snoozed: [], appName: { $0 }) == nil)
        let busy = KeepAwakeTriggerConditions(cpuBusy: true)
        let hold = try #require(KeepAwakeTriggerPolicy.hold(s, busy, snoozed: [], appName: { $0 }))
        #expect(hold.trigger == .cpu)
        #expect(KeepAwakePolicy.decide(inputs(nil, trigger: hold)).reason == "Awake while the CPU is busy")
        #expect(KeepAwakeTriggerPolicy.hold(s, busy, snoozed: [.cpu], appName: { $0 }) == nil)
        #expect(KeepAwakeTriggerPolicy.liftSnoozes([.cpu], .init()).isEmpty, "lifted once it calms down")

        let d = try suite()
        #expect(!KeepAwakePrefs.triggers(d).cpu, "off until switched on")
        #expect(KeepAwakePrefs.triggers(d).cpuThreshold == 60)
        s.cpuThreshold = 80
        KeepAwakePrefs.setTriggers(s, d)
        #expect(KeepAwakePrefs.triggers(d) == s)
    }
}

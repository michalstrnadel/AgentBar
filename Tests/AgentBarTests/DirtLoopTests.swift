import AppKit
import Foundation
import Testing
@testable import AgentBar

/// Dirt Loop: the physics, the rules, and that every track can be ridden to its end.
@Suite struct DirtLoopTests {
    private static let flat = DirtGround(heights: Array(repeating: 0, count: 3000))
    private static func level(_ flags: [Double] = [20], finish: Double = 500) -> DirtTrack {
        DirtTrack(id: "level", name: "Level", ground: flat, flags: flags, finish: finish, three: 30, two: 40)
    }
    private func store() throws -> UserDefaults { try #require(UserDefaults(suiteName: "agentbar-dirt-\(UUID().uuidString)")) }

    // MARK: - Physics

    @Test func theSameRideAt60And120AndInOneGo() {
        func ride(_ rate: Double) -> DirtLoop {
            var g = DirtLoop(); g.start(.openIssues)
            for i in 0..<Int(8 * rate) {
                let t = Double(i) / rate // keys change on whole 60ths, which both rates have
                g.input = DirtInput(gas: Int(t) % 4 != 3, brake: Int(t) % 4 == 3, lean: Int(t * 2) % 3 == 0 ? 1 : 0)
                g.step(dt: 1 / rate)
            }
            return g
        }
        let a = ride(60), b = ride(120), c = ride(60)
        #expect(a.bike == b.bike && a.clock == b.clock && a.falls == b.falls)
        #expect(a.bike == c.bike)
        #expect(a.clock == 8)
    }

    @Test func standingStillItStaysStill() {
        var b = DirtBike(at: 20, on: Self.flat)
        for _ in 0..<2400 { b.step(DirtInput(), on: Self.flat) }
        #expect(abs(b.frame.p.x - 20) < 0.05 && abs(b.frame.v.length) < 0.01 && abs(b.frame.angle) < 0.03)
        #expect(b.down == [true, true])
    }

    /// Nobody on the gas: it only ever loses energy, whatever it is dropped with.
    @Test func energyIsNeverMade() {
        var dice = SplitMix64(seed: 5)
        for _ in 0..<12 {
            let g = DirtTrack.production.ground
            var b = DirtBike(at: 20 + dice.unit() * 60, on: g)
            let v = Vec((dice.unit() - 0.5) * 30, 3 + dice.unit() * 8), spin = (dice.unit() - 0.5) * 10
            b.frame.v = v; b.frame.spin = spin
            for i in 0..<2 { b.wheels[i].v = v + Vec(-(b.wheels[i].p - b.frame.p).y, (b.wheels[i].p - b.frame.p).x) * spin }
            let most = b.energy + 1500 // and what its springs hold
            for _ in 0..<1200 {
                b.step(DirtInput(), on: g, limp: true)
                #expect(b.energy <= most)
                #expect(b.frame.p.x.isFinite && b.frame.v.length < 33)
            }
            #expect(b.energy < most)
        }
    }

    /// Thrown at walls and floors as fast as it can go, at any angle, no wheel gets under.
    @Test func nothingGoesThroughTheGround() {
        var b = DirtBuilder()
        b.run(30); b.step(6); b.run(20); b.kick(5, 4); b.step(-4); b.run(30)
        let g = b.ground
        var dice = SplitMix64(seed: 9), worst = 0.0, apart = 0.0
        for _ in 0..<60 {
            var bike = DirtBike(at: 8 + dice.unit() * 20, on: g)
            let v = Vec(dice.unit() * 34 - 4, -34 * dice.unit())
            bike.frame.p.y += 2; bike.frame.v = v
            for i in 0..<2 { bike.wheels[i].p.y += 2; bike.wheels[i].v = v }
            for _ in 0..<480 {
                bike.step(DirtInput(gas: true), on: g)
                for (i, w) in bike.wheels.enumerated() {
                    // Straight down is no measure at a cliff; the nearest ground is.
                    let (a, c) = g.touches(w.p, radius: DirtBike.wheelRadius, within: 0)
                    worst = max(worst, -(a?.gap ?? 0), -(c?.gap ?? 0))
                    apart = max(apart, ((w.p - bike.frame.p).length - DirtBike.axles[i].length))
                }
            }
        }
        #expect(worst < DirtBike.wheelRadius, "\(worst)")
        #expect(apart < 0.4, "\(apart)")
    }

    @Test func gasAloneKeepsItsFrontWheelNearTheGround() {
        var b = DirtBike(at: 20, on: Self.flat), top = 0.0, high = 0.0
        for _ in 0..<1200 { b.step(DirtInput(gas: true), on: Self.flat); top = max(top, b.speed); high = max(high, b.frame.angle) }
        #expect(top > 12 && top <= DirtBike.topSpeed + 0.3)
        #expect(high < 0.3 && !b.headDown)
    }

    /// Back with the gas goes over; the brake, or the weight forward in time, saves it.
    @Test func aWheelieCanBeSaved() {
        func pull(_ save: DirtInput?) -> (high: Double, fell: Bool, end: Double) {
            var b = DirtBike(at: 20, on: Self.flat), high = 0.0, saving = false
            for _ in 0..<1000 {
                if b.frame.angle > 0.7 { saving = true }
                b.step(saving ? save ?? DirtInput(gas: true, lean: 1) : DirtInput(gas: true, lean: 1), on: Self.flat)
                high = max(high, b.frame.angle)
                if b.headDown { return (high, true, b.frame.angle) }
            }
            return (high, false, b.frame.angle)
        }
        #expect(pull(nil).fell)
        for save in [DirtInput(brake: true), DirtInput(lean: -1)] {
            let p = pull(save)
            #expect(p.high > 0.7 && !p.fell && abs(p.end) < 0.2, "\(p)")
        }
    }

    @Test func theWeightTurnsItBothWaysInTheAir() {
        for way in [1.0, -1] {
            var b = DirtBike(at: 20, on: Self.flat)
            b.frame.p.y += 40; for i in 0..<2 { b.wheels[i].p.y += 40 }
            for _ in 0..<240 { b.step(DirtInput(lean: way), on: Self.flat) }
            #expect(b.airborne && b.frame.angle * way > 4 && b.frame.angle * way < 7)
        }
    }

    /// Level it is ridden away; on the front wheel it throws the rider off.
    @Test func howItLandsDecides() {
        func drop(_ angle: Double) -> Bool {
            var b = DirtBike(at: 20, on: Self.flat)
            let c = b.frame.p
            b.frame.angle = angle; b.frame.p.y += 3; b.frame.v = Vec(10, 0)
            for i in 0..<2 { b.wheels[i].p = c + Vec(0, 3) + DirtBike.axles[i].turned(angle); b.wheels[i].v = Vec(10, 0) }
            for _ in 0..<700 { b.step(DirtInput(), on: Self.flat); if b.headDown { return true } }
            return false
        }
        #expect(!drop(0) && !drop(0.4) && !drop(-0.35))
        #expect(drop(-1.3) && drop(2))
    }

    // MARK: - Rules

    @Test func theClockWaitsForTheGas() {
        var g = DirtLoop()
        g.step(dt: 1)
        #expect(g.phase == .title && g.clock == 0)
        g.start(Self.level())
        for _ in 0..<60 { g.step(dt: 1 / 60) }
        #expect(g.phase == .ready && g.clock == 0)
        g.input.gas = true
        g.step(dt: 1 / 60)
        #expect(g.phase == .riding && g.clock > 0)
        g.step(dt: 30)
        #expect(g.clock < 0.1) // a long frame is a short one
    }

    @Test func turnsAreCountedBothWays() {
        #expect(DirtLoop.flips(0) == 0 && DirtLoop.flips(3) == 0 && DirtLoop.flips(-4.5) == 0)
        #expect(DirtLoop.flips(2 * .pi) == 1 && DirtLoop.flips(-2 * .pi) == 1 && DirtLoop.flips(5.4) == 1)
        #expect(DirtLoop.flips(4 * .pi) == 2 && DirtLoop.flips(-4 * .pi) == 2)
    }

    /// Off a ramp and round, backwards and forwards, and the clock is a second kinder.
    @Test(arguments: [1.0, -1]) func aLandedFlipTakesASecondOff(_ way: Double) {
        var b = DirtBuilder()
        b.run(40); b.kick(12, 5, steep: 2); b.step(-5); b.run(6); b.step(-6); b.run(120)
        var g = DirtLoop(); g.start(b.track("t", "t", three: 1, two: 2))
        var got = 0
        for _ in 0..<1200 where got == 0 && g.falls == 0 {
            if g.bike.airborne, g.airTime > 0.05 {
                // Lets go of the turn in time to come out level: the ramp's 40 degrees are given.
                let spin = g.bike.frame.spin * way, left = 2 * .pi - way * 0.7 - g.turned * way - max(0, spin) * spin / (2 * DirtBike.spinPull)
                g.input = DirtInput(lean: left > 0 ? way : spin > 0.4 ? -way : 0)
            } else { g.input = DirtInput(gas: true) }
            got += g.step(dt: 1 / 60).flips
        }
        #expect(got == 1 && g.flips == 1 && g.falls == 0)
        #expect(abs(g.seconds - (g.clock - 1)) < 1e-9)
    }

    @Test func aFallGoesBackToTheLastFlagWithinASecond() {
        var g = DirtLoop(); g.start(Self.level([20, 60, 300]))
        g.input.gas = true
        while g.bike.frame.p.x < 80 { g.step(dt: 1 / 60) }
        #expect(g.flagsPassed == 1)
        g.input = DirtInput(brake: true)
        while g.bike.speed > 1 { g.step(dt: 1 / 60) }
        g.input = DirtInput(gas: true, lean: 1)
        var fell = false
        for _ in 0..<600 where !fell { fell = g.step(dt: 1 / 60).fell }
        #expect(fell && g.falls == 1 && g.thrown != nil)
        g.input = DirtInput()
        var frames = 0
        while g.phase != .riding { g.step(dt: 1 / 60); frames += 1 }
        #expect(frames <= 49)
        #expect(g.thrown == nil && abs(g.bike.frame.p.x - 60) < 0.2 && g.flips == 0)
        #expect(abs(g.seconds - g.clock - DirtLoop.fallCost) < 1e-9)
    }

    @Test func aNewPressOfTheGasIsQuicker() {
        var g = DirtLoop(); g.start(Self.level())
        g.input = DirtInput(gas: true, lean: 1)
        while g.falls == 0 { g.step(dt: 1 / 60) }
        for _ in 0..<20 { g.step(dt: 1 / 60) }
        if case .fallen = g.phase {} else { Issue.record("held gas must not count as a new press") }
        g.input = DirtInput(); g.step(dt: 1 / 60)
        g.input.gas = true; g.step(dt: 1 / 60)
        #expect(g.phase == .riding)
    }

    @Test func aPitIsAFall() {
        var b = DirtBuilder()
        b.run(20); b.pit(12); b.run(60)
        var g = DirtLoop(); g.start(b.track("t", "t", three: 1, two: 2))
        g.input.gas = true
        for _ in 0..<900 where g.falls == 0 { g.step(dt: 1 / 60) }
        #expect(g.falls == 1)
    }

    @Test func theBestTimeIsTheLowest() throws {
        let d = try store(), t = DirtTrack.firstCommit
        #expect(DirtLoop.Prefs.best(t, d) == nil && DirtLoop.Prefs.stars(t, d) == 0 && DirtLoop.Prefs.next(d) == 0)
        #expect(DirtLoop.Prefs.record(28, t, d))
        #expect(!DirtLoop.Prefs.record(29, t, d))
        #expect(DirtLoop.Prefs.stars(t, d) == 2)
        #expect(DirtLoop.Prefs.record(20, t, d))
        #expect(DirtLoop.Prefs.best(t, d) == 20 && DirtLoop.Prefs.stars(t, d) == 3 && DirtLoop.Prefs.allStars(d) == 3)
        #expect(DirtLoop.Prefs.best(.openIssues, d) == nil && DirtLoop.Prefs.next(d) == 1)
        #expect(DirtLoop.Prefs.record(metres: 400, d) && !DirtLoop.Prefs.record(metres: 300, d))
        #expect(DirtLoop.say(23.419) == "23.41 s" && DirtLoop.say(63.05) == "1:03.05")
    }

    // MARK: - The tracks

    private func ride(_ t: DirtTrack, limit: Double = 90) -> DirtLoop {
        var g = DirtLoop(), r = DirtRider()
        g.start(t)
        while g.phase != .over, g.clock < limit { g.input = r.input(for: g); g.step(dt: 1 / 60) }
        return g
    }

    /// Without a fall, and in a time that earns three stars, so three stars can be had.
    @Test(arguments: DirtTrack.all.map(\.id)) func everyTrackCanBeFinished(_ id: String) throws {
        let t = try #require(DirtTrack.all.first { $0.id == id }), g = ride(t)
        print("Dirt Loop: \(t.name) \(Int(t.finish! - t.flags[0])) m in \(DirtLoop.say(g.seconds)), three stars \(t.three), two \(t.two)")
        #expect(g.phase == .over && g.falls == 0)
        #expect(t.stars(g.seconds) == 3 && g.clock > 20 && g.clock < 60)
    }

    /// Every flag leaves enough run-up for what comes after it.
    @Test(arguments: DirtTrack.all.map(\.id)) func everyFlagIsAPlaceToGoOnFrom(_ id: String) throws {
        let t = try #require(DirtTrack.all.first { $0.id == id })
        for i in t.flags.indices.dropFirst() {
            var u = t
            u.flags = Array(t.flags[i...])
            #expect(ride(u).phase == .over && ride(u).falls == 0, "\(t.name), flag \(i)")
            #expect(abs(t.ground.slope(t.flags[i])) < 0.01)
        }
    }

    @Test func theSecondTrackHasRoomForAFlip() {
        var g = DirtLoop(), r = DirtRider(showy: true)
        g.start(.openIssues)
        while g.phase != .over, g.clock < 60 { g.input = r.input(for: g); g.step(dt: 1 / 60) }
        #expect(g.flips >= 1 && g.falls == 0)
    }

    @Test func theEndlessTrackGoesOnAndIsTheSameForTheSameSeed() {
        var one = DirtEndless(seed: 4), other = DirtEndless(seed: 4)
        one.grow(to: 900); other.grow(to: 400); other.grow(to: 900)
        #expect(one == other && one.builder.ground != { var e = DirtEndless(seed: 5); e.grow(to: 900); return e.builder.ground }())
        for seed in 1...3 as ClosedRange<UInt64> {
            var g = DirtLoop(), r = DirtRider()
            g.startEndless(seed: seed)
            while g.phase != .over, g.metres < 1200, g.clock < 200 { g.input = r.input(for: g); g.step(dt: 1 / 60) }
            #expect(g.metres >= 1200, "seed \(seed) ended at \(g.metres)")
        }
    }

    @Test func withoutAnEndTheFirstFallIsTheLast() throws {
        let d = try store()
        var g = DirtLoop(); g.startEndless(seed: 2)
        g.input = DirtInput(gas: true, lean: 1)
        for _ in 0..<1200 where g.phase != .over { g.step(dt: 1 / 60) }
        #expect(g.phase == .over && g.falls == 1)
        #expect(g.record(d) == (g.metres > 0))
    }

    @Test func theControlsAreShownOnceAndOnlyUntilTheyAreUsed() {
        var g = DirtLoop(), l = DirtLessons(known: false)
        g.start(.firstCommit)
        _ = l.update(g, dt: 0.1)
        #expect(l.now == .gas)
        g.input.gas = true
        var known = false
        for _ in 0..<240 { g.step(dt: 1 / 60); _ = l.update(g, dt: 1 / 60) }
        #expect(l.now == .lean)
        g.input.lean = 0.2
        for _ in 0..<40 where !known { known = l.update(g, dt: 1 / 60) }
        #expect(known && l.now == nil)
    }
}

/// The game in the island: its clock, its keys and what it draws.
@Suite @MainActor struct DirtLoopViewTests {
    private func view() throws -> DirtLoopView {
        let d = try #require(UserDefaults(suiteName: "agentbar-dirt-view-\(UUID().uuidString)"))
        return DirtLoopView(defaults: d)
    }
    private func key(_ code: UInt16, _ s: String = "", up: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!
    }

    @Test func noClockUnlessItIsPlayed() throws {
        let v = try view()
        #expect(!v.clockExists)
        v.resume(); #expect(v.clockExists)
        v.start(0)
        v.keyDown(with: key(126))
        v.advance(dt: 1 / 60)
        #expect(v.game.phase == .riding && v.game.input.gas)
        v.pause() // what the island does when the panel loses the keys, and when it steps aside
        #expect(!v.clockExists && v.paused && !v.game.input.gas)
        let then = v.game.clock
        v.advance(dt: 1 / 60)
        #expect(v.game.clock == then)
        v.keyDown(with: key(126)) // the gas does not resume it
        #expect(v.paused)
        var asked = false
        v.onWantsKeys = { asked = true }
        v.keyDown(with: key(49))
        #expect(!v.paused && asked && v.clockExists)
        v.stop()
        #expect(!v.clockExists)
    }

    @Test func escGivesTheKeysBackFromEverywhere() throws {
        let v = try view()
        var closed = 0
        v.onClose = { closed += 1 }
        v.keyDown(with: key(53))
        v.start(1); v.keyDown(with: key(53))
        v.pause(); v.keyDown(with: key(53))
        #expect(closed == 3)
    }

    @Test func bothSetsOfKeysRide() throws {
        let v = try view()
        v.start(0)
        for (gas, brake, back, forward) in [(126, 125, 123, 124), (13, 1, 0, 2)] as [(UInt16, UInt16, UInt16, UInt16)] {
            v.keyDown(with: key(gas)); #expect(v.game.input.gas)
            v.keyUp(with: key(gas, up: true)); v.keyDown(with: key(brake)); #expect(v.game.input.brake && !v.game.input.gas)
            v.keyUp(with: key(brake, up: true)); v.keyDown(with: key(back)); #expect(v.game.input.lean == 1)
            v.keyDown(with: key(forward)); #expect(v.game.input.lean == 0)
            v.keyUp(with: key(back, up: true)); #expect(v.game.input.lean == -1)
            v.keyUp(with: key(forward, up: true)); #expect(v.game.input == DirtInput())
        }
    }

    @Test func theListAndTheEndCanBeRead() throws {
        let v = try view()
        #expect(v.accessibilityChildren()?.count == DirtTrack.all.count + 2)
        v.keyDown(with: key(125))
        #expect(v.pick == 1 && (v.accessibilityValue() as? String)?.contains("Open Issues") == true)
        v.keyDown(with: key(18, "1"))
        #expect(v.game.track.id == "first-commit" && v.game.phase == .ready)
        v.ride(DirtRider()) { $0.phase == .over }
        let said = v.accessibilityValue() as? String ?? ""
        #expect(said.contains("3 of 3 stars") && said.contains("a new best"), "\(said)")
        v.keyDown(with: key(36))
        #expect(v.game.track.id == "open-issues" && v.game.phase == .ready)
    }

    @Test func itRendersOffscreenAndQuickly() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dirt-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(DirtLoopView.renderForVerification(to: url))
        #expect(try #require(NSImage(contentsOf: url)).size.width > DirtLoopView.size.width * 3)

        let v = try view()
        v.start(1); v.ride(DirtRider()) { $0.progress > 0.3 }
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        // The middle one: a busy Mac takes some frames away, and that is not the drawing.
        let each = (0..<61).map { _ -> Double in
            let from = CACurrentMediaTime()
            v.advance(dt: 1 / 60); v.cacheDisplay(in: v.bounds, to: rep)
            return CACurrentMediaTime() - from
        }.sorted()[30]
        print("Dirt Loop: a frame in the island, \(rep.pixelsWide)x\(rep.pixelsHigh): \(each * 1000) ms")
        #expect(each < 0.008)
    }
}

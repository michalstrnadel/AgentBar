import Foundation
import Testing
@testable import AgentBar

@Suite struct PauseSwitchTests {
    private func temp(_ body: String?) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("paused-\(UUID().uuidString)")
        if let body { try? Data(body.utf8).write(to: url) }
        return url
    }

    @Test func noFileIsNotPaused() {
        #expect(PauseSwitch.read(temp(nil)) == PauseSwitch.State())
    }

    @Test func aBrokenFileStillStops() {
        // The hooks read only that the file exists; the app must agree with them.
        #expect(PauseSwitch.read(temp("not json")).paused)
        #expect(PauseSwitch.read(temp("")).paused)
    }

    @Test func readsWhenAndWhatWasFrozen() {
        let s = PauseSwitch.read(temp(#"{"since":10000,"via":"cli","frozen":[{"pid":1},{"pid":2}]}"#))
        #expect(s.paused)
        #expect(s.frozen == 2)
        #expect(s.since == Date(timeIntervalSince1970: 10))
    }

    @Test func words() {
        #expect(PauseSwitch.headline(agents: 1) == "Stopped · 1 agent")
        #expect(PauseSwitch.headline(agents: 3) == "Stopped · 3 agents")
        let now = Date(timeIntervalSince1970: 10_000)
        let s = PauseSwitch.State(paused: true, since: Date(timeIntervalSince1970: 9_880), frozen: 1)
        #expect(PauseSwitch.detail(s, now: now).hasPrefix("Every tool call is refused · 1 running command frozen"))
    }

    @Test func aTripSaysWhichWire() {
        var s = PauseSwitch.State(paused: true)
        s.via = "tripwire:canary"
        #expect(PauseSwitch.detail(s).hasPrefix("A decoy secret showed up"))
        s.via = "cli"
        #expect(PauseSwitch.detail(s).hasPrefix("Every tool call is refused"))
    }

    @Test func theMenuOffersTheOtherHalf() {
        #expect(AppMenuModel.stopSection(paused: false).first?.action == .stopAll)
        #expect(AppMenuModel.stopSection(paused: true).first?.action == .resumeAll)
    }
}

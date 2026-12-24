import Foundation
import Testing
@testable import AgentBar

/// What the iPhone app, sharing and one-use computers cost a Mac that uses none of them:
/// no listener, no timer of theirs, no folder. By hand, because it starts the real ones:
///   AGENTBAR_IDLE_TEST=1 AGENTBAR_HOME=<an empty folder> swift test --filter IdleTests
@Suite struct IdleTests {
    @Test @MainActor func nothingRunsUntilItIsSwitchedOn() async throws {
        guard ProcessInfo.processInfo.environment["AGENTBAR_IDLE_TEST"] == "1", AgentBarHome.isSandbox else { return }
        let root = AgentBarHome.root()
        PhoneHub.shared.start()
        PageShare.shared.start()
        Desks.shared.start()
        ComputerSettings.shared.begin()
        try await Task.sleep(nanoseconds: 7_000_000_000)   // past the push's own late start
        PhoneHub.shared.changed()
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).isEmpty)
        #expect(PhoneHub.shared.connected.isEmpty && PhoneHub.shared.offer == nil)
        #expect(!ListeningSockets.scan().contains { $0.pid == getpid() })
        #expect(Mirror(reflecting: Computers.shared).descendant("timer").map { "\($0)" } == "nil")
        #expect(Mirror(reflecting: PhoneHub.shared.push).descendant("timer").map { "\($0)" } == "nil")
        #expect(Mirror(reflecting: PageShare.shared).descendant("timer").map { "\($0)" } == "nil")
        #expect(AppMenuModel.shareSection(PageShare.shared.shares).isEmpty && ComputerMenu.shared.items().isEmpty)
        // `agentbar show` has no switch: a watched folder, and one look a minute.
        ShowInbox.shared.start()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["shows"])
        ShowInbox.shared.stop()
    }
}

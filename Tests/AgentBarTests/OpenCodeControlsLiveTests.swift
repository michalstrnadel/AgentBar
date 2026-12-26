import Foundation
import Testing
@testable import AgentBar

/// Against a real OpenCode 2 with AgentBar's plugin and a session that is not working:
/// `AGENTBAR_HOME=<its state folder, mods/config.json {"prompts": true}> AGENTBAR_OPENCODE_SESSION=<its id>`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["AGENTBAR_OPENCODE_SESSION"] != nil)) struct OpenCodeControlsLiveTests {
    @Test @MainActor func aRunningSessionChangesAndIsCompacted() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["AGENTBAR_OPENCODE_SESSION"])
        func now() -> LinkControls? { Session(fileURL: AgentBarHome.url("state.d", isDirectory: true).appendingPathComponent(id + ".json")).flatMap(AgentControls.openCode) }
        func pick(_ c: LinkControl) async throws {
            #expect(now()?.offers(c) == true)
            #expect(await withCheckedContinuation { r in PhonePrompts.hand(["control": AgentControls.body(c)], to: id, id: UUID().uuidString) { r.resume(returning: $0) } })
            for _ in 0..<100 where now()?.last?.what != c { try await Task.sleep(for: .milliseconds(200)) }
            #expect(now()?.last?.what == c && now()?.last?.ok == true, Comment(rawValue: "\(c)"))
        }
        let first = try #require(now())
        print("before:", first.modelName, first.effort ?? "-", first.models.map(\.id), first.efforts)
        let effort = try #require(first.efforts.last { $0 != first.effort })
        try await pick(.effort(effort))
        #expect(now()?.effort == effort)
        let model = try #require(first.models.first { $0.id != first.model })
        try await pick(.model(model.id))
        #expect(now()?.model == model.id && now()?.modelName == model.name)
        try await pick(.compact)
        #expect(now()?.compacting == false)
        print("after:", now() as Any)
    }
}

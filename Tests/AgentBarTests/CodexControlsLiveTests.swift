import Foundation
import Testing
@testable import AgentBar

/// Against a real Codex: a throwaway CODEX_HOME with `codex app-server --listen unix://` and a
/// plain `codex` running in it. `AGENTBAR_CODEX_HOME=<it> AGENTBAR_CODEX_THREAD=<its id>`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["AGENTBAR_CODEX_THREAD"] != nil)) struct CodexControlsLiveTests {
    @Test @MainActor func aRunningSessionChangesAndIsCompacted() async throws {
        let env = ProcessInfo.processInfo.environment
        let codex = CodexControls(home: URL(fileURLWithPath: try #require(env["AGENTBAR_CODEX_HOME"])))
        codex.onChange = {}
        let s = try AgentControlsTests.row(try #require(env["AGENTBAR_CODEX_THREAD"]), "codex")
        func until(_ what: String, _ ok: () -> Bool) async throws {
            for _ in 0..<150 where !ok() { try await Task.sleep(for: .milliseconds(200)) }
            #expect(ok(), Comment(rawValue: what))
        }
        codex.follow([s])
        try await until("seen") { codex.controls(for: s) != nil }
        let first = try #require(codex.controls(for: s))
        print("before:", first.modelName, first.effort ?? "-", first.models.map(\.id), first.efforts)
        let model = try #require(first.models.first { $0.id != first.model }), effort = first.effort == "low" ? "high" : "low"
        codex.take(.model(model.id), for: s, id: "a")
        codex.take(.effort(effort), for: s, id: "b")
        try await until("changed") { let c = codex.controls(for: s); return c?.model == model.id && c?.effort == effort }
        codex.take(.compact, for: s, id: "c")
        try await until("compacted") { codex.controls(for: s)?.last?.what == .compact }
        #expect(codex.controls(for: s)?.last?.ok == true)
        #expect(codex.controls(for: s)?.compacting == false && codex.waits.isEmpty)
        print("after:", codex.controls(for: s) as Any)
    }
}

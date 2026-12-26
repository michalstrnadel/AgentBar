import Foundation
import Testing
@testable import AgentBar

/// Two tasks and a follow-up all the way: the real list, the real background sessions and
/// an agent that is only a script (`Scripts/test/tasks-live.sh`). Off in an ordinary run: it
/// needs a state folder of its own. Nothing opens on the screen.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["AGENTBAR_TASKS_TEST"] == "1" && AgentBarHome.isSandbox))
struct TaskQueueLiveTests {
    @Test @MainActor func oneAfterAnotherWithARealAgentsPart() async throws {
        let state = AgentBarHome.url("state.d", isDirectory: true)
        func sessions() -> [Session] {
            ((try? FileManager.default.contentsOfDirectory(at: state, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }.compactMap { Session(fileURL: $0) }
        }
        AgentActions.currentSessions = sessions
        Desks.shared.binary = DeskTests.Place.binary
        defer { Desks.shared.all.forEach(Desks.shared.end) }
        let repo = try #require(ProcessInfo.processInfo.environment["AGENTBAR_TASKS_REPO"])
        let agent = try #require(Launcher.launchableAgents().first { $0.id == "qwen" })
        // The script, and nothing real by that name.
        try #require(Launcher.resolve(agent.cli!)?.contains("agentbar-tasks") == true)

        func look(_ q: TaskQueue) { Desks.shared.observe(sessions(), []); q.observe() }
        func until(_ q: TaskQueue, _ s: Double = 90, _ what: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(s)
            while Date() < end { look(q); if what() { return true }; try? await Task.sleep(for: .milliseconds(200)) }
            return false
        }
        let q = TaskQueue(), project = PhoneStart.id(repo)
        look(q)
        for t in ["first", "second"] { #expect(q.change(.add(LinkTaskDraft(text: t, agent: "qwen", project: project)), via: "mac").ok) }
        #expect(await until(q) { q.tasks.first?.state == .working && q.tasks.first?.session != nil })
        #expect(q.tasks[1].state == .waiting)

        // As if AgentBar had gone away in the middle of handing it over: the desk is the proof.
        let id = q.tasks[0].id, store = TaskStore()
        var page = store.load()
        page.tasks[0].state = .handing; page.tasks[0].desk = nil; page.tasks[0].session = nil
        #expect(store.save(page))
        let after = TaskQueue()
        after.start()
        #expect(after.tasks.first { $0.id == id }?.state == .working && after.tasks.first { $0.id == id }?.desk == q.tasks[0].desk)

        // A follow-up into the first one's own session, while the second starts another.
        let s = try #require(q.tasks[0].session)
        #expect(after.change(.add(LinkTaskDraft(text: "and then this", agent: "qwen", project: project, follows: s)), via: "mac").ok)
        let all = await until(after) { after.tasks.allSatisfy { $0.state == .done } }
        #expect(all, "\(after.tasks.map { "\($0.text): \($0.state) \($0.why)" })")
        #expect(after.tasks.map(\.result) == ["Did first", "Did second", "Did and then this"])

        let took = try String(contentsOf: AgentBarHome.url("took.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(took.sorted() == ["and then this", "first", "second"], "each of them once")
        DecisionLedger.shared.flush()
        let rows = try String(contentsOf: AgentBarHome.url("decisions.jsonl"), encoding: .utf8)
        #expect(rows.contains("Lined-up task started: first") && rows.contains("Lined-up prompt sent: and then this"))
        print("took: \(took)")
    }
}

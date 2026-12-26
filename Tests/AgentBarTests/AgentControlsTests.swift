import Cocoa
import Testing
@testable import AgentBar

/// Effort, model and compaction of a running agent: what a session is said to offer, and
/// that nothing else gets through.
@Suite(.serialized) struct AgentControlsTests {
    private func session(_ controls: [String: Any]?, prompts: Bool = true, agent: String = "claude") throws -> Session {
        var o: [String: Any] = ["v": 1, "session_id": "s1", "agent": "claude", "ts": 1_798_000_000, "prompts": prompts, "context": ["percent": 88]]
        o["controls"] = controls
        let r = try #require(ModReport.decode(JSONSerialization.data(withJSONObject: o), sessionId: "s1"))
        var s = try Self.row("s1", agent)
        s.takesPrompts = r.prompts
        s.control = r.control
        s.contextPercent = 88
        return s
    }

    static func row(_ id: String, _ agent: String) throws -> Session {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-controls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(id + ".json")
        try Data(#"{"agent":"\#(agent)","state":"thinking","started":true,"project":"p","cwd":"/nowhere","ts":1798000000}"#.utf8).write(to: url)
        return try #require(Session(fileURL: url))
    }

    private let full: [String: Any] = ["tunes": true, "models": ["opus", "sonnet"], "model": "claude-opus-5-6", "effort": "medium", "waits": []]

    @Test func offersWhatTheSessionSays() throws {
        let c = try #require(AgentControls.claude(session(full), ran: { _, _ in nil }))
        #expect(c.effort == "medium" && c.efforts == ["low", "medium", "high", "xhigh", "max"])
        #expect(c.model == "opus" && c.modelName == "Opus 5.6" && c.models.map(\.name) == ["Opus", "Sonnet"])
        #expect(c.compacts && c.waits.isEmpty && c.last == nil && c.note == nil)
        #expect(c.offers(.effort("max")) && c.offers(.model("sonnet")) && c.offers(.compact))
        for bad in [LinkControl.effort("ultra"), .effort("max\n/clear"), .model("haiku"), .model("opus --x"), .cancel(.model)] { #expect(!c.offers(bad)) }
    }

    @Test func aPickShowsAndWhatItRanWithWins() throws {
        var o = full
        o["picked"] = ["model": "sonnet", "effort": "max"]
        o["last"] = ["id": "x", "kind": "effort", "value": "max", "ok": true, "ts": 1_798_000_000]
        let s = try session(o)
        let set = try #require(AgentControls.claude(s, ran: { _, _ in nil }))
        #expect(set.effort == "max" && set.model == "sonnet" && set.modelName == "Sonnet")
        #expect(set.last?.what == .effort("max") && set.last?.ok == true)
        let held = try #require(AgentControls.claude(s, ran: { _, _ in ("claude-sonnet-5-6", "high") }))
        #expect(held.effort == "high" && held.modelName == "Sonnet 5.6")
        #expect(held.note == "Set to max, but Claude Code runs it at high")
    }

    /// An answer under way when the effort was changed ran with the old one, and that is no news.
    @Test func anAnswerFromBeforeThePickSaysNothing() throws {
        var o = full
        o["last"] = ["id": "x", "kind": "effort", "value": "max", "ok": true, "ts": 1_798_000_000]
        o["picked"] = ["effort": "max", "since": 0]
        let c = try #require(AgentControls.claude(session(o), ran: { _, _ in ("claude-opus-5-6", "medium") }))
        #expect(c.effort == "max" && c.soon == true && c.note == nil)
        // A message sent into the running turn took it along.
        #expect(try #require(AgentControls.claude(session(o), ran: { _, _ in ("claude-opus-5-6", "max") })).soon == nil)
        o["picked"] = ["effort": "max", "since": 1_798_000_009.5]
        var asked = 0.0
        _ = try AgentControls.claude(session(o), ran: { asked = $1; return nil })
        #expect(asked == 1_798_000_009.5)
    }

    @Test func aModelHasItsOwnLevels() {
        #expect(AgentControls.levels("claude-opus-4-6") == ["low", "medium", "high", "max"])
        #expect(AgentControls.levels("claude-haiku-4-5-20251001").isEmpty)
        #expect(AgentControls.levels("sonnet").count == 5)
        #expect(AgentControls.name(model: "claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(AgentControls.name(model: "claude-opus-5-6[1m]") == "Opus 5.6")
    }

    @Test func aSessionThatCannotTuneSaysWhy() throws {
        let c = try #require(AgentControls.claude(session(["tunes": false, "models": [], "model": "claude-opus-5-6"])))
        #expect(c.efforts.isEmpty && c.models.isEmpty && c.compacts)
        #expect(c.note?.contains("started again") == true)
    }

    @Test func anOldModOrTheSwitchOffOffersNothing() throws {
        #expect(try AgentControls.claude(session(nil)) == nil)
        #expect(try AgentControls.claude(session(full, prompts: false)) == nil)
        for a in ["gemini", "cursor", "copilot", "antigravity", "qwen", "opencode"] { #expect(try AgentControls.controls(for: session(full, agent: a)) == nil) }
    }

    @Test func rubbishInTheSidecarIsNotAControl() throws {
        let s = try session(["tunes": 1, "models": ["opus; rm", 3, "sonnet"], "model": "a b", "effort": "high\n", "waits": [["kind": "shell"], ["kind": "effort"], ["kind": "compact"]],
                             "last": ["kind": "teleport", "ok": true]])
        let r = try #require(s.control)
        #expect(!r.tunes && r.models == ["sonnet"] && r.model.isEmpty && r.effort.isEmpty && r.last == nil)
        #expect(try #require(AgentControls.claude(s)).waits == [.compact])
    }

    @Test func readsWhatAnAnswerRanWith() {
        let rows = AgentControls.rows("""
        {"type":"assistant","timestamp":"2026-12-25T10:00:00.000Z","effort":"high","message":{"model":"claude-opus-5-6"}}
        {"type":"assistant","isSidechain":true,"timestamp":"2026-12-25T10:00:01.000Z","effort":"low","message":{"model":"claude-haiku-5-5"}}
        {"type":"user","timestamp":"2026-12-25T10:00:02.000Z","text":"\\"effort\\""}
        """)
        #expect(rows.count == 1 && rows[0].effort == "high" && rows[0].model == "claude-opus-5-6")
    }

    // MARK: - The wire

    @Test func onlyACancelGoesWithoutAFace() {
        for c in [LinkControl.effort("low"), .model("opus"), .compact] { #expect(LinkAction.control(session: "s", c).needsProof) }
        #expect(!LinkAction.control(session: "s", .cancel(.compact)).needsProof)
    }

    @Test func anOlderSideReadsTheNewPictureAndTheOtherWayRound() throws {
        var s = PhoneSnapshot.session(try session(full), promptBlock: nil)
        s.controls = AgentControls.claude(try session(full), ran: { _, _ in nil })
        let new = LinkProtocol.encode(s)
        #expect(LinkProtocol.decode(LinkSession.self, new) == s)
        var old = try #require(JSONSerialization.jsonObject(with: new) as? [String: Any])
        old["controls"] = nil
        #expect(try LinkProtocol.decode(LinkSession.self, JSONSerialization.data(withJSONObject: old))?.controls == nil)
        // A Mac that does not know the action does nothing with it.
        enum Older: Codable { case stopAll, resume }
        #expect(LinkProtocol.decode(Older.self, LinkProtocol.encode(LinkAction.control(session: "s", .compact))) == nil)
    }

    // MARK: - OpenCode

    /// A row as the plugin in OpenCode 2 writes it.
    private func openCode(_ controls: [String: Any]?, agent: String = "opencode") throws -> Session {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-opencode-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var o: [String: Any] = ["agent": agent, "state": "done", "started": true, "project": "p", "cwd": "/nowhere", "ts": 1_798_000_000]
        o["controls"] = controls
        try JSONSerialization.data(withJSONObject: o).write(to: url)
        return try #require(Session(fileURL: url))
    }

    private let own: [String: Any] = ["model": "acme/one", "models": [["id": "acme/two", "name": "Acme Two"], ["id": "acme/one", "name": "Acme One"]],
                                      "effort": "default", "efforts": ["default", "low", "high"], "waits": [["kind": "model", "value": "acme/two"]],
                                      "last": ["id": "x", "kind": "effort", "value": "high", "ok": false, "why": "refused", "ts": 1_798_000_000]]

    @Test func openCodeSaysItsOwnModelsAndLevels() throws {
        let c = try #require(AgentControls.openCode(openCode(own)))
        #expect(c.model == "acme/one" && c.modelName == "Acme One" && c.models.map(\.name) == ["Acme Two", "Acme One"])
        #expect(c.effort == "default" && c.efforts == ["default", "low", "high"] && c.compacts)
        #expect(c.waits == [.model("acme/two")] && c.last?.ok == false && c.last?.why == AgentControls.Why.refused)
        #expect(c.offers(.effort("low")) && c.offers(.model("acme/two")) && c.offers(.compact) && c.offers(.cancel(.model)))
        for bad in [LinkControl.effort("max"), .model("acme/three"), .model("opus"), .cancel(.effort)] { #expect(!c.offers(bad)) }
    }

    /// A pick that came true, waits or ended is news for the menu and the phone.
    @Test func whatChangedAboutThemIsNews() throws {
        func mark(_ more: [String: Any]) throws -> String { try #require(openCode(own.merging(more) { $1 }).control).mark }
        let now = try mark([:])
        #expect(try mark([:]) == now)
        for more: [String: Any] in [["effort": "high"], ["model": "acme/two"], ["waits": []], ["compacting": true], ["last": ["id": "y", "kind": "compact", "ok": true]]] {
            #expect(try mark(more) != now)
        }
    }

    @Test func openCodeOffersNothingItDidNotSay() throws {
        // OpenCode 1, or the switch off: no `controls` in the row.
        #expect(try AgentControls.openCode(openCode(nil)) == nil)
        #expect(try AgentControls.openCode(openCode(["models": []])) == nil)
        // Nobody else's row can carry them.
        #expect(try openCode(own, agent: "gemini").control == nil && openCode(own, agent: "claude").control == nil)
        var o = own
        o["models"] = [["id": "acme/one; rm", "name": "x"], ["id": "acme/two", "name": "two\nlines"], 3]
        o["efforts"] = ["low", "a b", 7]
        o["effort"] = "high"
        let c = try #require(AgentControls.openCode(openCode(o)))
        #expect(c.models == [LinkModel(id: "acme/two", name: "two")] && c.efforts == ["low"] && c.effort == nil && c.model == nil)
    }

    // MARK: - Codex

    @Test func codexSaysItsModelsAndTheirLevels() {
        let m = CodexControls.models(["data": [
            ["model": "gpt-6-sol", "displayName": "GPT-6-Sol", "hidden": false, "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "ultra"], ["reasoningEffort": "a b"]]],
            ["model": "gpt-reserve", "displayName": "R", "hidden": true, "supportedReasoningEfforts": []]]])
        #expect(m == [.init(id: "gpt-6-sol", name: "GPT-6-Sol", efforts: ["low", "ultra"])])
        let t = CodexControls.thread(["thread": ["model": "gpt-6-sol", "reasoningEffort": "low", "status": ["type": "active"], "path": "/x"]])
        #expect(t == .init(model: "gpt-6-sol", effort: "low", busy: true, path: "/x"))
        #expect(CodexControls.thread(["thread": [:]]) == nil)
    }

    @Test func aFrameIsMaskedAndSaysItsLength() {
        #expect(CodexLine.frame(Data([1, 2, 3, 4, 5]), mask: [1, 1, 1, 1]) == Data([0x81, 0x85, 1, 1, 1, 1, 0, 3, 2, 5, 4]))
        #expect(CodexLine.frame(Data(count: 300), mask: [0, 0, 0, 0]).prefix(4) == Data([0x81, 0xFE, 1, 44]))
        #expect(CodexLine.frame(Data(count: 70_000), mask: [0, 0, 0, 0]).prefix(10) == Data([0x81, 0xFF, 0, 0, 0, 0, 0, 1, 0x11, 0x70]))
        #expect(CodexLine(home: URL(fileURLWithPath: "/nowhere"), patience: 1) == nil)
    }

    // MARK: - The Mac's menu

    @Test @MainActor func theMenuTicksWhatIsTrueAndTakesBackWhatWaits() throws {
        var c = try #require(AgentControls.claude(session(full), ran: { _, _ in nil }))
        c.waits = [.effort("high"), .compact]
        let items = ControlMenu.shared.items(for: try session(full), c)
        #expect(items.map(\.title) == ["Effort", "Model", "Don’t Compact After This Turn"])
        let levels = try #require(items[0].submenu).items
        #expect(levels.first { $0.state == .on }?.title == "Medium")
        #expect(levels.first { $0.state == .mixed }?.title == "High, after this turn")
        #expect(items[1].submenu?.items.last?.title == "Reads the whole conversation again")
        #expect(ControlMenu.shared.items(for: try session(full), LinkControls()).isEmpty)
    }
}

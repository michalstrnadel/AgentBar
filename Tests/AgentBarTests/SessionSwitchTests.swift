import Foundation
import Testing
@testable import AgentBar

/// The launcher's jump list: what typing finds, in what order, and how the arrows
/// move through it.
@Suite struct SessionSwitchTests {
    private typealias C = SessionSwitch.Candidate
    private let shop = C(id: "1", project: "webshop", agent: "Claude Code", branch: "main",
                         prompt: "fix the auth bug", priority: 2, ts: 10)
    private let api = C(id: "2", project: "api", agent: "Codex", branch: "feat/shop-sync",
                        prompt: "add rate limits", priority: 0, ts: 20)
    private let waiting = C(id: "3", project: "docs", agent: "Gemini CLI", branch: "",
                            prompt: "", priority: 4, ts: 5)

    @Test func nothingTypedListsWaitingFirstThenWorkingThenNewest() {
        #expect(SessionSwitch.filter([api, shop, waiting], query: "").map(\.id) == ["3", "1", "2"])
        #expect(SessionSwitch.filter([api, shop, waiting], query: "   ").map(\.id) == ["3", "1", "2"])
    }

    /// The project's own name outranks a branch that mentions it.
    @Test func projectBeatsBranch() {
        #expect(SessionSwitch.filter([api, shop], query: "shop").map(\.id) == ["1", "2"])
    }

    @Test func everyFieldCanBeSearched() {
        #expect(SessionSwitch.filter([api, shop, waiting], query: "codex").map(\.id) == ["2"])
        #expect(SessionSwitch.filter([api, shop, waiting], query: "auth").map(\.id) == ["1"])
        #expect(SessionSwitch.filter([api, shop, waiting], query: "feat/").map(\.id) == ["2"])
    }

    /// Every word has to match something; one that matches nothing hides the row.
    @Test func everyWordMustMatch() {
        #expect(SessionSwitch.filter([api, shop], query: "shop auth").map(\.id) == ["1"])
        #expect(SessionSwitch.filter([api, shop], query: "shop zebra").isEmpty)
    }

    @Test func caseAndAccentsDoNotMatter() {
        let cafe = C(id: "c", project: "Café", agent: "Codex")
        #expect(SessionSwitch.filter([cafe], query: "CAFE").map(\.id) == ["c"])
    }

    @Test func theListIsCapped() {
        let many = (0..<10).map { C(id: "\($0)", project: "p\($0)", agent: "Codex", ts: Double($0)) }
        #expect(SessionSwitch.filter(many, query: "").count == SessionSwitch.limit)
        #expect(SessionSwitch.filter(many, query: "p", limit: 3).map(\.id) == ["9", "8", "7"])
    }

    /// ↓ from the field enters the list, ↑ from its top returns to the field, and
    /// neither end wraps — Return on the field is always the task.
    @Test func arrowsWalkInAndOutWithoutWrapping() {
        #expect(SessionSwitch.step(nil, by: 1, count: 3) == 0)
        #expect(SessionSwitch.step(0, by: 1, count: 3) == 1)
        #expect(SessionSwitch.step(2, by: 1, count: 3) == 2)
        #expect(SessionSwitch.step(0, by: -1, count: 3) == nil)
        #expect(SessionSwitch.step(nil, by: -1, count: 3) == nil)
        #expect(SessionSwitch.step(nil, by: 1, count: 0) == nil)
    }
}

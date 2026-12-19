import Foundation
import Testing
@testable import AgentBar

@Suite struct ModelPricesTests {
    @Test func longestPrefixWinsAndVersionsDoNotBleed() {
        #expect(ModelPrices.price(for: "claude-opus-5-5")?.input == 4)
        #expect(ModelPrices.price(for: "claude-opus-5")?.input == 5)
        #expect(ModelPrices.price(for: "claude-opus-4-8")?.input == 5)
        #expect(ModelPrices.price(for: "claude-opus-4-1-20250805")?.input == 15)
        #expect(ModelPrices.price(for: "claude-sonnet-4-5-20250929")?.input == 3)
        #expect(ModelPrices.price(for: "claude-haiku-5-5")?.output == 0.5)
    }

    @Test func unknownModelsAreNotGuessed() {
        #expect(ModelPrices.price(for: "gpt-6-luna") == nil)
        #expect(ModelPrices.price(for: "claude-opus-9") == nil)
    }

    @Test func costAddsEveryCategory() {
        let w = Weight(input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000)
        #expect(ModelPrices.cost(model: "claude-opus-5-5", w) == 4 + 20 + 5 + 0.2)
    }
}

@Suite struct CostLedgerTests {
    private func temp(_ name: String, _ lines: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentbar-cost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent(name)
        try (lines.joined(separator: "\n") + "\n").write(to: f, atomically: true, encoding: .utf8)
        return f
    }

    private func claudeLine(id: String, req: String = "r1", ts: String = "2026-12-19T10:00:00.000Z",
                            model: String = "claude-opus-5-5", input: Int = 100, output: Int = 50) -> String {
        #"{"type":"assistant","timestamp":"\#(ts)","cwd":"/Users/x/parser","requestId":"\#(req)","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_creation_input_tokens":10,"cache_read_input_tokens":1000}}}"#
    }

    @Test func claudeDedupesRepeatedBlocksAndResumedCopies() throws {
        let a = try temp("a.jsonl", [claudeLine(id: "m1"), claudeLine(id: "m1"), claudeLine(id: "m2")])
        // A resumed conversation copies m1 into a new transcript.
        let b = try temp("b.jsonl", [claudeLine(id: "m1"), claudeLine(id: "m3")])
        let buckets = CostLedger.scanForTest(claude: [a, b])
        let total = buckets.values.reduce(0) { $0 + $1.input }
        #expect(total == 300)
        #expect(buckets.keys.allSatisfy { $0.project == "parser" && $0.provider == "Claude" })
    }

    @Test func syntheticMessagesAreSkipped() throws {
        let a = try temp("a.jsonl", [claudeLine(id: "m1", model: "<synthetic>")])
        #expect(CostLedger.scanForTest(claude: [a]).isEmpty)
    }

    @Test func codexTurnsRunningTotalsIntoSpend() throws {
        let lines = [
            #"{"timestamp":"2026-12-19T09:00:00.000Z","type":"turn_context","payload":{"cwd":"/w/api","model":"gpt-6-luna"}}"#,
            #"{"timestamp":"2026-12-19T09:01:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":100}}}}"#,
            #"{"timestamp":"2026-12-19T09:02:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1500,"cached_input_tokens":900,"output_tokens":150}}}}"#,
            // A repeat with unchanged totals spends nothing.
            #"{"timestamp":"2026-12-19T09:03:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1500,"cached_input_tokens":900,"output_tokens":150}}}}"#,
        ]
        let f = try temp("rollout-x.jsonl", lines)
        let buckets = CostLedger.scanForTest(codex: [f])
        #expect(buckets.count == 1)
        let (k, b) = try #require(buckets.first)
        #expect(k.model == "gpt-6-luna" && k.project == "api" && k.provider == "Codex")
        #expect(b == CostLedger.Bucket(input: 600, output: 150, cacheWrite: 0, cacheRead: 900))
    }

    @Test func linesStopAtTheLastCompleteLine() throws {
        let f = try temp("p.jsonl", ["one", "two"])
        let h = try FileHandle(forWritingTo: f)
        try h.seekToEnd(); try h.write(contentsOf: Data("half".utf8)); try h.close()
        var got: [String] = []
        let end = CostLedger.lines(in: f, from: 0) { got.append(String(decoding: $0, as: UTF8.self)) }
        #expect(got == ["one", "two"])
        #expect(end == 8)
    }

    @Test func summaryRanksAndLeavesUnpricedOutOfDollars() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let now = Date()
        let today = CostLedger.dayString(now)
        let buckets: [CostLedger.Key: CostLedger.Bucket] = [
            .init(day: today, provider: "Claude", model: "claude-opus-5-5", project: "parser"):
                .init(input: 1_000_000, output: 0, cacheWrite: 0, cacheRead: 0),
            .init(day: today, provider: "Codex", model: "gpt-6-luna", project: "api"):
                .init(input: 500, output: 0, cacheWrite: 0, cacheRead: 0),
        ]
        let s = CostSummary.make(buckets, days: 7, now: now, calendar: cal)
        #expect(s.cost == 4)
        #expect(s.unpricedTokens == 500)
        #expect(s.days.count == 7 && s.days.last?.day == today)
        #expect(s.projects.first?.name == "parser")
        let codex = CostSummary.make(buckets, provider: "Codex", days: 7, now: now, calendar: cal)
        #expect(codex.cost == 0 && codex.tokens == 500)
    }
}

@Suite struct CostNamesTests {
    @Test func worktreesCountUnderTheirRepo() {
        #expect(CostLedger.projectName("/Users/x/AgentBar/.claude/worktrees/agent-abc") == "AgentBar")
        #expect(CostLedger.projectName("/Users/x/AgentBar") == "AgentBar")
    }

    @Test func dollarsGroupThousands() {
        #expect(CostSummary.dollars(6019.4) == "$6,019")
        #expect(CostSummary.dollars(12.5) == "$12.50")
    }
}

@Suite struct UsageMenuTests {
    @Test func modelNamesReadLikeProducts() {
        #expect(ModelPrices.displayName("claude-opus-5-5") == "Opus 5.5")
        #expect(ModelPrices.displayName("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(ModelPrices.displayName("claude-fable-5") == "Fable 5")
        #expect(ModelPrices.displayName("gpt-6-luna") == "gpt-6-luna")
    }

    @Test @MainActor func menuCarriesLimitsSpendAndTheReport() {
        let now = Date()
        let readings = [UsageCenter.Reading(provider: "Claude", text: "", windows: [
            UsageWindow(name: "5h", usedPercent: 46, resetsAt: now.addingTimeInterval(3 * 3600)),
        ], asOf: now)]
        let key = CostLedger.Key(day: CostLedger.dayString(now), provider: "Claude",
                                 model: "claude-opus-5-5", project: "AgentBar")
        let buckets = [key: CostLedger.Bucket(input: 0, output: 1_000_000, cacheWrite: 0, cacheRead: 0)]
        let menu = UsageMenu.make(readings: readings, buckets: buckets, trouble: [],
                                  target: NSObject(), openReport: #selector(NSObject.description), now: now)
        let titles = menu.items.map(\.title)
        #expect(titles.contains { $0.hasPrefix("Session (5 h) · 46% used — resets in") })
        #expect(titles.contains("Today\t$20.00"))
        #expect(titles.last == "Usage Report…")
    }
}

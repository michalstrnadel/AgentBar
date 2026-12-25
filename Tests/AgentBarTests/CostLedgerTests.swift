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

    /// The published prices, 2026-12-25: input, output, cache write, cache read.
    @Test func thePublishedPrices() {
        func p(_ m: String) -> [Double] { ModelPrices.price(for: m).map { [$0.input, $0.output, $0.cacheWrite, $0.cacheRead] } ?? [] }
        #expect(p("claude-opus-5-6") == [4, 20, 5, 0.20] && p("claude-opus-5-6-20261201") == [4, 20, 5, 0.20])
        #expect(p("claude-sonnet-5-6") == [2, 10, 2.5, 0.10])
        #expect(p("claude-fable-5-1") == [10, 50, 12.5, 0.25] && p("claude-mythos-5-1") == [10, 50, 12.5, 0.25])
        #expect(p("claude-fable-5") == [10, 50, 12.5, 1] && p("claude-mythos-5") == [10, 50, 12.5, 1])
    }

    @Test func unknownModelsAreNotGuessed() {
        #expect(ModelPrices.price(for: "gpt-6-luna") == nil)
        #expect(ModelPrices.price(for: "claude-opus-9") == nil)
    }

    @Test func costAddsEveryCategory() {
        let w = Weight(input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000)
        #expect(ModelPrices.cost(model: "claude-opus-5-5", w) == 4 + 20 + 5 + 0.2)
        // A quarter of it kept for an hour, at twice the input.
        #expect(ModelPrices.cost(model: "claude-opus-5-6", Weight(cacheWrite: 1_000_000, cacheWriteHour: 250_000)) == 3.75 + 2)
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

    private func cached(_ id: String, _ split: String, ts: String = "2026-12-19T10:00:00.000Z", cwd: String = "/Users/x/parser") -> String {
        #"{"type":"assistant","timestamp":"\#(ts)","cwd":"\#(cwd)","requestId":"r","message":{"id":"\#(id)","model":"claude-opus-5-6","usage":{"input_tokens":1,"output_tokens":2,"cache_creation_input_tokens":100\#(split)}}}"#
    }
    private func split(_ five: Int, _ hour: Int) -> String { #","cache_creation":{"ephemeral_5m_input_tokens":\#(five),"ephemeral_1h_input_tokens":\#(hour)}"# }

    @Test func whatIsCachedForAnHourIsKeptApart() throws {
        let f = try temp("a.jsonl", [cached("a", split(40, 60)), cached("a", split(40, 60)), cached("b", ""), cached("c", split(100, 0)), cached("d", split(0, 900))])
        let b = try #require(CostLedger.scanForTest(claude: [f]).values.first)
        // A log without the split stays at five minutes; more than was written is not believed.
        #expect(b.cacheWrite == 400 && b.cacheWriteHour == 160 && b.weight.total == 412)
    }

    /// Days counted before the split was kept: the price is put right, no token is counted twice.
    @Test func theHourIsFoundForWhatWasCountedBefore() throws {
        let recent = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        let old = try temp("a.jsonl", [cached("a", split(40, 60)), cached("m", split(0, 100), cwd: "/Users/x/parser/.worktrees"), cached("now", split(0, 100), ts: recent)])
        let resumed = try temp("b.jsonl", [cached("a", split(40, 60)), cached("new", split(0, 100))])
        func id(_ s: String) -> UInt64 { CostLedger.hash(s + "|r") }
        func key(_ day: String, _ p: String) -> String { CostLedger.encode(.init(day: day, provider: "Claude", model: "claude-opus-5-6", project: p)) }
        let day = CostLedger.dayString(try #require(WeightReader.parseISO("2026-12-19T10:00:00.000Z")))
        let at = try #require(WeightReader.parseISO(recent)), today = CostLedger.dayString(at)
        let slot = [String(Int(at.timeIntervalSince1970 / 900) * 900), "Claude", "claude-opus-5-6", "parser", "a"].joined(separator: "\u{1F}")
        var s = CostLedger.State()
        s.seen = [id("a"), id("m"), id("now")]
        // "gone" is a day whose log is no longer there; "m" went to no project in `rename`.
        s.buckets = [key(day, "parser"): .init(cacheWrite: 100), key(day, ""): .init(cacheWrite: 100), key("2026-10-01", "gone"): .init(cacheWrite: 100)]
        s.buckets[key(today, "parser"), default: .init()].cacheWrite += 100
        s.recent = [slot: .init(cacheWrite: 100)]
        let done = CostLedger.hoursForTest(s, claude: [old, resumed])
        #expect(done.buckets.values.reduce(0) { $0 + $1.cacheWrite } == 400 && done.buckets.values.reduce(0) { $0 + ($1.cacheWriteHour ?? 0) } == 260)
        #expect(done.buckets[key("2026-10-01", "gone")]?.cacheWriteHour == nil && done.recent?[slot]?.cacheWriteHour == 100)
        // Again, as after a visit to an older version: never more than was written.
        let again = CostLedger.hoursForTest(done, claude: [old, resumed])
        #expect(again.buckets.values.allSatisfy { ($0.cacheWriteHour ?? 0) <= $0.cacheWrite })
    }

    @Test func aStateWithoutTheHourIsStillRead() throws {
        let old = Data(#"{"input":1,"output":2,"cacheWrite":3,"cacheRead":4}"#.utf8)
        let b = try JSONDecoder().decode(CostLedger.Bucket.self, from: old)
        #expect(b.cacheWriteHour == nil && b.weight == Weight(input: 1, output: 2, cacheWrite: 3, cacheRead: 4))
        // Written without the key while there is none; the version is the one an older app reads.
        #expect(!String(decoding: try JSONEncoder().encode(b), as: UTF8.self).contains("Hour") && CostLedger.State.version == 2)
    }

    /// The menu, the page, the widget, the phone and the CLI's file all ask the same price.
    @Test func theHourReachesEverySum() throws {
        let now = Date(), key = CostLedger.Key(day: CostLedger.dayString(now), provider: "Claude", model: "claude-opus-5-6", project: "shop")
        let b = [key: CostLedger.Bucket(cacheWrite: 1_000_000, cacheWriteHour: 1_000_000)]
        #expect(CostSummary.make(b, days: 1, now: now).cost == 8)
        #expect(WidgetFeedWriter.make(sessions: [], readings: [], buckets: b, now: now).spendToday == 8)
        let d = UsageDetailMaker(readings: [], samples: [], slices: [], slicesSince: 0, buckets: b, stretches: [], now: now).make()
        #expect(d.days.last?.cost == 8 && d.providers.first?.spans.first?.cost == 8)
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
        #expect(s.spent == "over $4.00" && s.knownCost == 4 && codex.spent == "500 tokens" && codex.knownCost == nil)
        #expect(s.projects.map(\.spent) == ["$4.00", "500 tokens"] && s.days.last?.spent == "over $4.00" && s.days.first?.spent == "$0.00")
    }

    @Test func theUnpricedAreNotRankedLast() {
        let now = Date(), today = CostLedger.dayString(now)
        func key(_ model: String) -> CostLedger.Key { .init(day: today, provider: "Claude", model: model, project: model) }
        let s = CostSummary.make([key("claude-haiku-5-5"): .init(output: 1_000), key("claude-opus-9"): .init(output: 1_000_000)], days: 1, now: now)
        #expect(s.models.map(\.name) == ["claude-opus-9", "claude-haiku-5-5"])
    }

    /// What is kept on disk is tokens and nothing else, so a price that arrives with an
    /// update counts for the days before it too.
    @Test func aNewPriceReachesTheDaysBeforeIt() throws {
        let day = CostLedger.dayString(Date())
        let file = Data(#"{"v":2,"files":{},"seen":[],"buckets":{"\#(day)\u001fClaude\u001fclaude-opus-5-6\u001fshop":{"input":1000000,"output":1000000,"cacheWrite":1000000,"cacheRead":10000000}}}"#.utf8)
        let state = try JSONDecoder().decode(CostLedger.State.self, from: file)
        #expect(!String(decoding: try JSONEncoder().encode(state), as: UTF8.self).contains("cost"))
        let s = CostSummary.make(CostLedger.decode(state.buckets), days: 7)
        #expect(s.cost == 31 && s.unpricedTokens == 0 && s.days.last?.cost == 31)
    }
}

@Suite struct CostNamesTests {
    @Test func worktreesCountUnderTheirRepo() {
        #expect(CostLedger.projectName("/Users/x/AgentBar/.claude/worktrees/agent-abc") == "AgentBar")
        #expect(CostLedger.projectName("/Users/x/AgentBar") == "AgentBar")
        #expect(CostLedger.projectName("/Users/x/AgentBar/.worktrees/fix") == "AgentBar")
    }

    @Test func hiddenAndBuildFoldersCountUnderTheirProject() {
        for path in [".worktrees", ".worktrees/", ".open-next", ".open-next/server-functions/default", ".next/server",
                     "dist", "build", "build/dist", "node_modules", ".claude/worktrees", "build/.cache/x"] {
            #expect(CostLedger.projectName("/Users/x/Code/shop/" + path) == "shop", "\(path)")
        }
        #expect(CostLedger.projectName("/Volumes/Work/shop/.next") == "shop" && CostLedger.projectName("/srv/shop/.next") == "shop")
        // In the home folder there is no project above; a folder may be called "build" too.
        #expect(CostLedger.projectName("/Users/x/.claude") == ".claude" && CostLedger.projectName("/Users/x/.config/nvim") == "nvim")
        #expect(CostLedger.projectName("/Users/x/build") == "build" && CostLedger.projectName("/Users/x/build/tool") == "tool")
        #expect(CostLedger.projectName("/Users/x") == "x" && CostLedger.projectName("/") == "/" && CostLedger.projectName("") == "")
    }

    /// Names already kept: to the project the session worked in where that is known.
    @Test func keptNamesOfFoldersArePutRight() {
        let at = 1_800_000_000.0, day = CostLedger.dayString(Date(timeIntervalSince1970: at))
        func slice(_ project: String, _ session: String) -> String { [String(Int(at)), "Claude", "m", project, session].joined(separator: "\u{1F}") }
        func key(_ day: String, _ project: String) -> String { CostLedger.encode(.init(day: day, provider: "Claude", model: "m", project: project)) }
        var s = CostLedger.State()
        s.recent = [slice("shop", "a"): .init(output: 5), slice(".worktrees", "a"): .init(output: 30), slice(".open-next", "b"): .init(output: 7)]
        s.buckets = [key(day, "shop"): .init(output: 5), key(day, ".worktrees"): .init(output: 40), key(day, ".open-next"): .init(output: 7),
                     key("2020-01-01", ".worktrees"): .init(output: 9), key("2020-01-01", ".claude"): .init(output: 2)]
        CostLedger.rename(&s)
        #expect(s.buckets == [key(day, "shop"): .init(output: 35), key(day, ""): .init(output: 17),
                              key("2020-01-01", ""): .init(output: 9), key("2020-01-01", ".claude"): .init(output: 2)])
        #expect(s.recent == [slice("shop", "a"): .init(output: 35), slice("", "b"): .init(output: 7)])
        let once = s.buckets
        CostLedger.rename(&s)
        #expect(s.buckets == once)
    }

    @Test func aSumSaysWhatItLeavesOut() {
        #expect(CostSummary.spent(12.4, 900, unpriced: 0) == "$12.40")
        #expect(CostSummary.spent(12.4, 3_400_000, unpriced: 400_000) == "over $12.40")
        #expect(CostSummary.spent(0, 3_400_000, unpriced: 3_400_000) == "3.4M tokens")
        #expect(CostSummary.spent(0.001, 3_400_000, unpriced: 3_000_000) == "3.4M tokens")
        #expect(CostSummary.spent(0, 0, unpriced: 0) == "$0.00")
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

        func spend(_ b: [CostLedger.Key: CostLedger.Bucket]) -> [String] {
            UsageMenu.make(readings: [], buckets: b, trouble: [], target: NSObject(), openReport: #selector(NSObject.description), now: now).items.map(\.title)
        }
        var next = key; next.model = "claude-opus-9"
        let some = spend([key: .init(output: 1_000_000), next: .init(output: 2_000_000)]), none = spend([next: .init(output: 2_000_000)])
        #expect(some.contains("Today\tover $20.00") && some.contains("2.0M tokens have no known price"))
        #expect(none.contains("Today\t2.0M tokens") && !none.contains { $0.contains("$") })
    }
}

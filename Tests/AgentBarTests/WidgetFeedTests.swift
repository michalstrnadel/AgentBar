import Foundation
import Testing
@testable import AgentBar

/// The one file the desktop widgets read, and when they are told to read it again.
@Suite struct WidgetFeedTests {
    private func session(_ id: String, _ state: String, ts: Double, project: String = "app",
                         label: String = "") -> Session {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wf-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("\(id).json")
        let row: [String: Any] = ["agent": "claude", "state": state, "ts": ts, "project": project, "label": label]
        try? JSONSerialization.data(withJSONObject: row).write(to: url)
        return Session(fileURL: url)!
    }

    @Test func waitingRowsComeFirstMostUrgentFirstAndAreCapped() {
        let sessions = [
            session("q", "question", ts: 300),
            session("p-old", "permission", ts: 100),
            session("p-new", "permission", ts: 200),
            session("w", "tool", ts: 50, label: "Running tests"),
            session("d", "done", ts: 400),
            session("p3", "permission", ts: 10), session("p4", "permission", ts: 5),
        ]
        let feed = WidgetFeedWriter.make(sessions: sessions, readings: [], buckets: [:],
                                         now: Date(timeIntervalSince1970: 1_000))
        #expect(feed.agents.waiting == 5)
        #expect(feed.agents.working == 1)
        #expect(feed.agents.total == 7)
        #expect(feed.agents.waitingRows.map(\.id) == ["p-new", "p-old", "p3", "p4"])
        #expect(feed.agents.waitingRows.count == WidgetFeed.rowLimit)
        #expect(feed.agents.waitingRows[0].what == "needs approval")
        #expect(feed.agents.workingRows.map(\.what) == ["Running tests"])
        #expect(feed.spendToday == nil)
    }

    @Test func aQuestionSaysSo() {
        let feed = WidgetFeedWriter.make(sessions: [session("q", "question", ts: 1)], readings: [], buckets: [:])
        #expect(feed.agents.waitingRows.first?.what == "asks a question")
    }

    @Test func windowsCarryPaceAndDropExpiredOnes() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let live = UsageWindow(name: "5h", usedPercent: 80, resetsAt: now.addingTimeInterval(2.5 * 3600))
        let gone = UsageWindow(name: "weekly", usedPercent: 10, resetsAt: now.addingTimeInterval(-60))
        let r = UsageCenter.Reading(provider: "Codex", text: "", windows: [live, gone], asOf: now)
        let feed = WidgetFeedWriter.make(sessions: [], readings: [r], buckets: [:], now: now)
        let w = try! #require(feed.providers.first?.windows.first)
        #expect(feed.providers.first?.windows.count == 1)
        #expect(w.used == 80)
        // Half the 5-hour window has passed: an even pace would be at 50 %.
        #expect(abs((w.expected ?? 0) - 50) < 0.01)
        // 80 % in 2.5 h runs out before the reset.
        #expect(w.runsOutAt != nil)
    }

    @Test func todaysSpendIsRoundedToCents() {
        let now = Date()
        let key = CostLedger.Key(day: CostLedger.dayString(now), provider: "Claude",
                                 model: "claude-sonnet-4-5", project: "app")
        var b = CostLedger.Bucket()
        b.add(Weight(input: 1_000_000, output: 0, cacheWrite: 0, cacheRead: 0))
        let feed = WidgetFeedWriter.make(sessions: [], readings: [], buckets: [key: b], now: now)
        let spend = try! #require(feed.spendToday)
        #expect(spend > 0)
        #expect((spend * 100).rounded() == spend * 100)
    }

    @Test func todayNeverReadsAsNothingWhenAPriceIsMissing() throws {
        let now = Date()
        func feed(_ models: [String]) -> WidgetFeed {
            WidgetFeedWriter.make(sessions: [], readings: [], buckets: Dictionary(uniqueKeysWithValues: models.map {
                (CostLedger.Key(day: CostLedger.dayString(now), provider: "Claude", model: $0, project: "app"), CostLedger.Bucket(output: 1_700_000)) }), now: now)
        }
        #expect(feed(["claude-opus-5-6"]).todayWords == "$34.00 today")
        #expect(feed(["claude-opus-5-6", "claude-opus-9"]).todayWords == "over $34.00 today")
        let none = feed(["claude-opus-9"])
        #expect(none.spendToday == nil && none.todayWords == "1.7M tokens today")
        // A file from the version before.
        let old = try #require(WidgetFeed.decode(Data(#"{"v":1,"ts":1,"agents":{"waiting":0,"working":0,"total":0,"waitingRows":[],"workingRows":[]},"providers":[],"spendToday":3.21,"unpricedToday":false}"#.utf8)))
        #expect(old.todayWords == "$3.21 today")
    }

    @Test func roundTripsAndRefusesAnotherVersion() throws {
        var feed = WidgetFeed(ts: Date(timeIntervalSince1970: 1_700_000_000))
        feed.agents.waiting = 2
        feed.agents.waitingRows = [WidgetFeed.Row(id: "a", agent: "Codex", project: "api", what: "needs approval")]
        feed.providers = [WidgetFeed.Provider(name: "Claude", windows: [
            WidgetFeed.Window(name: "5h", used: 12.5, resetsAt: Date(timeIntervalSince1970: 1_700_003_600),
                              expected: 20, runsOutAt: nil)])]
        feed.spendToday = 3.21
        let data = try #require(feed.encoded())
        #expect(WidgetFeed.decode(data) == feed)

        var newer = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        newer["v"] = WidgetFeed.version + 1
        #expect(WidgetFeed.decode(try JSONSerialization.data(withJSONObject: newer)) == nil)
        #expect(WidgetFeed.decode(Data("{}".utf8)) == nil)
    }

    @Test func staleAfterTheAppStopsWriting() {
        let feed = WidgetFeed(ts: Date(timeIntervalSince1970: 0))
        #expect(!feed.isStale(now: Date(timeIntervalSince1970: WidgetFeed.staleAfter - 1)))
        #expect(feed.isStale(now: Date(timeIntervalSince1970: WidgetFeed.staleAfter + 1)))
    }

    @Test func whoWaitsChangingReloadsAtOnceAndTheRestWaits() {
        let ts = Date(timeIntervalSince1970: 0)
        var a = WidgetFeed(ts: ts)
        #expect(WidgetFeedWriter.reloadGap(from: nil, to: a) == WidgetFeedWriter.urgentGap)
        var b = a
        b.providers = [WidgetFeed.Provider(name: "Codex", windows: [])]
        #expect(WidgetFeedWriter.reloadGap(from: a, to: b) == WidgetFeedWriter.routineGap)
        b.agents.waiting = 1
        b.agents.waitingRows = [WidgetFeed.Row(id: "x", agent: "Codex", project: "", what: "needs approval")]
        #expect(WidgetFeedWriter.reloadGap(from: a, to: b) == WidgetFeedWriter.urgentGap)
        a = b
        b.agents.working = 3
        #expect(WidgetFeedWriter.reloadGap(from: a, to: b) == WidgetFeedWriter.routineGap)
    }

    @Test func theFileLivesInTheOneFolderTheWidgetMayRead() throws {
        let root = URL(fileURLWithPath: "/tmp/home/.agentbar", isDirectory: true)
        #expect(WidgetFeed.url(root: root).path == "/tmp/home/.agentbar/widget/widget.json")
        // The extension's sandbox exception must name the same folder.
        let ent = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Scripts/widgets/AgentBarWidgets.entitlements")
        let plist = try #require(NSDictionary(contentsOf: ent))
        let paths = plist["com.apple.security.temporary-exception.files.home-relative-path.read-only"] as? [String]
        #expect(paths == ["/\(Brand.dataDirName)/\(WidgetFeed.folder)/"])
        #expect(plist["com.apple.security.app-sandbox"] as? Bool == true)
    }
}

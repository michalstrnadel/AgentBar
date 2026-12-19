import Foundation
import Testing
@testable import AgentBar

@Suite struct BurnWireTests {
    /// A row's id is its file name, so one session is one stable file.
    private let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("burn-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func session(_ id: String, cost: Double) -> Session {
        let url = dir.appendingPathComponent("\(id).json")
        let row: [String: Any] = ["agent": "claude", "state": "working", "sessionId": id, "costUsd": cost,
                                  "ts": Int(Date().timeIntervalSince1970), "started": true]
        try! JSONSerialization.data(withJSONObject: row).write(to: url)
        var s = Session(fileURL: url)!
        s.costUsd = cost   // the store fills it from the transcript, not the row
        return s
    }

    @Test func measuresWhatEachSessionSpentInTheHour() {
        let w = BurnWire()
        let t0 = Date(timeIntervalSince1970: 100_000)
        #expect(w.record([session("a", cost: 1), session("b", cost: 5)], now: t0) == 0)
        let rate = w.record([session("a", cost: 4), session("b", cost: 6)], now: t0.addingTimeInterval(600))
        #expect(rate == 4)
    }

    @Test func spendOlderThanAnHourFallsOut() {
        let w = BurnWire()
        let t0 = Date(timeIntervalSince1970: 100_000)
        w.record([session("a", cost: 1)], now: t0)
        w.record([session("a", cost: 10)], now: t0.addingTimeInterval(1800))
        let rate = w.record([session("a", cost: 11)], now: t0.addingTimeInterval(3700))
        #expect(rate == 1)
    }

    @Test func aSessionThatEndsIsForgotten() {
        let w = BurnWire()
        let t0 = Date(timeIntervalSince1970: 100_000)
        w.record([session("a", cost: 1)], now: t0)
        w.record([], now: t0.addingTimeInterval(60))
        #expect(w.record([session("a", cost: 9)], now: t0.addingTimeInterval(120)) == 0)
    }
}

import Cocoa
import Testing
@testable import AgentBar

@Suite struct EdgePlanTests {
    private func session(_ agent: String, _ state: Session.State, id: String = UUID().uuidString) -> Session {
        let json: [String: Any] = ["v": 1, "agent": agent, "session_id": id, "state": "\(state)",
                                   "label": "", "project": "web", "ts": Date().timeIntervalSince1970,
                                   "started": true]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("edge-\(id).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try! JSONSerialization.data(withJSONObject: json).write(to: url)
        return Session(fileURL: url)!
    }

    private func reading(_ provider: String, _ used: [(Double, Date?)]) -> UsageCenter.Reading {
        UsageCenter.Reading(provider: provider, text: "t", detail: nil,
                            windows: used.map { UsageWindow(name: "5h", usedPercent: $0.0, resetsAt: $0.1) },
                            note: nil)
    }

    @Test func restsOnTheDot() {
        #expect(EdgePlan.stage(.init()) == .dot)
    }

    /// Nothing waiting may open the rail, let alone a card: that stays the pointer's.
    @Test func waitingNeverGoesPastTheNub() {
        #expect(EdgePlan.stage(.init(waiting: true)) == .nub)
        #expect(EdgePlan.stage(.init(waiting: true, pointed: "claude")) == .nub)
        #expect(EdgePlan.stage(.init(flashing: true)) == .nub)
        #expect(EdgePlan.stage(.init(near: true)) == .nub)
    }

    @Test func pointerOpensRailThenCard() {
        #expect(EdgePlan.stage(.init(open: true)) == .rail)
        #expect(EdgePlan.stage(.init(open: true, pointed: "codex", pinned: "claude")) == .card(agentID: "codex"))
        #expect(EdgePlan.stage(.init(open: true, full: true, pointed: "codex")) == .full)
    }

    @Test func pinnedCardStaysWithoutThePointer() {
        #expect(EdgePlan.stage(.init(waiting: true, pinned: "claude")) == .card(agentID: "claude"))
    }

    @Test func ringsKeepTheirPlaces() {
        let a = [session("codex", .permission), session("claude", .done)]
        #expect(EdgePlan.agents(sessions: a, relevant: []) == ["claude", "codex"])
        #expect(EdgePlan.agents(sessions: a.reversed(), relevant: []) == ["claude", "codex"])
        #expect(EdgePlan.agents(sessions: [], relevant: []) == ["claude"])
        #expect(EdgePlan.agents(sessions: [session("cursor", .tool)], relevant: [reading("Codex", [(90, nil)])])
                == ["codex", "cursor"])
    }

    @Test func noLimitNoNumber() {
        let r = EdgePlan.rings(["cursor", "codex"], sessions: [session("cursor", .tool)],
                               readings: [reading("Codex", [(21, nil), (44, nil)])])
        #expect(r[0].usedPercent == nil)
        #expect(r[0].caption == "working")
        #expect(r[1].usedPercent == 44)
        #expect(r[1].caption == "44%")
    }

    @Test func expiredWindowIsNotANumber() {
        let past = Date(timeIntervalSinceNow: -60)
        #expect(EdgePlan.used(reading("Codex", [(99, past)])) == nil)
        #expect(EdgePlan.used(reading("Codex", [(99, past), (12, Date(timeIntervalSinceNow: 60))])) == 12)
    }

    @Test func waitingSaysSoOverItsNumber() {
        let r = EdgePlan.rings(["codex"], sessions: [session("codex", .done), session("codex", .question)],
                               readings: [reading("Codex", [(21, nil)])])
        #expect(r[0].waiting)
        #expect(r[0].caption == "answer?")
    }

    @Test func dotsAreForWorkAndFailure() {
        #expect(EdgePlan.dots([session("claude", .done)]).isEmpty)
        #expect(EdgePlan.dots([session("claude", .tool), session("codex", .done)])
                == [IconRenderer.legibleOnDark(Agent.byID("claude").brand)])
        #expect(EdgePlan.dots([session("codex", .error)]) == [.systemRed])
    }

    @Test func edgeFrameHugsTheUsableSide() {
        let area = NSRect(x: 1440, y: 70, width: 1000, height: 800), size = NSSize(width: 570, height: 800)
        #expect(IslandController.edgeFrame(side: .right, area: area, size: size).maxX == 2440)
        #expect(IslandController.edgeFrame(side: .left, area: area, size: size).minX == 1440)
        #expect(IslandController.edgeFrame(side: .left, area: area, size: size).minY == 70)
    }
}

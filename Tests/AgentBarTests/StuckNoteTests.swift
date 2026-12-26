import AppKit
import Testing
@testable import AgentBar

/// The line under a row that goes round in circles, and the Mac's page of what happened,
/// drawn off screen. To be looked at: STUCK_OUT names a folder. Nothing opens.
@Suite struct StuckNoteTests {
    private let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agentbar-note-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    private func session(_ id: String, _ agent: String, _ stuck: Stuck?) throws -> Session {
        let now = Int(Date().timeIntervalSince1970), u = dir.appendingPathComponent(id + ".json")
        let o: [String: Any] = ["agent": agent, "state": "tool", "label": "Running tests", "project": "webshop", "cwd": "/tmp", "sessionId": id, "pid": 1,
                                "started": true, "ts": now, "started_at": now - 3_900, "prompt": "make the checkout tests pass"]
        try JSONSerialization.data(withJSONObject: o).write(to: u)
        var s = try #require(Session(fileURL: u))
        s.stuck = stuck
        return s
    }
    @MainActor private func save(_ v: NSView, _ name: String) throws {
        guard let out = ProcessInfo.processInfo.environment["STUCK_OUT"] else { return }
        v.appearance = NSAppearance(named: .darkAqua)
        v.layoutSubtreeIfNeeded()
        let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: true)
        w.appearance = v.appearance; w.contentView = v
        let rep = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
    }

    @Test @MainActor func theNoteFitsUnderItsRow() throws {
        let width: CGFloat = 460, rowW = width - IslandContentView.hPad * 2
        let stop = NSMenuItem(title: "Stop This Session", action: nil, keyEquivalent: "")
        stop.toolTip = "Right away"
        let all = [try session("a", "claude", Stuck(kind: .test, count: 6, id: "1")), try session("b", "codex", Stuck(kind: .loop, count: 568, id: "2", inside: true)), try session("c", "claude", nil)]
        var rows: [NSView] = []
        for (i, s) in all.enumerated() {
            rows.append(IslandRowView(session: s, mark: IconRenderer.shared.sprite(for: s.agent).restingColor, style: i == 0 ? .hero : .compact, onClick: { _ in }))
            if let k = s.stuck { rows.append(IslandStuckNote(session: s, stuck: k, stop: i == 0 ? stop : nil, onClick: {})) }
        }
        for r in rows { r.translatesAutoresizingMaskIntoConstraints = false; r.widthAnchor.constraint(equalToConstant: rowW).isActive = true }
        let slab = IslandContentView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        slab.topInset = 10
        slab.setRows(rows)
        slab.frame.size.height = slab.contentHeight
        slab.layoutSubtreeIfNeeded()
        let note = try #require(rows[1] as? IslandStuckNote)
        #expect(note.accessibilityLabel() == "Claude: Same test failed 6 times")
        #expect(note.subviews.count == 2 && note.subviews.allSatisfy { note.bounds.contains($0.frame) })
        try save(slab, "mac-row")
    }

    @Test func theMenuSaysItToo() throws {
        let s = try session("a", "claude", Stuck(kind: .command, count: 4, id: "1"))
        #expect(MenuBuilder.stuckItem(for: s, controller: nil)?.attributedTitle?.string == "Same command failed 4 times")
        #expect(MenuBuilder.stuckItem(for: try session("c", "claude", nil), controller: nil) == nil)
    }

    @Test @MainActor func thePageLeadsWithTheSentences() throws {
        let t: TimeInterval = 1_800_000_000, page = AwayPage()
        page.model = AwayReport.make(since: t - 30_000, until: t, history: [], live: [.init(id: "a", agent: "claude", project: "webshop", state: "done", ts: t - 900, costUsd: 3.1), .init(id: "b", agent: "codex", project: "billing", state: "question", ts: t - 60)], ledger: [])
        let bare = page.fittingHeight(width: 720)
        page.facts = SinceFacts.make(page.model, now: .init()) { r, _ in r.agent == "claude" ? TaskFacts(title: "Checkout tests", tests: .init(ran: 48, failed: 0)) : TaskFacts() }
        #expect(page.facts?.sentences().map(\.text) == ["“Checkout tests” is done, all 48 tests passed.", "Codex in billing waits for you."])
        #expect(page.fittingHeight(width: 720) >= bare)
        if let out = ProcessInfo.processInfo.environment["STUCK_OUT"], let png = page.bitmap()?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: out).appendingPathComponent("mac-away.png"))
        }
    }
}

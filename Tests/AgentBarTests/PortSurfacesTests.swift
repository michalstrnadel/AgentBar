import AppKit
import Foundation
import Testing
@testable import AgentBar

/// Where a session's dev server shows: the menu line under its row, the island's
/// quiet text, and the launcher's jump list.
@MainActor
@Suite struct PortSurfacesTests {
    private let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ports-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func session(_ id: String, state: String = "tool", prompt: String = "",
                         entrypoint: String = "cli", project: String = "webshop") -> Session {
        let url = dir.appendingPathComponent("\(id).json")
        let row: [String: Any] = ["agent": "claude", "state": state, "project": project, "cwd": "/w/\(project)",
                                  "prompt": prompt, "entrypoint": entrypoint, "pid": 4242,
                                  "ts": Int(Date().timeIntervalSince1970), "started": true]
        try! JSONSerialization.data(withJSONObject: row).write(to: url)
        return Session(fileURL: url)!
    }

    @Test func theMenuLineOpensTheFirstPort() throws {
        let item = try #require(MenuBuilder.portItem(for: session("a"), ports: [5173]))
        #expect(item.title == "Open localhost:5173")
        #expect(item.representedObject as? Int == 5173)
        #expect(item.submenu == nil)
        #expect(item.identifier?.rawValue == MenuBuilder.portTag("a", [5173]))
        #expect(MenuBuilder.portItem(for: session("a"), ports: []) == nil)
    }

    @Test func moreThanOnePortGoesInASubmenu() throws {
        let item = try #require(MenuBuilder.portItem(for: session("a"), ports: [3000, 5173]))
        #expect(item.title == "Open localhost:3000 +1")
        #expect(item.submenu?.items.map(\.title) == ["localhost:3000", "localhost:5173"])
        #expect(item.submenu?.items.map { $0.representedObject as? Int } == [3000, 5173])
    }

    @Test func theIslandLineIsQuietTextWithOnePort() throws {
        #expect(PortLine.make(ports: []) == nil)
        let line = try #require(PortLine.make(ports: [5173, 8080]))
        #expect(line.stringValue == "localhost:5173 +1")
        #expect(line.drawsBackground == false && line.isBordered == false)
        #expect(line.toolTip?.contains("localhost:8080") == true)
    }

    /// A waiting session says, before Return, that the jump hands its request back.
    @Test func theJumpHintSaysWhatReturnDoes() {
        #expect(LauncherPanel.jumpHint(session("a")) == "⏎ jumps to webshop")
        #expect(LauncherPanel.jumpHint(session("b", state: "permission"))
                == "⏎ jumps to webshop — what it asks goes back to its terminal")
        #expect(LauncherPanel.jumpHint(session("c", entrypoint: "cloud")) == "⏎ opens webshop where it runs")
    }

    @Test func aRowSaysWaitingBeforeItsPrompt() {
        #expect(LauncherSessionRow.doing(session("a", state: "permission", prompt: "ship it")) == "needs approval")
        #expect(LauncherSessionRow.doing(session("b", prompt: "fix the bug\nand more")) == "fix the bug")
        #expect(LauncherSessionRow.doing(session("c", state: "done")) == "resting")
        #expect(LauncherSessionRow.title(session("d"), branch: "main").string
                == "webshop · main   Claude — working")
    }

    /// No local session, nothing to scan — and what was known is forgotten.
    @Test func noSessionsMeansNoPorts() {
        let cache = AgentPortsCache()
        let s = session("a")
        cache.prime(s.id, [5173])
        #expect(cache.ports(for: s) == [5173])
        cache.observe([session("cloudy", entrypoint: "cloud")])
        #expect(cache.ports(for: s) == [])
    }
}

import AppKit
import Testing
@testable import AgentBar

/// The island's ⋯ menu: its first level is about agents, and the break — both
/// games and the Office — lives one level down under Extras.
@MainActor
@Suite(.serialized) struct IslandMenuTests {
    private func controller() -> IslandController {
        _ = NSApplication.shared
        return IslandController(mascot: MascotDriver())
    }

    private let breakTitles = GameChoice.allCases.map { "\($0.title)…" }

    @Test func theFirstLevelHasNoGamesAndNoOffice() {
        let items = controller().menuItems()
        let titles = items.map(\.title)
        for title in breakTitles { #expect(!titles.contains(title)) }
        #expect(!titles.contains("Take a break"))
        #expect(!items.contains { $0.action == #selector(IslandController.gameChosen(_:)) })
        #expect(titles.filter { $0 == "Extras" }.count == 1)
    }

    @Test func extrasHoldsBothGamesAndTheOffice() throws {
        let island = controller()
        let extras = try #require(island.menuItems().first { $0.title == "Extras" })
        let sub = try #require(extras.submenu)
        let titles = sub.items.map(\.title)
        #expect(titles.first == "Take a break")
        for title in breakTitles { #expect(titles.contains(title)) }
        // The Office after the games, every row wired to the picker on this island.
        #expect(titles.last == "Office…")
        for row in sub.items.dropFirst() {
            #expect(row.action == #selector(IslandController.gameChosen(_:)))
            #expect(row.target === island)
        }
    }
}

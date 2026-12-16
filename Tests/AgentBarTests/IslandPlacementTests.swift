import AppKit
import Testing
@testable import AgentBar

/// Where the island sits: the preference, and the words that send somebody there.
/// Runs in the test bundle's own defaults domain and puts the key back, the way
/// `IslandScreenTests` does.
@MainActor
@Suite(.serialized) struct IslandPlacementTests {
    private static let key = "islandPlacement"

    private func withCleanDefaults(_ body: () throws -> Void) rethrows {
        let saved = UserDefaults.standard.string(forKey: Self.key)
        let hook = IslandPlacement.onChange
        UserDefaults.standard.removeObject(forKey: Self.key)
        IslandPlacement.onChange = nil
        defer {
            IslandPlacement.onChange = hook
            if let saved { UserDefaults.standard.set(saved, forKey: Self.key) }
            else { UserDefaults.standard.removeObject(forKey: Self.key) }
        }
        try body()
    }

    @Test func anInstallThatNeverChoseStaysAtTheTop() {
        withCleanDefaults {
            #expect(IslandPlacement.current == .top)
            #expect(!IslandPlacement.current.isEdge)
        }
    }

    @Test func everyPlacementRoundTrips() {
        withCleanDefaults {
            for placement in [IslandPlacement.right, .left, .top] {
                IslandPlacement.current = placement
                #expect(IslandPlacement.current == placement)
                #expect(UserDefaults.standard.string(forKey: Self.key) == placement.rawValue)
            }
        }
    }

    @Test(arguments: ["", "bottom", "Right"])
    func anUnknownValueReadsAsTop(_ raw: String) {
        withCleanDefaults {
            UserDefaults.standard.set(raw, forKey: Self.key)
            #expect(IslandPlacement.current == .top)
        }
    }

    @Test func onChangeFiresOnlyOnAChange() {
        withCleanDefaults {
            var seen: [IslandPlacement] = []
            IslandPlacement.onChange = { seen.append(.current) }
            IslandPlacement.current = .top          // already there
            #expect(seen.isEmpty)
            IslandPlacement.current = .right
            IslandPlacement.current = .right
            IslandPlacement.current = .left
            #expect(seen == [.right, .left])
        }
    }

    @Test func titlesNameAPlaceThatExists() {
        #expect(IslandPlacement.allCases.map { $0.title(hasNotch: true) }
                == ["Under the notch", "Right edge", "Left edge"])
        #expect(IslandPlacement.allCases.map { $0.title(hasNotch: false) }
                == ["Top of the screen", "Right edge", "Left edge"])
    }

    /// No sentence sends anybody to a notch the display does not have, or up to the
    /// top for an island at the side.
    @Test func wordsMatchThePlacement() {
        for p in IslandPlacement.allCases {
            for notch in [true, false] {
                let lines = [p.caption(hasNotch: notch), p.directions(hasNotch: notch)]
                for line in lines {
                    #expect(line.contains("notch") == (p == .top && notch), "\(line)")
                    #expect(line.contains("\(p.rawValue) edge") == p.isEdge, "\(line)")
                }
            }
            let hint = SettingsWindow.hideIslandCaption(p)
            #expect(hint.contains("top of the screen") == (p == .top))
            #expect(hint.contains("\(p.rawValue) edge") == p.isEdge)
        }
    }

    @Test func tryAnApprovalPointsAtTheRightPlace() {
        func line(_ t: WelcomeWindow.Trial, _ m: Presentation, _ p: IslandPlacement, _ notch: Bool) -> String {
            WelcomeWindow.waitingCaption(t, mode: m, placement: p, hasNotch: notch)
        }
        #expect(line(.real, .island, .top, true)
                == "A real request is waiting at the notch — move the pointer up to it and answer.")
        #expect(line(.demo, .both, .top, false)
                == "A demo request is waiting at the top of the screen — move the pointer up to it.")
        #expect(line(.real, .both, .right, true)
                == "A real request is waiting at the right edge of the screen — move the pointer to it and answer.")
        #expect(line(.demo, .island, .left, false)
                == "A demo request is waiting at the left edge of the screen — move the pointer to it.")
        // No island, so where it would sit does not matter.
        #expect(line(.demo, .menuBar, .left, true)
                == "A demo request is waiting in the menu bar — click AgentBar's icon.")
    }

    /// The tab stays inside its body sideways and grows its fillets above and below,
    /// the left one the mirror of the right.
    @Test func theNubMeetsTheEdgeWithAFilletEitherSide() {
        let body = NSRect(x: 100, y: 50, width: 42, height: 62)
        for onRight in [true, false] {
            let path = PresentationPreview.nubPath(body, onRight: onRight)
            #expect(abs(path.bounds.minX - body.minX) < 0.01 && abs(path.bounds.maxX - body.maxX) < 0.01)
            #expect(abs(path.bounds.height - (body.height + 26)) < 0.01)
            let edge = onRight ? body.maxX - 0.5 : body.minX + 0.5
            let inner = onRight ? body.maxX - 12 : body.minX + 12
            #expect(path.contains(NSPoint(x: edge, y: body.maxY + 6)))
            #expect(!path.contains(NSPoint(x: inner, y: body.maxY + 6)))   // concave
        }
    }

    /// Drawn for every placement, the window saves nothing and fits a 13-inch
    /// display (900 points less a menu bar and a Dock) with room to spare.
    @Test(arguments: IslandPlacement.allCases)
    func theWindowFitsASmallDisplayAndSavesNothing(_ placement: IslandPlacement) throws {
        _ = NSApplication.shared
        try withCleanDefaults {
            let shot = try #require(WelcomeWindow.shared.renderForVerification(
                mode: .both, mark: nil, word: "Thinking",
                wired: ["claude", "codex", "cursor", "gemini", "antigravity", "copilot", "opencode"],
                placement: placement))
            #expect(shot.image.size.height <= 750, "\(shot.image.size.height)")
            #expect(UserDefaults.standard.string(forKey: Self.key) == nil)
        }
    }
}

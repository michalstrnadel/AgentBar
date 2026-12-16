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
                IslandPlacement.chosen = [placement]
                #expect(IslandPlacement.chosen == [placement])
                #expect(UserDefaults.standard.string(forKey: Self.key) == placement.rawValue)
            }
        }
    }

    /// Any of them together, always in one order, and never none.
    @Test func severalAtOnceAndNeverNone() {
        withCleanDefaults {
            IslandPlacement.chosen = [.left, .top]
            #expect(IslandPlacement.chosen == [.top, .left])
            #expect(IslandPlacement.current == .top)
            #expect(IslandPlacement.set(.right, true))
            #expect(IslandPlacement.chosen == [.top, .right, .left])
            #expect(IslandPlacement.set(.top, false) && IslandPlacement.set(.left, false))
            #expect(!IslandPlacement.set(.right, false))
            #expect(IslandPlacement.chosen == [.right])
            UserDefaults.standard.set("bottom,left", forKey: Self.key)
            #expect(IslandPlacement.chosen == [.left])
        }
    }

    @Test func severalPlacesAreNamedTogether() {
        #expect(IslandPlacement.caption([.top, .right], hasNotch: true)
                == "The pill under the notch and a dot on the right edge. The same sessions in each.")
        #expect(IslandPlacement.caption([.right, .left], hasNotch: true).hasPrefix("A dot on each side edge. "))
        #expect(IslandPlacement.peekHint([.top, .left])
                == "Push the pointer to the top of the screen or the middle of the left edge to peek at it.")
    }

    /// Two places are two controllers on one mascot driver: stopping one must not
    /// take the frames from the other.
    @Test func eachPlaceHasItsOwnController() {
        _ = NSApplication.shared
        let mascot = MascotDriver()
        let top = IslandController(mascot: mascot), right = IslandController(mascot: mascot, placement: .right)
        #expect(!top.atEdge && top.panel.contentView === top.content)
        right.setUpEdge(.right)
        #expect(right.atEdge && right.panel.contentView === right.edge?.view && !right.panel.hasShadow)
        right.tearDownEdge()
        #expect(right.panel.contentView === right.content && right.panel.hasShadow)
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
            IslandPlacement.chosen = [.top]          // already there
            #expect(seen.isEmpty)
            IslandPlacement.chosen = [.right]
            IslandPlacement.chosen = [.right]
            IslandPlacement.chosen = [.left]
            #expect(seen == [.right, .left])
        }
    }

    /// One keyboard between them: the island that takes it ends what the other was
    /// doing, and the other's goodbye brings no app forward over it.
    @Test func takingTheKeyboardEndsTheOtherIslandsNote() {
        _ = NSApplication.shared
        let mascot = MascotDriver()
        let a = IslandController(mascot: mascot), b = IslandController(mascot: mascot, placement: .right)
        defer { IslandController.keyOwner = nil }
        a.claimKeys()
        a.composing = "one.json"
        a.keysCameFrom = NSRunningApplication.current
        b.claimKeys()
        #expect(a.composing == nil && a.keysCameFrom == nil)
        #expect(IslandController.keyOwner === b)
        a.releaseKeys()
        #expect(IslandController.keyOwner === b)
        b.releaseKeys()
        #expect(IslandController.keyOwner == nil)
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
            let hint = SettingsWindow.hideIslandCaption([p])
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
    @Test(arguments: IslandPlacement.allCases.map { [$0] } + [IslandPlacement.allCases])
    func theWindowFitsASmallDisplayAndSavesNothing(_ placements: [IslandPlacement]) throws {
        _ = NSApplication.shared
        try withCleanDefaults {
            let shot = try #require(WelcomeWindow.shared.renderForVerification(
                mode: .both, mark: nil, word: "Thinking",
                wired: ["claude", "codex", "cursor", "gemini", "antigravity", "copilot", "opencode"],
                placements: placements))
            #expect(shot.image.size.height <= 750, "\(shot.image.size.height)")
            #expect(UserDefaults.standard.string(forKey: Self.key) == nil)
        }
    }
}

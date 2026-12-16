import Cocoa

/// Where on its display the island sits: under the notch, or halfway down one of
/// the side edges, where a Mac without a notch has as good a place for it as any.
///
/// *Which* display is `IslandScreen`'s question and whether there is an island at
/// all is `Presentation`'s; this is only the spot. The words that name the spot live
/// here too, so every surface that tells somebody where to look says the same thing.
enum IslandPlacement: String, CaseIterable {
    case top, right, left

    /// Where it has always been, and where it stays until the person says otherwise.
    static let fallback = IslandPlacement.top
    private static let key = "islandPlacement"

    /// Fired after `current` changes, so the island can move without a relaunch.
    static var onChange: (() -> Void)?

    static var current: IslandPlacement {
        get { IslandPlacement(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? fallback }
        set {
            guard newValue != current else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            onChange?()
        }
    }

    var isEdge: Bool { self != .top }

    /// Judged from the display the island is on right now: "Under the notch" on a
    /// monitor that has none names a place that isn't there.
    var title: String { title(hasNotch: Self.screenHasNotch) }
    var caption: String { caption(hasNotch: Self.screenHasNotch) }

    static var screenHasNotch: Bool {
        IslandScreen.resolved.map { IslandGeometry.notch(on: $0) != nil } ?? false
    }

    // MARK: - Words

    func title(hasNotch: Bool) -> String {
        switch self {
        case .top:   return hasNotch ? "Under the notch" : "Top of the screen"
        case .right: return "Right edge"
        case .left:  return "Left edge"
        }
    }

    func caption(hasNotch: Bool) -> String {
        switch self {
        case .top:
            return "A small pill " + (hasNotch ? "under the notch" : "at the top of the screen")
                + ". Point at it for the sessions and anything waiting on you."
        case .right, .left:
            return "A small tab on the \(rawValue) edge. Point at it for usage and anything "
                + "waiting on you."
        }
    }

    /// Finishes "A request is waiting …": where it is, and how to get to it.
    func directions(hasNotch: Bool) -> String {
        switch self {
        case .top:
            return (hasNotch ? "at the notch" : "at the top of the screen")
                + " — move the pointer up to it"
        case .right, .left:
            return "at the \(rawValue) edge of the screen — move the pointer to it"
        }
    }

    /// How to call back an island that has stepped out of sight.
    var peekHint: String {
        switch self {
        case .top:
            return "Push the pointer to the top of the screen to peek at it."
        case .right, .left:
            return "Push the pointer to the middle of the \(rawValue) edge to peek at it."
        }
    }
}

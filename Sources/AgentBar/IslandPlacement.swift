import Cocoa

/// Where on its display the island sits: under the notch, halfway down one of the
/// side edges, where a Mac without a notch has as good a place for it as any, or in
/// several of those at once.
///
/// *Which* display is `IslandScreen`'s question and whether there is an island at
/// all is `Presentation`'s; this is only the spot. The words that name the spot live
/// here too, so every surface that tells somebody where to look says the same thing.
enum IslandPlacement: String, CaseIterable {
    case top, right, left

    /// Where it has always been, and where it stays until the person says otherwise.
    static let fallback = IslandPlacement.top
    private static let key = "islandPlacement"

    /// Fired after `chosen` changes, so the island can move without a relaunch.
    static var onChange: (() -> Void)?

    /// Every place it sits, in `allCases` order. Never empty: having no island at all
    /// is `Presentation`'s to say.
    static var chosen: [IslandPlacement] {
        get {
            let raw = (UserDefaults.standard.string(forKey: key) ?? "").split(separator: ",").map(String.init)
            let known = allCases.filter { raw.contains($0.rawValue) }
            return known.isEmpty ? [fallback] : known
        }
        set {
            let wanted = allCases.filter(newValue.contains)
            guard !wanted.isEmpty, wanted != chosen else { return }
            UserDefaults.standard.set(wanted.map(\.rawValue).joined(separator: ","), forKey: key)
            onChange?()
        }
    }

    /// The one the keyboard queue opens in, and the one a sentence sends somebody to.
    static var current: IslandPlacement { chosen[0] }

    /// Ticks or unticks one. The last one stays: false means nothing changed.
    @discardableResult
    static func set(_ place: IslandPlacement, _ on: Bool) -> Bool {
        let before = chosen
        chosen = on ? before + [place] : before.filter { $0 != place }
        return chosen != before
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
            return "A small dot on the \(rawValue) edge, in the color of the agent at work. "
                + "Point at it for usage and anything waiting on you."
        }
    }

    /// One place gets its own line; several get one that says they are the same.
    static func caption(_ places: [IslandPlacement], hasNotch: Bool) -> String {
        guard places.count > 1 else { return (places.first ?? fallback).caption(hasNotch: hasNotch) }
        let top = hasNotch ? "The pill under the notch" : "The pill at the top of the screen"
        let edges = places.filter(\.isEdge)
        let side = edges.count == 2 ? "a dot on each side edge" : "a dot on the \(edges[0].rawValue) edge"
        return (places.contains(.top) ? "\(top) and \(side)" : "A" + side.dropFirst())
            + ". The same sessions in each."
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
    static func peekHint(_ places: [IslandPlacement]) -> String {
        let spots = places.map { $0 == .top ? "the top of the screen" : "the middle of the \($0.rawValue) edge" }
        return "Push the pointer to " + spots.joined(separator: " or ") + " to peek at it."
    }
}

import Cocoa

/// The colour of the character's eyes on the island, and of its body in the menu bar
/// (Settings ▸ General). White is the pill's own ink and the default; Lime is the brand;
/// System accent follows the colour picked in macOS. The "!" and a waiting request's
/// amber are not the character's and keep their own colours.
enum CharacterColor: String, CaseIterable {
    case white, lime, accent

    static let key = "characterColor"

    /// Fired after a change so the surfaces repaint now. Owned by the app delegate.
    static var onChange: (() -> Void)?

    static var chosen: CharacterColor {
        get { read(UserDefaults.standard) }
        set {
            guard newValue != chosen else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            onChange?()
        }
    }

    /// Anything unknown or missing is White.
    static func read(_ defaults: UserDefaults) -> CharacterColor {
        defaults.string(forKey: key).flatMap(CharacterColor.init(rawValue:)) ?? .white
    }

    var title: String {
        switch self {
        case .white: return "White"
        case .lime: return "Lime"
        case .accent: return "System accent"
        }
    }

    /// The colour itself; White is the pill's text colour.
    var ink: NSColor {
        switch self {
        case .white: return NSColor.white.withAlphaComponent(0.92)
        case .lime: return CharacterArt.lime
        case .accent: return NSColor.controlAccentColor
        }
    }

    /// For the image caches: the accent can change under a running app.
    var cacheKey: String {
        guard self == .accent, let c = ink.usingColorSpace(.sRGB) else { return rawValue }
        return String(format: "accent-%.3f-%.3f-%.3f", c.redComponent, c.greenComponent, c.blueComponent)
    }
}

import Foundation

/// What everything that reaches the iPhone asks before it does: is the person away, can a
/// command be read whole on a phone, is an address on a network of their own. Pure.
enum PhoneRules {
    /// How long the person has to have left the machine alone to be away. Two minutes, the
    /// same as `Notifier`'s quiet summary — one idea of "away" in the app, not two.
    static let awayAfter: TimeInterval = Notifier.quietSettle

    static func isAway(idle: TimeInterval, locked: Bool) -> Bool { locked || idle >= awayAfter }

    /// The longest command that is read whole on a phone. A longer one is not one anybody
    /// reads properly there.
    static let commandLimit = 1_200

    /// A command a person can read whole on a phone: short enough to go along
    /// untruncated, and nothing in it that a screen draws as something else —
    /// no control characters but line breaks and tabs, no invisible format
    /// characters (a zero-width space makes two different commands look alike).
    static func readable(_ command: String) -> Bool {
        guard !command.isEmpty, command.count <= commandLimit else { return false }
        return command.unicodeScalars.allSatisfy { s in
            if s == "\n" || s == "\t" { return true }
            if CharacterSet.controlCharacters.contains(s) { return false }
            return s.properties.generalCategory != .format
        }
    }

    static func isPrivateHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".ts.net") || h == "::1" { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 != nil && (0...255).contains($0!) }) else { return false }
        switch (parts[0]!, parts[1]!) {
        case (10, _), (127, _), (192, 168): return true
        case (172, let b) where (16...31).contains(b): return true
        case (100, let b) where (64...127).contains(b): return true   // CGNAT: Tailscale
        default: return false
        }
    }
}

import Foundation

/// What typing at a desk sends, byte for byte.
enum DeskKeys {
    static let limit = PhonePrompts.limit

    static func bytes(_ k: LinkKey, application: Bool) -> [UInt8] {
        let arrow: (Character) -> [UInt8] = { Array("\u{1B}\(application ? "O" : "[")\($0)".utf8) }
        switch k {
        case .enter: return [0x0D]
        case .escape: return [0x1B]
        case .tab: return [0x09]
        case .up: return arrow("A")
        case .down: return arrow("B")
        case .right: return arrow("C")
        case .left: return arrow("D")
        case .interrupt: return [0x03]
        case .backspace: return [0x7F]
        }
    }

    /// Text and nothing but: no control character, so nothing in it can end a paste, press
    /// a key or draw as something else. Nil when it is too long to be one message.
    static func clean(_ raw: String) -> String? {
        let t = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        let kept = String(String.UnicodeScalarView(t.unicodeScalars.filter {
            $0 == "\n" || $0.value == 0x200D
                || (!CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format)
        }))
        return kept.count <= limit ? kept : nil
    }

    /// `paste` when the program said it can tell a paste from typing (mode 2004). One
    /// that cannot gets returns, as from any terminal.
    static func bytes(_ text: String, paste: Bool) -> [UInt8] {
        paste ? Array("\u{1B}[200~\(text)\u{1B}[201~".utf8) : Array(text.replacingOccurrences(of: "\n", with: "\r").utf8)
    }

    /// Letters and digits only, since a composer wraps the text and draws a frame round it.
    private static func bare(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter(CharacterSet.alphanumerics.contains))) }

    /// How often the end of `text`, or a note that something was pasted, is on `screen`:
    /// one more than before means the program took it.
    static func seen(_ text: String, on screen: String) -> Int {
        let all = bare(screen), end = String(bare(text).suffix(16))
        let pasted = screen.lowercased().components(separatedBy: "[pasted").count - 1
        return pasted + (end.isEmpty ? 0 : all.components(separatedBy: end).count - 1)
    }
}

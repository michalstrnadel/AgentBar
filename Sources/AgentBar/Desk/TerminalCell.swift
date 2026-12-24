import Foundation

/// A colour as the program asked for it: the terminal's own (`-1`), one of its 256, or
/// an exact one. Kept as asked, because a desk shown in a terminal on the Mac should
/// wear that terminal's palette, and only the phone needs it worked out.
struct TerminalColor: Equatable {
    var raw: Int32
    static let normal = TerminalColor(raw: -1)
    static func indexed(_ n: Int) -> TerminalColor { TerminalColor(raw: Int32(min(255, max(0, n)))) }
    static func rgb(_ r: Int, _ g: Int, _ b: Int) -> TerminalColor {
        TerminalColor(raw: 0x100_0000 | Int32(r & 255) << 16 | Int32(g & 255) << 8 | Int32(b & 255))
    }

    /// 0xRRGGBB, nil for the default.
    var rgb: Int? {
        switch raw {
        case ..<0: return nil
        case 0..<16: return Self.basic[Int(raw)]
        case 16..<232:
            let n = Int(raw) - 16, step = [0, 95, 135, 175, 215, 255]
            return step[n / 36] << 16 | step[n / 6 % 6] << 8 | step[n % 6]
        case 232..<256:
            let v = 8 + (Int(raw) - 232) * 10
            return v << 16 | v << 8 | v
        default: return Int(raw & 0xFF_FFFF)
        }
    }

    /// The sixteen named colours, readable on the phone's black.
    static let basic = [0x3B3B3B, 0xF05B5B, 0x5FC97A, 0xE0B84C, 0x5B9DF0, 0xC586E0, 0x4FC3D0, 0xD6D6D6,
                        0x7A7A7A, 0xFF7B7B, 0x7EE19A, 0xF5D272, 0x82B8FF, 0xDDA3F5, 0x74DDE8, 0xFFFFFF]
}

struct TerminalPen: Equatable {
    /// The first five are `LinkScreen.Run.s`; the rest never leave the Mac.
    static let bold: UInt8 = 1, dim: UInt8 = 2, italic: UInt8 = 4, underline: UInt8 = 8, inverse: UInt8 = 16,
               hidden: UInt8 = 32, struck: UInt8 = 64
    var fg = TerminalColor.normal
    var bg = TerminalColor.normal
    var style: UInt8 = 0
}

struct TerminalCell: Equatable {
    var text: Character = " "
    /// 2 for a wide character, 0 for the cell its right half covers.
    var width: UInt8 = 1
    var pen = TerminalPen()
    var isBlank: Bool { text == " " && pen.bg == .normal && pen.style & (TerminalPen.inverse | TerminalPen.underline) == 0 }
}

struct TerminalLine: Equatable {
    var cells: [TerminalCell]
    /// It went on into the next line because it was full, not because it ended.
    var wrapped = false

    init(cols: Int, pen: TerminalPen = TerminalPen()) { cells = Array(repeating: .erased(pen), count: cols) }
    init(cells: [TerminalCell], wrapped: Bool) { self.cells = cells; self.wrapped = wrapped }

    /// How many cells have something to show.
    var used: Int { (cells.lastIndex { !$0.isBlank } ?? -1) + 1 }
    var text: String { String(cells.prefix(used).lazy.filter { $0.width > 0 }.map(\.text)) }
}

extension TerminalCell {
    /// What erasing leaves: the ground the program has chosen, and nothing else of it.
    static func erased(_ pen: TerminalPen) -> TerminalCell {
        TerminalCell(pen: TerminalPen(fg: .normal, bg: pen.bg, style: 0))
    }
}

/// How many cells a character takes, the way current terminals and the agents' own
/// layout code (`string-width`, `unicode-width`) count.
enum TerminalWidth {
    static func of(_ u: Unicode.Scalar) -> Int {
        let v = u.value
        if v < 0x300 { return v == 0xAD ? 0 : 1 }
        if (0x2010...0x2027).contains(v) || (0x2030...0x205E).contains(v) || (0x2500...0x259F).contains(v) { return 1 }
        switch u.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        if (0x1160...0x11FF).contains(v) { return 0 }
        if u.properties.isEmojiPresentation { return 2 }
        return wide.contains { $0.contains(v) } ? 2 : 1
    }

    /// East Asian Wide and Fullwidth (Unicode 15), joined where the gaps are unassigned.
    private static let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2329...0x232A, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0xA4CF,
        0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF01...0xFF60,
        0xFFE0...0xFFE6, 0x16FE0...0x18DFF, 0x1AFF0...0x1B2FF, 0x1F200...0x1F265, 0x20000...0x3FFFD,
    ]
}

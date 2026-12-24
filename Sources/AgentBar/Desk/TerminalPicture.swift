import Foundation

/// The emulator's screen as others need it: runs of text for the phone, bytes for a
/// terminal that joins in, and the one line that says what is going on.
extension TerminalEmulator {
    /// Lines above the screen that go to the phone.
    static let above = 200
    /// What a picture may weigh as JSON: well inside a link frame, whatever is drawn.
    static let weight = 400_000

    func screen(desk: String) -> LinkScreen {
        let history = isAlternate ? [] : scrollback.suffix(Self.above)
        var s = LinkScreen(desk: desk, cols: cols, rows: rows, lines: (history + grid.lines).map(Self.runs),
                           above: history.count,
                           cursorRow: cursorVisible ? grid.y : nil, cursorCol: cursorVisible ? grid.x : nil, title: title)
        // Sixty bytes is a run with everything set; text is counted as it is.
        var total = s.lines.reduce(0) { $0 + Self.weigh($1) }
        while total > Self.weight, s.above > 0 {
            total -= Self.weigh(s.lines.removeFirst())
            s.above -= 1
        }
        // A screen of nothing but colour changes: the text stays, the colours go.
        if total > Self.weight { s.lines = s.lines.map { l in l.isEmpty ? [] : [.init(t: l.map(\.t).joined())] } }
        return s
    }

    private static func weigh(_ l: [LinkScreen.Run]) -> Int { l.reduce(2) { $0 + 60 + $1.t.utf8.count } }

    static func runs(_ line: TerminalLine) -> [LinkScreen.Run] {
        var out: [LinkScreen.Run] = [], pen: TerminalPen?
        for cell in line.cells.prefix(line.used) where cell.width > 0 {
            let text = cell.pen.style & TerminalPen.hidden == 0 ? String(cell.text) : String(repeating: " ", count: Int(cell.width))
            if cell.pen == pen { out[out.count - 1].t += text; continue }
            pen = cell.pen
            let style = Int(cell.pen.style & 31)
            out.append(.init(t: text, f: cell.pen.fg.rgb, b: cell.pen.bg.rgb, s: style == 0 ? nil : style))
        }
        return out
    }

    /// The last readable line above where the person types: agents keep a composer and a
    /// line of key hints at the bottom, and neither says what is going on.
    var glimpse: String {
        let texts = grid.lines.map(\.text)
        func ruled(_ s: String) -> Bool { s.filter { "─━═╭╮╰╯┌┐└┘▔▁▀▄".contains($0) }.count >= max(8, cols / 3) }
        func prompt(_ s: String) -> Bool {
            let t = s.drop { " │┃|".contains($0) }
            return ["›", "❯", ">"].contains { t == $0 || t.hasPrefix($0 + " ") }
        }
        var end = texts.count
        let rules = texts.indices.filter { ruled(texts[$0]) }
        if rules.count >= 2, rules[rules.count - 1] >= rows - 12 || texts[(rules[rules.count - 1] + 1)...].filter({ !$0.isEmpty }).count <= 4,
           rules[rules.count - 1] - rules[rules.count - 2] <= 10 {
            end = rules[rules.count - 2]
        } else if let p = texts.lastIndex(where: prompt), texts[(p + 1)...].filter({ !$0.isEmpty }).count <= 4 {
            end = p
        }
        func readable(_ range: Range<Int>) -> String? {
            for y in range.reversed() where !ruled(texts[y]) {
                let t = texts[y].trimmingCharacters(in: CharacterSet(charactersIn: " │┃|╎⎿⏺●•✻✽✶✳✢·*⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏▌▐█"))
                if t.filter(\.isLetter).count >= 2 { return PhoneSnapshot.cut(t, 140) }
            }
            return nil
        }
        return readable(0..<end) ?? readable(0..<texts.count) ?? title
    }

    /// The whole state again, for a terminal of the same size that has seen none of it:
    /// its history, both screens, colours, modes and the cursor.
    func redraw(lines: Int = 1_000) -> Data {
        var s = "\u{1B}[0m\u{1B}[r" + String(repeating: "\r\n", count: rows) + "\u{1B}[H\u{1B}[2J"
        let main = parked ?? grid
        let history = scrollback.suffix(lines), all = history + main.lines
        // With history above it the screen is the last rows printed, blank ones and all;
        // without, it starts at the top and the blank end needs no printing.
        let shown = history.isEmpty ? Array(all.prefix(max(main.y + 1, (all.lastIndex { $0.used > 0 } ?? -1) + 1))) : Array(all)
        for (i, line) in shown.enumerated() {
            let goesOn = line.wrapped && i + 1 < shown.count && shown[i + 1].cells[0] != TerminalCell()
            s += Self.ansi(line, full: goesOn)
            if i + 1 < shown.count, !goesOn { s += "\r\n" }
        }
        if isAlternate {
            s += "\u{1B}[\(main.y + 1);\(main.x + 1)H\u{1B}[?1049h"
            for (y, line) in grid.lines.enumerated() where line.used > 0 { s += "\u{1B}[\(y + 1);1H" + Self.ansi(line) }
        }
        if top != 0 || bottom != rows - 1 { s += "\u{1B}[\(top + 1);\(bottom + 1)r" }
        for m in [1, 1000, 1002, 1003, 1004, 1005, 1006, 1015, 2004, 2031] where modes.contains(m) { s += "\u{1B}[?\(m)h" }
        if keypad { s += "\u{1B}=" }
        if let k = keyboard.last, k > 0 { s += "\u{1B}[>\(k)u" }
        if !title.isEmpty { s += "\u{1B}]2;\(title)\u{07}" }
        s += "\u{1B}[\(grid.y + 1);\(grid.x + 1)H" + Self.sgr(pen) + "\u{1B}[?25\(cursorVisible ? "h" : "l")"
        return Data(s.utf8)
    }

    /// Everything `redraw` or a program may have switched on, off again.
    static let restore = "\u{1B}[?1049l\u{1B}[?1l\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1004l\u{1B}[?1005l\u{1B}[?1006l"
        + "\u{1B}[?1015l\u{1B}[?2004l\u{1B}[?2026l\u{1B}[?2031l\u{1B}[<8u\u{1B}>\u{1B}[r\u{1B}[0m\u{1B}[?25h\u{1B}[999;1H\r\n"

    private static func ansi(_ line: TerminalLine, full: Bool = false) -> String {
        var out = "", pen = TerminalPen()
        for cell in line.cells.prefix(full ? line.cells.count : line.used) where cell.width > 0 {
            if cell.pen != pen { out += sgr(cell.pen); pen = cell.pen }
            out.append(cell.text)
        }
        return pen == TerminalPen() ? out : out + "\u{1B}[0m"
    }

    private static func sgr(_ p: TerminalPen) -> String {
        var n = ["0"]
        for (bit, code) in [(TerminalPen.bold, "1"), (TerminalPen.dim, "2"), (TerminalPen.italic, "3"), (TerminalPen.underline, "4"),
                            (TerminalPen.inverse, "7"), (TerminalPen.hidden, "8"), (TerminalPen.struck, "9")]
        where p.style & bit != 0 { n.append(code) }
        for (c, base) in [(p.fg, 38), (p.bg, 48)] where c != .normal {
            n.append(c.raw < 256 ? "\(base);5;\(c.raw)" : "\(base);2;\(c.raw >> 16 & 255);\(c.raw >> 8 & 255);\(c.raw & 255)")
        }
        return "\u{1B}[" + n.joined(separator: ";") + "m"
    }
}

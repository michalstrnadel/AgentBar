import Foundation

/// The screen a desk's program draws on: an xterm small enough to read, and enough of
/// one for Claude Code, Codex, Gemini, Copilot, vim and a shell. Bytes go in with
/// `feed`; what the program asked about itself comes out of `takeReplies`, because an
/// agent waits for those answers and there may be no terminal there to give them.
///
/// Not thread-safe: `DeskHost` owns one, on its queue. Nothing here touches a file.
final class TerminalEmulator {
    /// One of the two screens: the main one with its history, and the alternate one that
    /// full-screen programs borrow.
    struct Grid {
        var lines: [TerminalLine]
        var x = 0, y = 0
        /// The last column was just written: the next character starts a new line.
        var wrapNext = false
        var saved = Saved()
        init(cols: Int, rows: Int) { lines = (0..<rows).map { _ in TerminalLine(cols: cols) } }
    }
    struct Saved { var x = 0, y = 0, pen = TerminalPen(), origin = false, charsets = [false, false], shift = 0 }

    private(set) var cols: Int
    private(set) var rows: Int
    private(set) var grid: Grid
    /// The main screen while the alternate one is up.
    private(set) var parked: Grid?
    private(set) var scrollback: [TerminalLine] = []
    private(set) var top = 0
    private(set) var bottom: Int
    private(set) var pen = TerminalPen()
    private(set) var title = ""
    /// The private modes that are on, by number.
    private(set) var modes: Set<Int> = [7, 25]
    private(set) var keypad = false
    /// The keyboard protocol the program pushed (`CSI > n u`), newest last.
    private(set) var keyboard: [Int] = []
    /// Up by one whenever something may have changed.
    private(set) var revision = 0
    /// When the program said "wait, I am still drawing" (mode 2026).
    private(set) var syncSince: Date?

    private var parser = TerminalParser()
    private var replies: [UInt8] = []
    private var insert = false
    private var origin = false
    private var tabs: Set<Int> = []
    /// Whether G0 and G1 are the line-drawing set, and which of them is in use.
    private var charsets = [false, false]
    private var shift = 0
    /// Where the last character went, while the next one may still join it.
    private var last: (x: Int, y: Int)?
    private var lastPrinted: Unicode.Scalar?

    /// Lines kept above the screen. Text only ever lives in this process's memory.
    static let history = 2_000
    static let colsRange = 20...400, rowsRange = 5...200

    init(cols: Int, rows: Int) {
        self.cols = min(max(cols, Self.colsRange.lowerBound), Self.colsRange.upperBound)
        self.rows = min(max(rows, Self.rowsRange.lowerBound), Self.rowsRange.upperBound)
        grid = Grid(cols: self.cols, rows: self.rows)
        bottom = self.rows - 1
        resetTabs()
    }

    var isAlternate: Bool { parked != nil }
    var bracketedPaste: Bool { modes.contains(2004) }
    var applicationCursor: Bool { modes.contains(1) }
    var cursorVisible: Bool { modes.contains(25) }

    func feed(_ bytes: UnsafeBufferPointer<UInt8>) {
        revision &+= 1
        parser.feed(bytes, self)
    }
    func feed(_ data: Data) { data.withUnsafeBytes { feed($0.bindMemory(to: UInt8.self)) } }
    func feed(_ s: String) { feed(Data(s.utf8)) }

    /// What the program is owed, once.
    func takeReplies() -> [UInt8] { defer { replies = [] }; return replies }
    private func reply(_ s: String) { if replies.count < 65_536 { replies += Array(s.utf8) } }

    private func resetTabs() { tabs = Set(stride(from: 8, to: Self.colsRange.upperBound, by: 8)) }

    // MARK: - Size

    /// The main screen's text is laid out again, as terminals do; the alternate one is
    /// cropped, since whoever borrowed it redraws it.
    func resize(cols c: Int, rows r: Int) {
        let c = min(max(c, Self.colsRange.lowerBound), Self.colsRange.upperBound)
        let r = min(max(r, Self.rowsRange.lowerBound), Self.rowsRange.upperBound)
        guard c != cols || r != rows else { return }
        revision &+= 1
        last = nil
        if var main = parked {
            grid = Self.crop(grid, cols: c, rows: r)
            reflow(&main, cols: c, rows: r)
            parked = main
        } else {
            reflow(&grid, cols: c, rows: r)
        }
        cols = c; rows = r
        top = 0; bottom = r - 1
    }

    private static func crop(_ g: Grid, cols: Int, rows: Int) -> Grid {
        var out = g
        out.lines = g.lines.suffix(max(rows, g.y + 1)).prefix(rows).map { fit($0, cols) }
        while out.lines.count < rows { out.lines.append(TerminalLine(cols: cols)) }
        out.x = min(g.x, cols - 1); out.y = min(g.y, rows - 1)
        out.wrapNext = false
        out.saved.x = min(g.saved.x, cols - 1); out.saved.y = min(g.saved.y, rows - 1)
        return out
    }

    private static func fit(_ l: TerminalLine, _ cols: Int) -> TerminalLine {
        var cells = Array(l.cells.prefix(cols))
        if cells.count == cols, cells.last?.width == 2 { cells[cols - 1] = TerminalCell() }
        while cells.count < cols { cells.append(TerminalCell()) }
        return TerminalLine(cells: cells, wrapped: false)
    }

    private func reflow(_ g: inout Grid, cols: Int, rows: Int) {
        var all = scrollback + g.lines
        let cursorLine = scrollback.count + g.y
        while all.count > cursorLine + 1, all.last?.used == 0 { all.removeLast() }
        var out: [TerminalLine] = [], at = (x: 0, y: 0), i = 0
        while i < all.count {
            // One line as it was written, however many rows it took.
            var cells: [TerminalCell] = [], cursor: Int?
            while true {
                let l = all[i], more = l.wrapped && i + 1 < all.count
                if i == cursorLine { cursor = cells.count + g.x + (g.wrapNext ? 1 : 0) }
                cells += more ? l.cells : Array(l.cells.prefix(l.used))
                i += 1
                if !more { break }
            }
            let first = out.count
            var row: [TerminalCell] = [], placed = false
            func place(_ index: Int) {
                guard let c = cursor, !placed, c <= index else { return }
                at = (min(row.count, cols - 1), out.count); placed = true
            }
            for (n, cell) in cells.enumerated() where cell.width > 0 {
                if row.count + Int(cell.width) > cols {
                    out.append(Self.fit(TerminalLine(cells: row, wrapped: true), cols))
                    out[out.count - 1].wrapped = true
                    row = []
                }
                place(n)
                row.append(cell)
                if cell.width == 2 { row.append(TerminalCell(text: " ", width: 0, pen: cell.pen)) }
            }
            if let c = cursor, !placed { at = (min(row.count + max(0, c - cells.count), cols - 1), out.count) }
            if !row.isEmpty || out.count == first { out.append(Self.fit(TerminalLine(cells: row, wrapped: false), cols)) }
        }
        let above = max(0, out.count - rows)
        scrollback = Array(out.prefix(above).suffix(Self.history))
        g.lines = Array(out.dropFirst(above))
        while g.lines.count < rows { g.lines.append(TerminalLine(cols: cols)) }
        g.x = at.x; g.y = min(rows - 1, max(0, at.y - above)); g.wrapNext = false
        g.saved.x = min(g.saved.x, cols - 1); g.saved.y = min(g.saved.y, rows - 1)
    }

    // MARK: - Moving and scrolling

    private func move(x: Int, y: Int) {
        let low = origin ? top : 0, high = origin ? bottom : rows - 1
        grid.x = min(max(0, x), cols - 1)
        grid.y = min(max(low, y), high)
        grid.wrapNext = false
    }

    private func lineFeed() {
        if grid.y == bottom { scrollUp(1) } else if grid.y < rows - 1 { grid.y += 1 }
    }

    private func reverseLineFeed() {
        if grid.y == top { scrollDown(1) } else if grid.y > 0 { grid.y -= 1 }
    }

    private func scrollUp(_ n: Int) {
        for _ in 0..<min(n, bottom - top + 1) {
            let gone = grid.lines.remove(at: top)
            grid.lines.insert(TerminalLine(cols: cols, pen: pen), at: bottom)
            // Off the top of the screen is history, also from a region that starts there:
            // that is how Codex and Gemini put finished text above what they redraw.
            if top == 0, !isAlternate { scrollback.append(gone) }
        }
        if scrollback.count > Self.history + 256 { scrollback.removeFirst(scrollback.count - Self.history) }
    }

    private func scrollDown(_ n: Int) {
        for _ in 0..<min(n, bottom - top + 1) {
            grid.lines.remove(at: bottom)
            grid.lines.insert(TerminalLine(cols: cols, pen: pen), at: top)
        }
    }

    // MARK: - Changing cells

    /// A wide character with one half overwritten is not there any more.
    private func unpair(_ x: Int, _ y: Int) {
        guard x >= 0, x < cols else { return }
        if grid.lines[y].cells[x].width == 0, x > 0 {
            grid.lines[y].cells[x - 1] = .erased(grid.lines[y].cells[x - 1].pen)
            grid.lines[y].cells[x] = .erased(grid.lines[y].cells[x].pen)
        } else if grid.lines[y].cells[x].width == 2, x + 1 < cols {
            grid.lines[y].cells[x + 1] = .erased(grid.lines[y].cells[x + 1].pen)
        }
    }

    private func erase(_ y: Int, _ from: Int, _ to: Int) {
        guard from < to else { return }
        unpair(from, y); unpair(to - 1, y)
        for x in from..<to { grid.lines[y].cells[x] = .erased(pen) }
        if to == cols { grid.lines[y].wrapped = false }
    }

    private func eraseLines(_ range: Range<Int>) {
        for y in range { grid.lines[y] = TerminalLine(cols: cols, pen: pen) }
    }

    private func insertCells(_ n: Int) {
        let y = grid.y, x = grid.x, n = min(n, cols - x)
        unpair(x, y)
        grid.lines[y].cells.removeLast(n)
        grid.lines[y].cells.insert(contentsOf: Array(repeating: .erased(pen), count: n), at: x)
        mendEnd(y)
    }

    private func deleteCells(_ n: Int) {
        let y = grid.y, x = grid.x, n = min(n, cols - x)
        unpair(x, y); unpair(x + n - 1, y)
        grid.lines[y].cells.removeSubrange(x..<(x + n))
        grid.lines[y].cells += Array(repeating: .erased(pen), count: n)
        grid.lines[y].wrapped = false
    }

    private func mendEnd(_ y: Int) {
        if grid.lines[y].cells[cols - 1].width == 2 { grid.lines[y].cells[cols - 1] = .erased(pen) }
        grid.lines[y].wrapped = false
    }

    // MARK: - Modes

    private func setMode(_ n: Int, _ on: Bool) {
        switch n {
        case 6: origin = on; move(x: 0, y: on ? top : 0)
        case 47, 1047: alternate(on, clear: n == 1047)
        case 1048: if on { save() } else { restore() }
        case 1049:
            if on { save(); alternate(true, clear: true) } else { alternate(false, clear: false); restore() }
        case 2026: syncSince = on ? syncSince ?? Date() : nil
        default: break
        }
        if on { if modes.count < 64 { modes.insert(n) } } else { modes.remove(n) }
    }

    private func alternate(_ on: Bool, clear: Bool) {
        if on, parked == nil {
            parked = grid
            let at = (grid.x, grid.y)
            grid = Grid(cols: cols, rows: rows)
            (grid.x, grid.y) = at
        } else if on, clear {
            eraseLines(0..<rows)
        } else if !on, let main = parked {
            grid = main
            parked = nil
        }
        top = 0; bottom = rows - 1
    }

    private func save() {
        grid.saved = Saved(x: grid.x, y: grid.y, pen: pen, origin: origin, charsets: charsets, shift: shift)
    }

    private func restore() {
        let s = grid.saved
        pen = s.pen; origin = s.origin; charsets = s.charsets; shift = s.shift
        move(x: s.x, y: s.y)
    }

    private func reset() {
        parked = nil
        grid = Grid(cols: cols, rows: rows)
        scrollback = []
        softReset()
        modes = [7, 25]
        title = ""
        resetTabs()
    }

    private func softReset() {
        pen = TerminalPen(); insert = false; origin = false; charsets = [false, false]; shift = 0
        top = 0; bottom = rows - 1; keypad = false; keyboard = []; syncSince = nil
        modes.formUnion([7, 25]); modes.subtract([1, 6, 2026])
        grid.saved = Saved()
    }
}

// MARK: - What the program says

extension TerminalEmulator: TerminalSink {
    func print(_ raw: Unicode.Scalar) {
        var u = raw
        if charsets[shift], let drawn = Self.lineDrawing[u] { u = drawn }
        let w = TerminalWidth.of(u)
        if joins(u, w) { return }
        guard w > 0, w <= cols else { return }
        if modes.contains(7), grid.wrapNext || grid.x + w > cols {
            grid.lines[grid.y].wrapped = true
            grid.x = 0
            grid.wrapNext = false
            lineFeed()
        }
        if grid.x + w > cols { grid.x = cols - w }
        if insert { insertCells(w) }
        let x = grid.x, y = grid.y
        unpair(x, y)
        if w == 2 { unpair(x + 1, y) }
        grid.lines[y].cells[x] = TerminalCell(text: Character(u), width: UInt8(w), pen: pen)
        if w == 2 { grid.lines[y].cells[x + 1] = TerminalCell(text: " ", width: 0, pen: pen) }
        last = (x, y)
        lastPrinted = u
        if x + w >= cols { grid.x = cols - 1; grid.wrapNext = true } else { grid.x = x + w }
    }

    /// A mark, a joiner, a skin tone or the second half of a flag is part of the
    /// character before it. Other invisible format characters are dropped: on the phone
    /// nothing may draw as something it is not.
    private func joins(_ u: Unicode.Scalar, _ w: Int) -> Bool {
        let mark = w == 0
        guard let at = last, at.y < rows, at.x < cols else { return mark }
        let cell = grid.lines[at.y].cells[at.x]
        let scalars = cell.text.unicodeScalars
        let v = u.value
        let joined = scalars.last?.value == 0x200D && u.properties.isEmoji
        let tone = (0x1F3FB...0x1F3FF).contains(v) && scalars.first?.properties.isEmojiModifierBase == true
        let flag = (0x1F1E6...0x1F1FF).contains(v) && scalars.count == 1 && (0x1F1E6...0x1F1FF).contains(scalars.first!.value)
        guard mark || joined || tone || flag else { return false }
        if mark, u.properties.generalCategory == .format, v != 0x200D { return true }
        guard scalars.count < 12 else { return true }
        var text = String(cell.text)
        text.unicodeScalars.append(u)
        // Kept only when it really is one character: a cell holds exactly one.
        guard text.count == 1, let c = text.first else { return true }
        grid.lines[at.y].cells[at.x].text = c
        // "⚠" with the emoji selector is drawn two cells wide.
        if v == 0xFE0F, cell.width == 1, scalars.first!.value > 0xFF, scalars.first!.properties.isEmoji, at.x + 1 < cols, !grid.wrapNext {
            unpair(at.x + 1, at.y)
            grid.lines[at.y].cells[at.x].width = 2
            grid.lines[at.y].cells[at.x + 1] = TerminalCell(text: " ", width: 0, pen: cell.pen)
            if at.x + 2 >= cols { grid.x = cols - 1; grid.wrapNext = true } else { grid.x = at.x + 2 }
        }
        return true
    }

    private static let lineDrawing: [Unicode.Scalar: Unicode.Scalar] = Dictionary(uniqueKeysWithValues: zip(
        "`abcdefghijklmnopqrstuvwxyz{|}~".unicodeScalars, "◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·".unicodeScalars))

    func control(_ c: UInt8) {
        last = nil
        switch c {
        case 0x08: if grid.x > 0 { grid.x -= 1 }; grid.wrapNext = false
        case 0x09: tab(1)
        case 0x0A, 0x0B, 0x0C: grid.wrapNext = false; lineFeed()
        case 0x0D: grid.x = 0; grid.wrapNext = false
        case 0x0E: shift = 1
        case 0x0F: shift = 0
        default: break
        }
    }

    private func tab(_ n: Int) {
        for _ in 0..<min(n, cols) { grid.x = tabs.filter { $0 > grid.x }.min().map { min($0, cols - 1) } ?? cols - 1 }
        grid.wrapNext = false
    }

    func escape(_ intermediate: UInt8, _ final: UInt8) {
        last = nil
        switch (intermediate, final) {
        case (0, UInt8(ascii: "7")): save()
        case (0, UInt8(ascii: "8")): restore()
        case (0, UInt8(ascii: "D")): grid.wrapNext = false; lineFeed()
        case (0, UInt8(ascii: "E")): grid.x = 0; grid.wrapNext = false; lineFeed()
        case (0, UInt8(ascii: "M")): grid.wrapNext = false; reverseLineFeed()
        case (0, UInt8(ascii: "H")): tabs.insert(grid.x)
        case (0, UInt8(ascii: "c")): reset()
        case (0, UInt8(ascii: "=")): keypad = true
        case (0, UInt8(ascii: ">")): keypad = false
        case (UInt8(ascii: "("), _): charsets[0] = final == UInt8(ascii: "0")
        case (UInt8(ascii: ")"), _): charsets[1] = final == UInt8(ascii: "0")
        case (UInt8(ascii: "#"), UInt8(ascii: "8")):
            for y in 0..<rows { grid.lines[y].cells = Array(repeating: TerminalCell(text: "E"), count: cols) }
        default: break
        }
    }

    func csi(_ c: TerminalCSI) {
        if c.final != UInt8(ascii: "m") { last = nil }
        switch (c.prefix, c.intermediate) {
        case (0, 0): plain(c)
        case (UInt8(ascii: "?"), _): privately(c)
        case (UInt8(ascii: ">"), 0):
            switch c.final {
            case UInt8(ascii: "c"): reply("\u{1B}[>0;10;1c")
            case UInt8(ascii: "q"): reply("\u{1B}P>|AgentBar\u{1B}\\")
            case UInt8(ascii: "u"): if keyboard.count < 16 { keyboard.append(c.mode(0)) }
            default: break
            }
        case (UInt8(ascii: "<"), 0) where c.final == UInt8(ascii: "u"): keyboard.removeLast(min(c.at(0), keyboard.count))
        case (UInt8(ascii: "="), 0) where c.final == UInt8(ascii: "u"):
            if keyboard.isEmpty { keyboard = [c.mode(0)] } else { keyboard[keyboard.count - 1] = c.mode(0) }
        case (0, UInt8(ascii: "!")) where c.final == UInt8(ascii: "p"): softReset()
        default: break
        }
    }

    private func plain(_ c: TerminalCSI) {
        let y0 = origin ? top : 0
        switch c.final {
        case UInt8(ascii: "@"): grid.wrapNext = false; insertCells(c.at(0))
        // Up and down stop at the region's edge when they start inside it.
        case UInt8(ascii: "A"), UInt8(ascii: "F"):
            let floor = grid.y >= top ? top : 0
            grid.y = max(floor, grid.y - c.at(0)); grid.wrapNext = false
            if c.final == UInt8(ascii: "F") { grid.x = 0 }
        case UInt8(ascii: "B"), UInt8(ascii: "e"), UInt8(ascii: "E"):
            let ceiling = grid.y <= bottom ? bottom : rows - 1
            grid.y = min(ceiling, grid.y + c.at(0)); grid.wrapNext = false
            if c.final == UInt8(ascii: "E") { grid.x = 0 }
        case UInt8(ascii: "C"), UInt8(ascii: "a"): grid.x = min(cols - 1, grid.x + c.at(0)); grid.wrapNext = false
        case UInt8(ascii: "D"): grid.x = max(0, grid.x - c.at(0)); grid.wrapNext = false
        case UInt8(ascii: "G"), UInt8(ascii: "`"): grid.x = min(cols, c.at(0)) - 1; grid.wrapNext = false
        case UInt8(ascii: "H"), UInt8(ascii: "f"): move(x: c.at(1) - 1, y: y0 + c.at(0) - 1)
        case UInt8(ascii: "d"): move(x: grid.x, y: y0 + c.at(0) - 1)
        case UInt8(ascii: "I"): tab(c.at(0))
        case UInt8(ascii: "Z"):
            for _ in 0..<min(c.at(0), cols) { grid.x = tabs.filter { $0 < grid.x }.max() ?? 0 }
            grid.wrapNext = false
        case UInt8(ascii: "J"):
            switch c.mode(0) {
            case 0: erase(grid.y, grid.x, cols); eraseLines(grid.y + 1..<rows)
            case 1: eraseLines(0..<grid.y); erase(grid.y, 0, grid.x + 1)
            case 2: eraseLines(0..<rows)
            case 3: scrollback = []
            default: break
            }
            grid.wrapNext = false
        case UInt8(ascii: "K"):
            switch c.mode(0) {
            case 0: erase(grid.y, grid.x, cols)
            case 1: erase(grid.y, 0, grid.x + 1)
            case 2: erase(grid.y, 0, cols)
            default: break
            }
            grid.wrapNext = false
        case UInt8(ascii: "L"), UInt8(ascii: "M"):
            guard (top...bottom).contains(grid.y) else { return }
            for _ in 0..<min(c.at(0), bottom - grid.y + 1) {
                let inserting = c.final == UInt8(ascii: "L")
                grid.lines.remove(at: inserting ? bottom : grid.y)
                grid.lines.insert(TerminalLine(cols: cols, pen: pen), at: inserting ? grid.y : bottom)
            }
            grid.x = 0; grid.wrapNext = false
        case UInt8(ascii: "P"): grid.wrapNext = false; deleteCells(c.at(0))
        case UInt8(ascii: "S"): scrollUp(c.at(0))
        case UInt8(ascii: "T"): if c.params.count < 2 { scrollDown(c.at(0)) }
        case UInt8(ascii: "X"): erase(grid.y, grid.x, min(cols, grid.x + c.at(0))); grid.wrapNext = false
        case UInt8(ascii: "b"):
            if let u = lastPrinted { for _ in 0..<min(c.at(0), cols * rows) { print(u) } }
        case UInt8(ascii: "c"): if c.mode(0) == 0 { reply("\u{1B}[?62;22c") }
        case UInt8(ascii: "g"): if c.mode(0) == 3 { tabs = [] } else { tabs.remove(grid.x) }
        case UInt8(ascii: "h"), UInt8(ascii: "l"): if c.params.contains(4) { insert = c.final == UInt8(ascii: "h") }
        case UInt8(ascii: "m"): colour(c)
        case UInt8(ascii: "n"):
            if c.mode(0) == 5 { reply("\u{1B}[0n") }
            if c.mode(0) == 6 { reply("\u{1B}[\(grid.y - y0 + 1);\(grid.x + 1)R") }
        case UInt8(ascii: "r"):
            let t = c.at(0) - 1, b = min(rows, c.at(1, rows)) - 1
            guard t < b else { return }
            top = t; bottom = b
            move(x: 0, y: origin ? top : 0)
        case UInt8(ascii: "s"): save()
        case UInt8(ascii: "u"): restore()
        case UInt8(ascii: "t"): if c.mode(0) == 18 { reply("\u{1B}[8;\(rows);\(cols)t") }
        default: break
        }
    }

    private func privately(_ c: TerminalCSI) {
        switch (c.intermediate, c.final) {
        case (0, UInt8(ascii: "h")): c.params.forEach { setMode($0, true) }
        case (0, UInt8(ascii: "l")): c.params.forEach { setMode($0, false) }
        case (0, UInt8(ascii: "J")), (0, UInt8(ascii: "K")): plain(c)
        case (0, UInt8(ascii: "n")):
            if c.mode(0) == 6 { reply("\u{1B}[?\(grid.y + 1);\(grid.x + 1)R") }
            if c.mode(0) == 996 { reply("\u{1B}[?997;1n") }
        // Is this mode on: 1 yes, 2 no, 0 never heard of it.
        case (UInt8(ascii: "$"), UInt8(ascii: "p")):
            let known: Set<Int> = [1, 6, 7, 25, 47, 1000, 1002, 1003, 1004, 1006, 1047, 1049, 2004, 2026]
            let n = c.mode(0)
            reply("\u{1B}[?\(n);\(!known.contains(n) ? 0 : modes.contains(n) ? 1 : 2)$y")
        // Asked which keyboard protocol is on (`CSI ? u`): no answer says none is, and
        // the program's own next question (what are you) is what it waits for.
        default: break
        }
    }

    private func colour(_ c: TerminalCSI) {
        guard !c.params.isEmpty else { pen = TerminalPen(); return }
        var i = 0
        while i < c.params.count {
            let n = max(0, c.params[i])
            // The details of this one, written with colons.
            var j = i + 1
            while j < c.params.count, c.sub[j] { j += 1 }
            let detail = c.params[(i + 1)..<j].map { $0 }
            var next = j
            switch n {
            case 0: pen = TerminalPen()
            case 1: pen.style |= TerminalPen.bold
            case 2: pen.style |= TerminalPen.dim
            case 3: pen.style |= TerminalPen.italic
            case 4: if detail.first == 0 { pen.style &= ~TerminalPen.underline } else { pen.style |= TerminalPen.underline }
            case 7: pen.style |= TerminalPen.inverse
            case 8: pen.style |= TerminalPen.hidden
            case 9: pen.style |= TerminalPen.struck
            case 21: pen.style |= TerminalPen.underline
            case 22: pen.style &= ~(TerminalPen.bold | TerminalPen.dim)
            case 23: pen.style &= ~TerminalPen.italic
            case 24: pen.style &= ~TerminalPen.underline
            case 27: pen.style &= ~TerminalPen.inverse
            case 28: pen.style &= ~TerminalPen.hidden
            case 29: pen.style &= ~TerminalPen.struck
            case 30...37: pen.fg = .indexed(n - 30)
            case 39: pen.fg = .normal
            case 40...47: pen.bg = .indexed(n - 40)
            case 49: pen.bg = .normal
            case 90...97: pen.fg = .indexed(n - 82)
            case 100...107: pen.bg = .indexed(n - 92)
            case 38, 48, 58:
                var picked: TerminalColor?
                if !detail.isEmpty {
                    if detail.first == 5, detail.count >= 2 { picked = .indexed(max(0, detail[1])) }
                    // `38:2:r:g:b`, or with the colour space the standard puts first.
                    if detail.first == 2, detail.count >= 4 {
                        let rgb = detail.count >= 5 ? detail[2...4] : detail[1...3]
                        let v = rgb.map { min(255, max(0, $0)) }
                        picked = .rgb(v[0], v[1], v[2])
                    }
                } else if j < c.params.count, c.params[j] == 5 {
                    picked = .indexed(j + 1 < c.params.count ? max(0, c.params[j + 1]) : 0)
                    next = j + 2
                } else if j < c.params.count, c.params[j] == 2 {
                    let v = (1...3).map { j + $0 < c.params.count ? min(255, max(0, c.params[j + $0])) : 0 }
                    picked = .rgb(v[0], v[1], v[2])
                    next = j + 4
                }
                if let picked { if n == 38 { pen.fg = picked } else if n == 48 { pen.bg = picked } }
            default: break
            }
            i = next
        }
    }

    func osc(_ text: String) {
        last = nil
        let parts = text.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let code = parts.first.flatMap(Int.init) else { return }
        let rest = parts.count > 1 ? parts[1] : ""
        switch code {
        case 0, 2: title = String(PhoneSnapshot.plain(rest).prefix(120))
        // The ink and the ground here, for programs that pick their colours by them.
        case 10 where rest == "?": reply("\u{1B}]10;rgb:e6e6/e6e6/e6e6\u{1B}\\")
        case 11 where rest == "?": reply("\u{1B}]11;rgb:0000/0000/0000\u{1B}\\")
        case 4:
            let q = rest.split(separator: ";")
            if q.count == 2, q[1] == "?", let n = Int(q[0]), (0...255).contains(n), let v = TerminalColor.indexed(n).rgb {
                let hex = [v >> 16 & 255, v >> 8 & 255, v & 255].map { String(format: "%02x%02x", $0, $0) }.joined(separator: "/")
                reply("\u{1B}]4;\(n);rgb:\(hex)\u{1B}\\")
            }
        default: break
        }
    }

    func dcs(_ text: String) {
        // "What is this setting" and "what is this termcap entry": not known here, said so.
        if text.hasPrefix("$q") { reply("\u{1B}P0$r\u{1B}\\") }
        if text.hasPrefix("+q") { reply("\u{1B}P0+r\u{1B}\\") }
    }
}

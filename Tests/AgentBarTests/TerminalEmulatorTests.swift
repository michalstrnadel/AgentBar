import Foundation
import Testing
@testable import AgentBar

/// The desk's terminal, against what real programs send and against the odd corners
/// agents depend on. The recordings in `Tests/Fixtures/terminal` were made at 60 × 40;
/// what each should look like was worked out by another emulator (pyte), not by this one.
struct TerminalEmulatorTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/terminal")

    private func term(_ s: String = "", cols: Int = 20, rows: Int = 5) -> TerminalEmulator {
        let t = TerminalEmulator(cols: cols, rows: rows)
        t.feed(s)
        return t
    }
    private func text(_ t: TerminalEmulator) -> [String] { t.grid.lines.map(\.text) }

    @Test(arguments: ["vim", "vim-split", "less", "top", "claude-help", "color"])
    func recordings(_ name: String) throws {
        let bytes = try Data(contentsOf: Self.fixtures.appendingPathComponent(name + ".bin"))
        var expected = try String(contentsOf: Self.fixtures.appendingPathComponent(name + ".txt"), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        _ = expected.popLast()
        let cursor = expected.removeLast()
        let whole = term(cols: 60, rows: 40)
        whole.feed(bytes)
        // A status bar's ground reaches further than its words; only the words are compared.
        #expect(text(whole).map { $0.replacingOccurrences(of: " +$", with: "", options: .regularExpression) } == expected)
        #expect("@\(whole.grid.x + (whole.grid.wrapNext ? 1 : 0)),\(whole.grid.y)" == cursor)

        // Cut anywhere, also inside a character or a sequence, it is the same.
        let cut = term(cols: 60, rows: 40)
        var i = 0, step = 1
        while i < bytes.count { cut.feed(bytes[i..<min(bytes.count, i + step)]); i += step; step = step % 7 + 1 }
        #expect(cut.grid.lines == whole.grid.lines)

        // A terminal that joins late sees what this one does.
        let late = term("something that was there before\r\n", cols: 60, rows: 40)
        late.feed(whole.redraw())
        #expect(text(late) == text(whole))
        #expect(late.grid.lines.map(TerminalEmulator.runs) == whole.grid.lines.map(TerminalEmulator.runs))
        #expect((late.grid.x, late.grid.y) == (whole.grid.x, whole.grid.y))
        #expect(late.isAlternate == whole.isAlternate)
        #expect(late.applicationCursor == whole.applicationCursor)
    }

    @Test func colours() {
        let t = term("\u{1B}[1;31mA\u{1B}[0m\u{1B}[38;5;208mB\u{1B}[38;2;1;2;3;4mC\u{1B}[24;48:2::9:8:7mD\u{1B}[48:5:21mE\u{1B}[39;49;2;7mF\u{1B}[4:3mG\u{1B}[4:0mH")
        let runs = TerminalEmulator.runs(t.grid.lines[0])
        #expect(runs.map(\.t) == ["A", "B", "C", "D", "E", "F", "G", "H"])
        #expect(runs[0].s == 1 && runs[0].f == TerminalColor.basic[1])
        #expect(runs[1].f == 0xFF8700 && runs[1].s == nil)
        #expect(runs[2].f == 0x010203 && runs[2].s == 8)
        #expect(runs[3].b == 0x090807 && runs[3].s == nil)
        #expect(runs[4].b == 0x0000FF)
        #expect(runs[5].f == nil && runs[5].b == nil && runs[5].s == 18)
        #expect(runs[6].s == 26 && runs[7].s == 18)
    }

    @Test func hiddenTextIsNotSent() {
        #expect(TerminalEmulator.runs(term("a\u{1B}[8msecret\u{1B}[0mb").grid.lines[0]).map(\.t).joined() == "a      b")
    }

    @Test func wideAndJoined() {
        let t = term("日本👍🏽x", cols: 20)
        #expect(t.grid.x == 7)
        #expect(t.grid.lines[0].cells[4].text == "👍🏽")
        #expect(term("e\u{301}!").grid.lines[0].cells[0].text == "e\u{301}")
        #expect(term("👨‍👩‍👧!").grid.lines[0].text == "👨‍👩‍👧!")
        #expect(term("👨‍👩‍👧!").grid.x == 3)
        #expect(term("🇨🇿🇸🇰").grid.x == 4)
        #expect(term("⚠\u{FE0F}!").grid.x == 3)
        // Half of a wide character written over leaves no other half.
        #expect(term("日本\u{1B}[2Gx").grid.lines[0].text == " x本")
        // One that does not fit goes to the next line whole.
        let w = term(String(repeating: "a", count: 19) + "日")
        #expect(text(w).prefix(2) == [String(repeating: "a", count: 19), "日"])
        // What would turn text around or hide in it is dropped.
        #expect(term("ab\u{202E}cd\u{200B}").grid.lines[0].text == "abcd")
    }

    @Test func wrapWaitsForTheNextCharacter() {
        let t = term(String(repeating: "x", count: 20))
        #expect(t.grid.y == 0)
        t.feed("\r\ny")
        #expect(text(t).prefix(2) == [String(repeating: "x", count: 20), "y"])
        let off = term("\u{1B}[?7l" + String(repeating: "x", count: 25) + "z")
        #expect(off.grid.y == 0 && off.grid.lines[0].text.last == "z")
    }

    @Test func editing() {
        #expect(term("abcdef\u{1B}[3G\u{1B}[2@").grid.lines[0].text == "ab  cdef")
        #expect(term("abcdef\u{1B}[3G\u{1B}[2P").grid.lines[0].text == "abef")
        #expect(term("abcdef\u{1B}[3G\u{1B}[2X").grid.lines[0].text == "ab  ef")
        #expect(term("abcdef\u{1B}[3G\u{1B}[1K").grid.lines[0].text == "   def")
        #expect(term("ab\u{1B}[4hX\u{1B}[1GY\u{1B}[4l").grid.lines[0].text == "YabX")
        #expect(term("a\u{1B}[3b").grid.lines[0].text == "aaaa")
        #expect(text(term("1\r\n2\r\n3\u{1B}[2;1H\u{1B}[L")) == ["1", "", "2", "3", ""])
        #expect(text(term("1\r\n2\r\n3\u{1B}[2;1H\u{1B}[M")) == ["1", "3", "", "", ""])
        #expect(term("a\tb").grid.lines[0].text == "a       b")
        #expect(term("\u{1B}(0lqk\u{1B}(Bq").grid.lines[0].text == "┌─┐q")
    }

    @Test func regionsAndHistory() {
        // As Codex and Gemini do: finished text goes in above what stays at the bottom.
        let t = term("\u{1B}[5;1Hcomposer\u{1B}[1;4r\u{1B}[4;1Hone\r\ntwo\r\nthree\r\nfour\r\nfive\u{1B}[r")
        #expect(text(t) == ["two", "three", "four", "five", "composer"])
        #expect(t.scrollback.map(\.text) == ["", "", "", "one"])
        // A region lower down keeps no history, and neither does the alternate screen.
        #expect(term("\u{1B}[2;4r\u{1B}[4;1Ha\r\nb\r\nc\r\nd\r\ne").scrollback.isEmpty)
        #expect(term("\u{1B}[?1049h1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7").scrollback.isEmpty)
        #expect(term("a\r\nb\u{1B}[H\u{1B}M").grid.lines.map(\.text) == ["", "a", "b", "", ""])
        #expect(term((0..<9_000).map { "\($0)\r\n" }.joined()).scrollback.count <= TerminalEmulator.history + 256)
        #expect(term((0..<50).map { "\($0)\r\n" }.joined() + "\u{1B}[3J").scrollback.isEmpty)
    }

    @Test func alternateScreenComesAndGoes() {
        let t = term("shell\u{1B}[?1049h\u{1B}[Hvim")
        #expect(t.isAlternate && text(t)[0] == "vim")
        #expect(t.screen(desk: "x").above == 0)
        t.feed("\u{1B}[?1049l$")
        #expect(!t.isAlternate && text(t)[0] == "shell$")
    }

    @Test func answers() {
        func said(_ q: String) -> String { String(decoding: term("ab\r\nc" + q).takeReplies(), as: UTF8.self) }
        #expect(said("\u{1B}[6n") == "\u{1B}[2;2R")
        #expect(said("\u{1B}[c") == "\u{1B}[?62;22c")
        #expect(said("\u{1B}[>c") == "\u{1B}[>0;10;1c")
        #expect(said("\u{1B}[5n") == "\u{1B}[0n")
        #expect(said("\u{1B}[?2026$p") == "\u{1B}[?2026;2$y")
        #expect(said("\u{1B}[?9999$p") == "\u{1B}[?9999;0$y")
        #expect(said("\u{1B}]11;?\u{07}") == "\u{1B}]11;rgb:0000/0000/0000\u{1B}\\")
        #expect(said("\u{1B}[18t") == "\u{1B}[8;5;20t")
        #expect(said("\u{1B}P+q544e\u{1B}\\") == "\u{1B}P0+r\u{1B}\\")
        // Which keyboard protocol: silence is "the plain one".
        #expect(said("\u{1B}[?u") == "")
        // Nothing a program prints comes back as typing.
        #expect(said("\u{1B}]2;rm -rf\u{07}\u{1B}[21t") == "")
    }

    @Test func modesAndTitle() {
        let t = term("\u{1B}]0;Claude\u{1B}\\\u{1B}[?2004h\u{1B}[?1h\u{1B}[?25l\u{1B}[?2026h")
        #expect(t.title == "Claude" && t.bracketedPaste && t.applicationCursor && !t.cursorVisible && t.syncSince != nil)
        #expect(t.screen(desk: "x").cursorRow == nil)
        t.feed("\u{1B}[?2026l\u{1B}c")
        #expect(t.syncSince == nil && !t.bracketedPaste && t.cursorVisible && t.title == "")
    }

    @Test func resizeLaysTextOutAgain() {
        let t = term("a long line that takes more than one row\r\n$ ", cols: 20, rows: 5)
        #expect(t.grid.y == 2)
        t.resize(cols: 60, rows: 5)
        #expect(text(t).prefix(2) == ["a long line that takes more than one row", "$"])
        #expect(t.grid.x == 2 && t.grid.y == 1)
        t.resize(cols: 20, rows: 5)
        #expect(text(t)[0] == "a long line that tak" && t.grid.y == 2 && t.grid.x == 2)
        // Shorter: what does not fit is history, and comes back.
        let tall = term((1...30).map(String.init).joined(separator: "\r\n"), cols: 20, rows: 30)
        tall.resize(cols: 20, rows: 10)
        #expect(text(tall).first == "21" && tall.scrollback.count == 20 && tall.grid.y == 9)
        tall.resize(cols: 20, rows: 30)
        #expect(text(tall).first == "1" && tall.scrollback.isEmpty && tall.grid.y == 29)
    }

    @Test func picturesFit() {
        let t = TerminalEmulator(cols: 400, rows: 200)
        var s = ""
        for i in 0..<160_000 { s += "\u{1B}[3\(i % 8);4\((i + 3) % 8)mx" }
        t.feed(s)
        let size = LinkProtocol.encode(MacMessage.screen(t.screen(desk: "abcd2345"))).count
        #expect(size < 1_048_576)
        #expect(t.screen(desk: "x").lines.count >= 200)
        let small = term((0..<500).map { "line \($0)\r\n" }.joined(), cols: 60, rows: 40).screen(desk: "x")
        #expect(small.above == 200 && small.lines.count == 240)
        #expect(small.lines[238].first?.t == "line 499")
    }

    @Test func glimpseSkipsTheComposer() {
        let rule = String(repeating: "─", count: 40)
        let claude = term("⏺ Reading Sources/App.swift\r\n\r\n✻ Brewing… (12s)\r\n\r\n\(rule)\r\n❯ \r\n\(rule)\r\n  ? for shortcuts", cols: 40, rows: 12)
        #expect(claude.glimpse == "Brewing… (12s)")
        let codex = term("• Ran swift test\r\n  └ all green\r\n\r\n› Ask Codex to do anything\r\n\r\n  gpt-5 · 97% left", cols: 40, rows: 12)
        #expect(codex.glimpse == "└ all green")
        #expect(term("hello there").glimpse == "hello there")
        #expect(term("").glimpse == "")
    }

    /// Whatever arrives, nothing traps: a crash here would take a running agent with it.
    @Test func survivesAnything() {
        var g = SystemRandomNumberGenerator()
        let pieces = ["\u{1B}[", "\u{1B}]", "\u{1B}P", "?", ";", ":", "65535", "0", "-", "1", "9999999999", "日", "👍🏽", "\u{200D}", "\u{FE0F}", "\u{301}", "\r", "\n",
                      "\t", "\u{8}", "x", " "] + "@ABCDEFGHJKLMPSTXZ`abcdefghlmnrstu78=><!$p".map(String.init)
            + ["\u{1B}[?1049h", "\u{1B}[?1049l", "\u{1B}[?6h", "\u{1B}M", "\u{1B}D", "\u{1B}7", "\u{1B}8", "\u{1B}[4h", "\u{1B}(0", "\u{1B}#8"]
        var sound = true
        for round in 0..<60 {
            let t = TerminalEmulator(cols: 20 + round, rows: 5 + round % 30)
            for _ in 0..<400 {
                if Int.random(in: 0..<12, using: &g) == 0 {
                    t.feed(Data((0..<8).map { _ in UInt8.random(in: 0...255, using: &g) }))
                } else { t.feed(pieces.randomElement(using: &g)!) }
                if Int.random(in: 0..<60, using: &g) == 0 { t.resize(cols: .random(in: 1...120, using: &g), rows: .random(in: 1...60, using: &g)) }
                sound = sound && t.grid.lines.count == t.rows && t.grid.lines.allSatisfy { $0.cells.count == t.cols }
                    && (0..<t.cols).contains(t.grid.x) && (0..<t.rows).contains(t.grid.y)
            }
            _ = t.screen(desk: "x"); _ = t.redraw(); _ = t.glimpse; _ = t.takeReplies()
        }
        #expect(sound)
    }
}

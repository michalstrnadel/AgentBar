import AppKit

/// A changed file on the Session page, unfolded: a click shows its lines under it, another
/// folds them. Read when it is opened and not before (`snapshot.js diff`), from the same
/// point the page's figures are counted from.
extension SessionPage {
    static let lineHeight: CGFloat = 15
    private static let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let column = ("0" as NSString).size(withAttributes: [.font: mono]).width
    /// Room for the number and the sign.
    private static let gutter: CGFloat = 66

    /// The same file has other lines in "This turn" than in "Whole session".
    func key(_ f: SessionDetail.FileChange) -> String { (wholeSession ? "whole|" : "turn|") + f.path }

    func toggle(_ f: SessionDetail.FileChange) {
        let k = key(f), whole = wholeSession, s = model.subject
        if unfolded.remove(k) != nil { relayout(); return }
        unfolded.insert(k)
        relayout()
        guard fileLines[k] == nil else { return }
        read(s.cwd, s.id, whole, f.path) { [weak self] l in
            self?.fileLines[k] = l
            self?.relayout()
        }
    }

    private func relayout() {
        needsDisplay = true
        (superview?.superview?.superview as? WrapPagePane)?.relayout()
    }

    // MARK: - Laid out

    struct Row: Equatable { var number: String; var sign: Character; var text: String }

    /// The lines cut to the width, since a long one is read and not guessed at; nil is the
    /// gap between two places in the file.
    static func rows(_ l: ChangedLines, columns: Int) -> [Row?] {
        var out: [Row?] = []
        for (i, h) in l.hunks.enumerated() {
            if i > 0 { out.append(nil) }
            var was = h.was, now = h.line
            for raw in h.lines {
                let sign = raw.first ?? " "
                var rest = Substring(raw.dropFirst().replacingOccurrences(of: "\t", with: "    "))
                var number = String(sign == "-" ? was : now), mark = sign
                if sign != "+" { was += 1 }
                if sign != "-" { now += 1 }
                repeat {
                    out.append(Row(number: number, sign: mark, text: String(rest.prefix(columns))))
                    rest = rest.dropFirst(columns)
                    // What goes on below keeps its colour and has no number of its own.
                    number = ""; mark = sign
                } while !rest.isEmpty
            }
        }
        return out
    }

    private func laid(_ k: String, _ l: ChangedLines, _ w: CGFloat) -> [Row?] {
        let columns = max(20, Int((w - Self.gutter) / Self.column))
        if let r = laidOut[k], r.columns == columns { return r.rows }
        let r = Self.rows(l, columns: columns)
        laidOut[k] = (columns, r)
        return r
    }

    /// What an unfolded file adds to the page.
    func linesHeight(_ f: SessionDetail.FileChange, width w: CGFloat) -> CGFloat {
        let k = key(f)
        guard unfolded.contains(k) else { return 0 }
        guard let l = fileLines[k], l.why == nil else { return 26 }
        return laid(k, l, w).reduce(0) { $0 + ($1 == nil ? 9 : Self.lineHeight) } + 14
    }

    func drawLines(_ f: SessionDetail.FileChange, y y0: CGFloat, width w: CGFloat) -> CGFloat {
        let k = key(f), h = linesHeight(f, width: w)
        guard h > 0 else { return y0 }
        guard let l = fileLines[k], l.why == nil else {
            // What the phone is told, for the one who sits at the Mac.
            let why = fileLines[k]?.why
            text(why == PhoneChanges.long ? "Too long to show here." : why == PhoneChanges.gone ? "It has changed since. Open the page again." : why ?? "Reading…",
                 .systemFont(ofSize: 11), WrapStyle.secondary, x: margin + 34, y: y0 + 1, width: w - 34, oneLine: true)
            return y0 + h
        }
        var y = y0 + 2
        for r in laid(k, l, w) {
            guard let r else { WrapStyle.hairline.setFill(); CGRect(x: margin, y: y + 4, width: w, height: 1).fill(); y += 9; continue }
            let line = CGRect(x: margin, y: y, width: w, height: Self.lineHeight)
            // A long file is drawn where it is looked at.
            if needsToDraw(line) {
                let ink = r.sign == "+" ? WrapStyle.added : r.sign == "-" ? WrapStyle.removed : WrapStyle.tertiary
                if r.sign != " " { ink.withAlphaComponent(0.08).setFill(); line.fill() }
                text(r.number, .monospacedDigitSystemFont(ofSize: 10, weight: .regular), WrapStyle.tertiary, x: margin, y: y + 1, width: 40, align: .right, oneLine: true)
                if r.sign != " ", !r.number.isEmpty { text(r.sign == "-" ? "−" : "+", Self.mono, ink, x: margin + 50, y: y, width: 12, oneLine: true) }
                text(r.text, Self.mono, r.sign == " " ? WrapStyle.secondary : WrapStyle.ink, x: margin + Self.gutter, y: y, width: w - Self.gutter + 4, oneLine: true, truncation: .byClipping)
            }
            y += Self.lineHeight
        }
        return y0 + h
    }

    // MARK: - Without a pointer

    override func accessibilityChildren() -> [Any]? {
        fileRows.map { f, rect in
            let e = FileElement(role: .button)
            e.press = { [weak self] in self?.toggle(f) }
            e.setAccessibilityParent(self)
            e.setAccessibilityLabel("\(f.path), " + (f.binary ? "binary" : "\(f.added) lines added, \(f.removed) removed"))
            e.setAccessibilityValue(unfolded.contains(key(f)) ? "Open" : "Folded")
            e.setAccessibilityFrameInParentSpace(NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
            return e
        }
    }

    private final class FileElement: NSAccessibilityElement {
        var press: () -> Void = {}
        convenience init(role: NSAccessibility.Role) { self.init(); setAccessibilityRole(role) }
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }
}

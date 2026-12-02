// Draws `agentbar statusline` under a Claude Code-style prompt into a flat,
// terminal-like PNG for the README. The line itself is the CLI's real output (ANSI
// on stdin); only the prompt above it is drawn here. Run via statusline-shot.sh.
//   swift Scripts/dev/statusline-shot.swift <out.png> < line.ansi
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "statusline.png"
let line = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)?
    .trimmingCharacters(in: .newlines) ?? ""

let scale: CGFloat = 2
let cols = 96
let font = NSFont(name: "SF Mono", size: 13) ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
let lineH: CGFloat = 20
let pad: CGFloat = 22

func rgb(_ r: Int, _ g: Int, _ b: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
}
let bg = rgb(24, 24, 27), fg = rgb(220, 220, 220), dimFG = rgb(120, 120, 128)
let palette: [String: NSColor] = [
    "31": rgb(232, 98, 92), "32": rgb(110, 196, 120), "33": rgb(229, 185, 84),
    "34": rgb(110, 160, 235), "38;5;173": rgb(215, 135, 95),
]

// The subset of SGR the CLI emits: 0, 1, 2, 31–34 and 38;5;173.
func ansi(_ s: String) -> NSAttributedString {
    let result = NSMutableAttributedString()
    var color = fg, isBold = false, isDim = false
    var rest = Substring(s)
    while !rest.isEmpty {
        if rest.hasPrefix("\u{1b}["), let m = rest.firstIndex(of: "m") {
            let codes = String(rest[rest.index(rest.startIndex, offsetBy: 2)..<m])
            var parts = codes.split(separator: ";").map(String.init)
            while !parts.isEmpty {
                let p = parts.removeFirst()
                switch p {
                case "0": color = fg; isBold = false; isDim = false
                case "1": isBold = true
                case "2": isDim = true
                case "38":
                    let key = (["38"] + parts.prefix(2)).joined(separator: ";")
                    parts.removeFirst(min(2, parts.count))
                    color = palette[key] ?? fg
                default: color = palette[p] ?? color
                }
            }
            rest = rest[rest.index(after: m)...]
            continue
        }
        let ch = rest.removeFirst()
        let c = isDim ? color.blended(withFraction: 0.45, of: bg) ?? color : color
        result.append(NSAttributedString(string: String(ch),
            attributes: [.font: isBold ? bold : font, .foregroundColor: c]))
    }
    return result
}

let width = pad * 2 + cell * CGFloat(cols)
let rows: [NSAttributedString] = [
    NSAttributedString(string: "⏺ Done — the parser handles empty input now, and the three new tests pass.",
                       attributes: [.font: font, .foregroundColor: fg]),
    NSAttributedString(string: "", attributes: [.font: font]),
    NSAttributedString(string: String(repeating: "─", count: cols), attributes: [.font: font, .foregroundColor: dimFG]),
    {
        let s = NSMutableAttributedString(string: "> ", attributes: [.font: font, .foregroundColor: fg])
        s.append(NSAttributedString(string: "Try \"write a test for parse()\"", attributes: [.font: font, .foregroundColor: dimFG]))
        return s
    }(),
    NSAttributedString(string: String(repeating: "─", count: cols), attributes: [.font: font, .foregroundColor: dimFG]),
    ansi("  " + line),
]
let height = pad * 2 + lineH * CGFloat(rows.count)

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: width, height: height)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height), xRadius: 10, yRadius: 10).addClip()
bg.setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
for (i, row) in rows.enumerated() {
    row.draw(at: NSPoint(x: pad, y: height - pad - lineH * CGFloat(i + 1) + 4))
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print(out)

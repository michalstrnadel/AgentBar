import Cocoa

/// An agent's sprite, made ready for the edge island: whole pixels, and only its
/// face when the sprite is wider than a ring.
///
/// The sprites are drawn for a menu bar, where width is free. Copilot's carries its
/// working dots to the right even at rest, and Codex's and Antigravity's do while
/// they work. Shrinking that to fit would break the pixels, so the part before the
/// first gap is kept instead. Agents composed side by side lose all but the first,
/// the most urgent one, by the same rule.
///
/// A face drawn at half the size of the others is shown at exactly twice its own,
/// never at a fraction in between.
enum EdgeMark {
    /// The widest mark a ring or the nub has room for.
    static let maxWidth: CGFloat = 34
    /// Up to this, both ways, a face has room to be doubled.
    static let small: CGFloat = 13

    struct Picture {
        let image: CGImage
        let size: CGSize
    }

    private final class Box { let scale: CGFloat; let picture: Picture?
        init(_ scale: CGFloat, _ picture: Picture?) { self.scale = scale; self.picture = picture } }
    /// A loop hands over the same few images again and again, so each is prepared
    /// once. Weak keys: a composed frame nobody holds any more is forgotten.
    private static let made = NSMapTable<NSImage, Box>.weakToStrongObjects()

    static func picture(_ image: NSImage, scale: CGFloat) -> Picture? {
        if let hit = made.object(forKey: image), hit.scale == scale { return hit.picture }
        let out = make(image, scale: scale)
        made.setObject(Box(scale, out), forKey: image)
        return out
    }

    private static func make(_ image: NSImage, scale: CGFloat) -> Picture? {
        guard let rep = raster(image, scale: scale), let whole = rep.cgImage,
              let ink = Ink(rep) else { return nil }
        var columns = 0..<rep.pixelsWide
        if image.size.width > maxWidth { columns = ink.face }
        guard let cut = columns.count == rep.pixelsWide ? whole
                : whole.cropping(to: CGRect(x: columns.lowerBound, y: 0, width: columns.count,
                                            height: rep.pixelsHigh)) else { return nil }
        let size = CGSize(width: CGFloat(columns.count) / scale, height: image.size.height)
        // Judged by what is kept: a small thing beside another is not a small face.
        let kept = columns == ink.face ? ink.face : ink.columns
        let tiny = CGFloat(max(kept.count, ink.rows.count)) <= small * scale
        let zoom = tiny ? 2 : min(1, maxWidth / size.width)
        return Picture(image: cut, size: CGSize(width: size.width * zoom, height: size.height * zoom))
    }

    /// Where a sprite has anything drawn at all, in pixels.
    private struct Ink {
        var columns: Range<Int>
        var rows: Range<Int>
        /// The columns of the first thing in it: ink up to a gap, once that is wide
        /// enough to be a face and not a stray antenna.
        var face: Range<Int>

        init?(_ rep: NSBitmapImageRep) {
            guard let data = rep.bitmapData else { return nil }
            let w = rep.pixelsWide, h = rep.pixelsHigh, row = rep.bytesPerRow
            func inked(_ x: Int, _ y: Int, over faint: UInt8 = 5) -> Bool { data[y * row + x * 4 + 3] > faint }
            let across = (0..<w).map { x in (0..<h).contains { inked(x, $0) } }
            let down = (0..<h).map { y in (0..<w).contains { inked($0, y) } }
            guard let x0 = across.firstIndex(of: true), let x1 = across.lastIndex(of: true),
                  let y0 = down.firstIndex(of: true), let y1 = down.lastIndex(of: true) else { return nil }
            columns = x0..<x1 + 1
            rows = y0..<y1 + 1
            let least = min(x0 + rows.count / 2, x1)
            var end = (least...x1).first { !across[$0] } ?? x1 + 1
            // A sprite made for a 1x display has no clean gap after the face, only a
            // smear, and the dots past it would count as more face. A face is never
            // much wider than tall, so one that is gets cut at the smear.
            if (end - x0) * 4 > rows.count * 5 {
                end = (least..<end).first { x in !(0..<h).contains { inked(x, $0, over: 48) } } ?? end
            }
            face = x0..<end
        }
    }

    /// Drawn in the island's own appearance: a brand that is `labelColor` is white
    /// here, whatever the menu bar looks like. A template is white ink.
    private static func raster(_ image: NSImage, scale: CGFloat) -> NSBitmapImageRep? {
        let image = image.isTemplate ? IconRenderer.tint(image, with: .white) : image
        let w = Int((image.size.width * scale).rounded()), h = Int((image.size.height * scale).rounded())
        guard w > 0, h > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        // Before the context is made: it takes its points-to-pixels from this.
        rep.size = image.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .none
        dark.performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(origin: .zero, size: image.size))
        }
        return rep
    }

    static let dark = NSAppearance(named: .darkAqua) ?? NSAppearance.currentDrawing()

    /// A colour fixed as the island shows it, for layers, which resolve nothing.
    static func ink(_ colour: NSColor) -> CGColor {
        var out = colour.cgColor
        dark.performAsCurrentDrawingAppearance { out = colour.cgColor }
        return out
    }
}

import Cocoa

/// The Collision Radar marker (`Collisions`): a small flat square, filled for a
/// file two sessions edited, an outline for a shared working tree. No glow, no
/// badge — it sits at the front of a row's note and says which of the two it is.
/// Drawing only; the island's note and the menu's each place it their own way.
enum CollisionMarker {
    static let size: CGFloat = 7

    /// Amber for a file collision, the quiet ink for a tree overlap.
    static func islandColor(_ kind: Collisions.Kind) -> NSColor {
        kind == .file ? IconRenderer.legibleOnDark(IconRenderer.amberDot) : IslandInk.quiet
    }

    static func menuColor(_ kind: Collisions.Kind) -> NSColor {
        kind == .file ? IconRenderer.amberDot : .tertiaryLabelColor
    }

    static func draw(_ kind: Collisions.Kind, in r: NSRect, color: NSColor) {
        switch kind {
        case .file:
            color.setFill()
            NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5).fill()
        case .tree:
            color.setStroke()
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 1.5, yRadius: 1.5)
            p.lineWidth = 1.5
            p.stroke()
        }
    }

    /// The marker as a menu item's image, centred in a box `width` wide — the row
    /// marks' width, so the note's text lines up under the row's own.
    static func menuImage(_ kind: Collisions.Kind, width: CGFloat) -> NSImage {
        let h: CGFloat = 13
        return NSImage(size: NSSize(width: width, height: h), flipped: false) { rect in
            let r = NSRect(x: ((rect.width - size) / 2).rounded(), y: ((h - size) / 2).rounded(),
                           width: size, height: size)
            // Resolved at draw time, so the menu's appearance picks the shade.
            draw(kind, in: r, color: menuColor(kind))
            return true
        }
    }
}

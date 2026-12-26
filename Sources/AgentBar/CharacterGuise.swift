import CoreGraphics
import Foundation

/// What the character's eyes turn into, or what comes down over them, for the length of
/// a scene (`CharacterScenes`). Only what it is and where it is: `CharacterArt` draws it
/// for the Mac's small sizes, and the iPhone draws its own, larger ones.
enum CharacterGuise: Hashable {
    /// The plain eyes.
    case none
    /// A prompt: `>` and the cursor after it, on or off.
    case prompt(cursor: Bool)
    /// Two stars of four points, this far from centre to tip.
    case stars(radius: Double)
    /// Sunglasses, `y` units under where they sit: far above is out of view.
    case shades(y: Double)
    /// A sheet with two holes, `y` units under where it hangs, and a mouth for the boo.
    case ghost(y: Double, mouth: Bool)

    static let starRadius = 12.5
    /// Far enough above to be out of every canvas.
    static let away = -84.0

    /// A star with this many points, its sides falling in to `dent` of its size.
    static func star(_ points: Int, _ r: Double, dent: Double) -> CGPath {
        let p = CGMutablePath()
        for n in 0 ..< points * 2 {
            let a = Double(n) * .pi / Double(points) - .pi / 2, l = n % 2 == 0 ? r : r * dent
            let q = CGPoint(x: l * cos(a), y: l * sin(a))
            if n == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        return p
    }
}

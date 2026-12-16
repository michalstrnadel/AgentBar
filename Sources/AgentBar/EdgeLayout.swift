import CoreGraphics

/// Where everything on the edge island rests: the dots, the nub, the rail and
/// its rings, and the card beside a ring. Pure, in depth from the screen edge and
/// y-up height, inside a window that never changes size.
struct EdgeLayout: Equatable {
    static let dotWidth: CGFloat = 15
    static let dotHeight: CGFloat = 22
    static let dotEar: CGFloat = 7
    static let dotCorner: CGFloat = 8
    static let dotSize: CGFloat = 6
    static let dotPitch: CGFloat = 10
    static let maxDots = 3

    static let nubWidth: CGFloat = 42
    static let nubEar: CGFloat = 13
    static let nubCorner: CGFloat = 14
    static let railWidth: CGFloat = 70
    static let ear: CGFloat = 22
    static let corner: CGFloat = 20
    static let cell: CGFloat = 78
    /// How much of a cell lies below the ring's centre, where the caption is.
    static let underRing: CGFloat = 42 / 78
    static let pad: CGFloat = 12
    static let menuSize: CGFloat = 32
    static let menuGap: CGFloat = 16
    /// Kept clear at the window's ends and beyond the widest card, for the shadow.
    static let margin: CGFloat = 20

    var size: CGSize
    var dots = 1
    var rings = 1
    /// The nub has a count under its mascot.
    var counted = false

    var middle: CGFloat { size.height / 2 }

    /// The heights the rail may use: ears inside the window, menu button below.
    var room: ClosedRange<CGFloat> {
        let low = Self.margin + Self.menuSize + Self.menuGap
        return low...max(low + 2 * Self.corner, size.height - Self.margin - Self.ear)
    }

    /// 1, or less when there are more agents than a short display has height for.
    var ringScale: CGFloat {
        let n = CGFloat(max(1, rings))
        return min(1, (room.upperBound - room.lowerBound - 2 * Self.pad + 6) / (n * Self.cell))
    }

    private func span(_ height: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        let h = min(height, room.upperBound - room.lowerBound)
        let low = min(max(middle - h / 2, room.lowerBound), room.upperBound - h)
        return (low + h, low)
    }

    var rail: (top: CGFloat, bottom: CGFloat) {
        span(2 * Self.pad + Self.cell * ringScale * CGFloat(max(1, rings)) - 6)
    }

    var dotStack: (top: CGFloat, bottom: CGFloat) {
        let half = (Self.dotHeight + CGFloat(max(1, dots) - 1) * Self.dotPitch) / 2
        return (middle + half, middle - half)
    }

    var nub: (top: CGFloat, bottom: CGFloat) {
        let half: CGFloat = counted ? 31 : 21
        return (middle + half, middle - half)
    }

    func dotCentre(_ i: Int) -> CGFloat {
        dotStack.top - Self.dotHeight / 2 - CGFloat(i) * Self.dotPitch
    }

    /// The centre of a ring, with its caption below.
    func ringHeight(_ i: Int) -> CGFloat {
        rail.top - Self.pad - (CGFloat(i) * Self.cell + 30) * ringScale
    }

    /// Which ring a height belongs to. The cells touch, so sliding the pointer
    /// along the rail never falls between two of them.
    func ring(at height: CGFloat) -> Int? {
        let cell = Self.cell * ringScale
        let top = ringHeight(0) + cell * (1 - Self.underRing)
        let i = Int(((top - height) / cell).rounded(.down))
        return (0..<rings).contains(i) ? i : nil
    }

    /// A card no larger than the window can hold.
    func fitted(_ card: CGSize) -> CGSize {
        CGSize(width: min(card.width, size.width - Self.railWidth),
               height: min(max(card.height, 2 * Self.corner), room.upperBound - room.lowerBound))
    }

    var dotPose: EdgePose { pose(dotStack, width: Self.dotWidth) }
    var nubPose: EdgePose { pose(nub, width: Self.nubWidth) }
    var railPose: EdgePose { pose(rail, width: Self.railWidth) }

    private func pose(_ span: (top: CGFloat, bottom: CGFloat), width: CGFloat) -> EdgePose {
        EdgePose(top: span.top, bottom: span.bottom, width: width, reach: width,
                 cardTop: span.top, cardBottom: span.bottom)
    }

    /// The rail with a card beside ring `i`, or beside its middle. The rail
    /// stretches to a card taller than itself; a shorter card stays inside it.
    func cardPose(_ card: CGSize, ring i: Int?) -> EdgePose {
        let card = fitted(card)
        var out = railPose
        out.reach = Self.railWidth + card.width
        if card.height >= out.top - out.bottom {
            (out.top, out.bottom) = span(card.height)
            (out.cardTop, out.cardBottom) = (out.top, out.bottom)
            return out
        }
        // Six under the ring's centre: the middle of the ring and its caption.
        let wanted = (i.map(ringHeight) ?? (out.top + out.bottom) / 2 + 6) - 6 + card.height / 2
        var top = min(out.top, max(wanted, out.bottom + card.height))
        // A card that would rest a hair short of the rail's end sits flush with it.
        if out.top - top < Self.corner {
            top = out.top
        } else if top - card.height - out.bottom < Self.corner {
            top = out.bottom + card.height
        }
        out.cardTop = top
        out.cardBottom = top - card.height
        return out
    }
}

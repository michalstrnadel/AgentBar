import CoreGraphics
import Testing
@testable import AgentBar

/// The edge island's outline. Points are probed in the window's y-up coordinates.
struct EdgeShapeTests {
    private let size = CGSize(width: 600, height: 700)

    private func rail(_ side: IslandPlacement = .right, card: EdgeShape.Card? = nil) -> CGPath {
        EdgeShape.path(in: size, side: side, top: 473, bottom: 227, width: 70, card: card,
                       ear: 22, corner: 20)
    }

    private func inside(_ box: CGRect) -> Bool {
        !box.isNull && box.minX >= -0.01 && box.minY >= -0.01
            && box.maxX <= size.width + 0.01 && box.maxY <= size.height + 0.01
    }

    /// Every subpath point of the outline, in order.
    private func elements(_ path: CGPath) -> [(CGPathElementType, [CGPoint])] {
        var out: [(CGPathElementType, [CGPoint])] = []
        path.applyWithBlock { e in
            let n: Int
            switch e.pointee.type {
            case .moveToPoint, .addLineToPoint: n = 1
            case .addQuadCurveToPoint: n = 2
            case .addCurveToPoint: n = 3
            default: n = 0
            }
            out.append((e.pointee.type, (0..<n).map { e.pointee.points[$0] }))
        }
        return out
    }

    /// The sharpest turn anywhere along the outline but at the screen edge.
    private func sharpestTurn(_ path: CGPath) -> CGFloat {
        var here = CGPoint.zero, heading: CGFloat?, worst: CGFloat = 0
        func turn(to new: CGFloat, at p: CGPoint) {
            if let heading, p.x > 0.5, p.x < size.width - 0.5 {
                var d = abs(new - heading).truncatingRemainder(dividingBy: 2 * .pi)
                d = min(d, 2 * .pi - d)
                worst = max(worst, d)
            }
        }
        for (type, pts) in elements(path) {
            switch type {
            case .moveToPoint:
                here = pts[0]
            case .addLineToPoint:
                guard hypot(pts[0].x - here.x, pts[0].y - here.y) > 0.01 else { continue }
                let a = atan2(pts[0].y - here.y, pts[0].x - here.x)
                turn(to: a, at: here)
                heading = a
                here = pts[0]
            case .addCurveToPoint:
                guard hypot(pts[0].x - here.x, pts[0].y - here.y) > 0.001 else { here = pts[2]; continue }
                turn(to: atan2(pts[0].y - here.y, pts[0].x - here.x), at: here)
                heading = atan2(pts[2].y - pts[1].y, pts[2].x - pts[1].x)
                here = pts[2]
            default:
                break
            }
        }
        return worst
    }

    @Test func staysInBoundsAndSmoothOverEveryCardPosition() {
        for side in [IslandPlacement.right, .left] {
            for reach in stride(from: CGFloat(60), through: 640, by: 13) {
                for top in stride(from: CGFloat(200), through: 500, by: 7) {
                    for height in [10, 45, 104, 246, 400] as [CGFloat] {
                        let path = rail(side, card: .init(reach: reach, top: top, bottom: top - height))
                        #expect(inside(path.boundingBoxOfPath))
                        #expect(path.contains(CGPoint(x: side == .left ? 35 : size.width - 35, y: 350)))
                        #expect(sharpestTurn(path) < 0.05, "reach \(reach) top \(top) height \(height)")
                    }
                }
            }
        }
    }

    @Test func oddSizesStayWellFormed() {
        for window in [CGSize(width: 0, height: 0), CGSize(width: 20, height: 10), size] {
            for (top, bottom) in [(0, 0), (900, -50), (30, 25), (5, 8)] as [(CGFloat, CGFloat)] {
                for width in [0, 3, 15, 42, 900] as [CGFloat] {
                    let box = EdgeShape.path(in: window, side: .left, top: top, bottom: bottom, width: width,
                                             card: .init(reach: 800, top: 50, bottom: 20), ear: 22, corner: 20)
                        .boundingBoxOfPath
                    guard !box.isNull else { continue }
                    #expect(box.minX >= -0.01 && box.minY >= -0.01)
                    #expect(box.maxX <= window.width + 0.01 && box.maxY <= window.height + 0.01)
                }
            }
        }
    }

    @Test func leftMirrorsRight() {
        let card = EdgeShape.Card(reach: 302, top: 465, bottom: 361)
        let right = rail(.right, card: card), left = rail(.left, card: card)
        for x in stride(from: CGFloat(0.5), to: size.width, by: 9) {
            for y in stride(from: CGFloat(0.5), to: size.height, by: 9) {
                #expect(right.contains(CGPoint(x: x, y: y)) == left.contains(CGPoint(x: size.width - x, y: y)))
            }
        }
    }

    /// The step the mockup got wrong: a few points between the card's top and the
    /// rail's is one slope, not two tiny corners.
    @Test func aShortStepIsASlope() {
        let flush = rail(card: .init(reach: 302, top: 473, bottom: 369))
        let path = rail(card: .init(reach: 302, top: 465, bottom: 361))
        let wall = size.width - 70
        // It starts well before the rail's side and is halfway down at eight in.
        #expect(path.contains(CGPoint(x: wall + 8, y: 468.5)))
        #expect(!path.contains(CGPoint(x: wall + 8, y: 469.5)))
        #expect(!path.contains(CGPoint(x: wall, y: 467)))
        // And it vanishes rather than jumping once the card is flush.
        let nearly = rail(card: .init(reach: 302, top: 472.9, bottom: 368.9)).boundingBoxOfPath
        #expect(abs(nearly.height - flush.boundingBoxOfPath.height) < 0.01)
        #expect(flush.contains(CGPoint(x: wall, y: 472.5)))
    }

    /// No card position differs visibly from the one a hair away.
    @Test func movesContinuously() {
        func area(_ p: CGPath) -> Int {
            var n = 0
            for x in stride(from: CGFloat(480), to: 600, by: 2) {
                for y in stride(from: CGFloat(330), to: 500, by: 2) where p.contains(CGPoint(x: x, y: y)) { n += 1 }
            }
            return n
        }
        for reach in [75, 85, 100, 109, 111, 150] as [CGFloat] {
            var last: Int?
            for top in stride(from: CGFloat(473), through: 425, by: -0.5) {
                let now = area(rail(card: .init(reach: reach, top: top, bottom: top - 104)))
                if let last { #expect(abs(now - last) < 60, "reach \(reach) top \(top)") }
                last = now
            }
        }
        for top in [470, 460, 445, 434, 432, 400] as [CGFloat] {
            var last: Int?
            for reach in stride(from: CGFloat(70), through: 120, by: 0.5) {
                let now = area(rail(card: .init(reach: reach, top: top, bottom: top - 104)))
                if let last { #expect(abs(now - last) < 60, "top \(top) reach \(reach)") }
                last = now
            }
        }
    }

    @Test func aCardNeverSticksOutPastTheRail() {
        let box = rail(card: .init(reach: 530, top: 690, bottom: 10)).boundingBoxOfPath
        #expect(abs(box.maxY - (473 + 22)) < 0.01)
        #expect(abs(box.minY - (227 - 22)) < 0.01)
    }
}

struct EdgeLayoutTests {
    private let size = CGSize(width: 574, height: 800)

    @Test func everythingRestsAroundTheSameMiddle() {
        for (dots, height) in [(1, 22), (2, 32), (3, 42)] as [(Int, CGFloat)] {
            let layout = EdgeLayout(size: size, dots: dots)
            #expect(layout.dotPose.top - layout.dotPose.bottom == height)
            #expect((layout.dotPose.top + layout.dotPose.bottom) / 2 == 400)
            #expect((layout.nubPose.top + layout.nubPose.bottom) / 2 == 400)
            #expect((layout.dotCentre(0) + layout.dotCentre(dots - 1)) / 2 == 400)
        }
        let dot = EdgeLayout(size: size).dotPose
        #expect(dot.width == 15 && dot.ear == 7 && dot.corner == 8)
    }

    @Test func railStretchesToATallerCardAndStaysInTheWindow() {
        let layout = EdgeLayout(size: size, rings: 3)
        for height in [40, 104, 178, 246, 300, 600, 5000] as [CGFloat] {
            for ring in [0, 1, 2, nil] as [Int?] {
                let p = layout.cardPose(CGSize(width: 460, height: height), ring: ring)
                #expect(p.cardTop <= p.top && p.cardBottom >= p.bottom)
                #expect(p.top + EdgeLayout.ear <= size.height)
                #expect(p.bottom >= EdgeLayout.menuSize + EdgeLayout.menuGap)
                #expect(p.reach <= size.width)
                // Flush, or a full corner away: never a sliver of a step at rest.
                for step in [p.top - p.cardTop, p.cardBottom - p.bottom] {
                    #expect(step == 0 || step >= EdgeLayout.corner || height > 206)
                }
            }
        }
    }

    @Test func manyAgentsShrinkToFitAShortDisplay() {
        let layout = EdgeLayout(size: CGSize(width: 574, height: 500), rings: 9)
        #expect(layout.ringScale < 1)
        #expect(layout.rail.top - layout.rail.bottom <= layout.room.upperBound - layout.room.lowerBound + 0.01)
        #expect((0..<9).allSatisfy { layout.ring(at: layout.ringHeight($0)) == $0 })
        #expect(EdgeLayout(size: size, rings: 3).ringScale == 1)
    }
}

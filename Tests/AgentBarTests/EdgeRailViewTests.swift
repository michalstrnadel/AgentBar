import AppKit
import Testing
@testable import AgentBar

@MainActor
@Suite struct EdgeRailViewTests {
    private let size = NSSize(width: 574, height: 800)

    private func make(_ side: IslandPlacement = .right, reduceMotion: Bool = false) -> EdgeRailView {
        let view = EdgeRailView(side: side)
        view.reduceMotion = { reduceMotion }
        view.frame = NSRect(origin: .zero, size: size)
        view.setRings(["claude", "codex", "copilot"].map {
            EdgeRing(agentID: $0, name: $0.capitalized, usedPercent: 40, caption: "40%", waiting: false)
        })
        return view
    }

    private func image(_ width: CGFloat = 24, _ height: CGFloat = 17) -> NSImage {
        NSImage(size: NSSize(width: width, height: height), flipped: false) { r in
            NSColor.red.setFill(); r.fill(); return true
        }
    }

    private func finish(_ view: EdgeRailView) {
        var n = 0
        while view.moving, n < 600 { view.advance(by: 1.0 / 60); n += 1 }
        #expect(!view.moving)
    }

    private func x(_ side: IslandPlacement, _ depth: CGFloat) -> CGFloat {
        side == .left ? depth : size.width - depth
    }

    @Test func restingRectsHugTheEdge() {
        for side in [IslandPlacement.right, .left] {
            let view = make(side)
            #expect(view.restingDotRect == NSRect(x: x(side, side == .left ? 0 : 15), y: 389, width: 15, height: 22))
            view.setDots([.red, .green, .blue, .white])
            #expect(view.restingDotRect.height == 42)
            view.setDots([])
            #expect(view.restingDotRect.height == 22)
            #expect(view.restingNubRect.width == 42 && view.restingNubRect.midY == 400)
            #expect(view.contains(NSPoint(x: x(side, 0), y: 400)))
            #expect(view.contains(NSPoint(x: x(side, 8), y: 400)))
            #expect(!view.contains(NSPoint(x: x(side, 20), y: 400)))
            #expect(view.hitTest(NSPoint(x: x(side, 8), y: 400)) == nil)
        }
    }

    /// A working agent animates all day. At rest that has to cost nothing.
    @Test func setNubWhileDotsDrawsNothing() {
        let view = make()
        for _ in 0..<5 { view.setNub(mark: image(), count: 3, waiting: false) }
        #expect(view.nubLayer.mark.contents == nil)
        #expect(!view.moving)
        view.setStage(.nub, card: nil, cardSize: .zero, animated: true)
        #expect(view.nubLayer.mark.contents != nil)
        #expect(view.moving)
        #expect(view.restingNubRect.height == 62)
        finish(view)
        #expect(view.nubLayer.opacity == 1)
    }

    @Test func hitTestingFollowsTheOutline() throws {
        for side in [IslandPlacement.right, .left] {
            let view = make(side)
            view.setStage(.rail, card: nil, cardSize: .zero, animated: false)
            let ring = NSPoint(x: x(side, 35), y: 400)
            #expect(view.ring(at: ring) == "codex")
            #expect(view.ring(at: NSPoint(x: x(side, 35), y: 480)) == "claude")
            let button = try #require(view.hitTest(ring) as? EdgeRingButton)
            #expect(button.ring.agentID == "codex")
            #expect(button.acceptsFirstMouse(for: nil))
            let beside = NSPoint(x: x(side, 150), y: 400)
            #expect(view.hitTest(beside) == nil && !view.contains(beside) && view.ring(at: beside) == nil)

            let card = EdgeUsageCard(name: "Codex", model: nil, reading: nil, stateLine: "", pinned: false, onPin: {})
            view.setStage(.card(agentID: "codex"), card: card, cardSize: EdgeUsageCard.size, animated: false)
            let hit = try #require(view.hitTest(beside))
            #expect(hit.isDescendant(of: card))
            #expect(view.ring(at: beside) == nil)
            #expect(view.ring(at: ring) == "codex")
            #expect(view.hitTest(NSPoint(x: x(side, 150), y: 250)) == nil)
        }
    }

    @Test func clicksReachTheCallbacks() throws {
        let view = make()
        view.setStage(.rail, card: nil, cardSize: .zero, animated: false)
        var clicked: String?, menu = false
        view.onRingClick = { clicked = $0 }
        view.onMenu = { _ in menu = true }
        try #require(view.hitTest(NSPoint(x: size.width - 35, y: 400)) as? NSButton).performClick(nil)
        #expect(clicked == "codex")
        let below = EdgeLayout(size: size, rings: 3).rail.bottom - 32
        let button = try #require(view.hitTest(NSPoint(x: size.width - 35, y: below)) as? NSButton)
        button.performClick(nil)
        #expect(menu && button.accessibilityLabel() == "AgentBar menu")
    }

    /// A click aimed at one card must not land on the one sliding in to replace it.
    @Test func aFadingCardTakesNoClicks() {
        let view = make()
        let first = NSButton(frame: NSRect(x: 0, y: 0, width: 232, height: 104)), second = NSButton(frame: first.frame)
        view.setStage(.card(agentID: "claude"), card: first, cardSize: first.frame.size, animated: false)
        let p = NSPoint(x: size.width - 180, y: 470)
        #expect(view.hitTest(p) === first)
        view.setStage(.card(agentID: "codex"), card: second, cardSize: second.frame.size, animated: true)
        #expect(view.hitTest(p) === view)
        view.advance(by: 1.0 / 60)
        #expect(first.superview != nil && second.superview == nil)
        finish(view)
        #expect(first.superview == nil && second.superview != nil)
        #expect(view.hitTest(NSPoint(x: size.width - 180, y: 400)) === second)
        view.setStage(.dot, card: nil, cardSize: .zero, animated: true)
        finish(view)
        #expect(second.superview == nil)
    }

    @Test func aRedrawnCardIsSwappedInPlace() {
        let view = make()
        let a = NSView(), b = NSView()
        view.setStage(.card(agentID: "claude"), card: a, cardSize: NSSize(width: 232, height: 104), animated: false)
        view.setStage(.card(agentID: "claude"), card: b, cardSize: NSSize(width: 232, height: 104), animated: true)
        #expect(a.superview == nil && b.superview != nil && b.alphaValue == 1)
        #expect(!view.moving)
    }

    /// The same agent's card, but asking something else now: the click on its way to
    /// the old one must not press a button of the new one, with motion or without.
    @Test(arguments: [false, true])
    func anotherCardInTheSamePlaceTakesNoClicksAtFirst(_ reduceMotion: Bool) throws {
        let view = make(reduceMotion: reduceMotion)
        func card(_ name: String) -> NSView {
            let v = EdgeUsageCard(name: name, model: nil, reading: nil, stateLine: "", pinned: false, onPin: {})
            v.identifier = NSUserInterfaceItemIdentifier(name)
            return v
        }
        let a = card("a"), again = card("a"), b = card("b")
        let at = NSPoint(x: size.width - 150, y: 400)
        view.setStage(.card(agentID: "codex"), card: a, cardSize: EdgeUsageCard.size, animated: false)
        view.setStage(.card(agentID: "codex"), card: again, cardSize: EdgeUsageCard.size, animated: true)
        #expect(try #require(view.hitTest(at)).isDescendant(of: again))
        view.setStage(.card(agentID: "codex"), card: b, cardSize: EdgeUsageCard.size, animated: true)
        #expect(view.hitTest(at) === view)
        finish(view)
        if reduceMotion { Thread.sleep(forTimeInterval: EdgeRailView.deadTime + 0.05) }
        #expect(try #require(view.hitTest(at)).isDescendant(of: b))
    }

    @Test func reduceMotionArrivesAtOnce() {
        let view = make(reduceMotion: true)
        view.setStage(.rail, card: nil, cardSize: .zero, animated: true)
        #expect(!view.moving)
        #expect(view.ring(at: NSPoint(x: size.width - 35, y: 400)) == "codex")
    }

    @Test func closingNeverDipsUnderTheDots() {
        let view = make()
        view.setStage(.rail, card: nil, cardSize: .zero, animated: false)
        view.setStage(.dot, card: nil, cardSize: .zero, animated: true)
        while view.moving {
            view.advance(by: 1.0 / 60)
            #expect(view.contains(NSPoint(x: size.width - 14.5, y: 400)))
            #expect(view.nubLayer.opacity == 0)
        }
    }

    // MARK: - Words

    @Test func percentages() {
        #expect(EdgeRing.percent(72.6) == "73%")
        #expect(EdgeRing.percent(-3) == "0%")
        #expect(EdgeRing.percent(140) == "100%")
        #expect(EdgeRing.percent(.nan) == "")
        #expect(EdgeRing.colour(used: 79.9, brand: .red) == IconRenderer.legibleOnDark(.red))
        #expect(EdgeRing.colour(used: 80, brand: .red) == .systemOrange)
        #expect(EdgeRing.colour(used: 95, brand: .red) == .systemRed)
    }

    @Test func ringsSayWhatTheyShow() {
        #expect(EdgeRing(agentID: "codex", name: "Codex", usedPercent: 21, caption: "approve?", waiting: true)
            .spoken == "Codex, 21% used, waiting for you")
        #expect(EdgeRing(agentID: "x", name: "Copilot", usedPercent: nil, caption: "idle", waiting: false)
            .spoken == "Copilot, idle")
    }

    @Test func cardFigures() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let live = EdgeUsageCard.figure(UsageWindow(name: "5h", usedPercent: 73, resetsAt: now.addingTimeInterval(60)), now: now)
        #expect(live.left == "27%" && live.window == "5 hours" && live.resets.hasPrefix("resets "))
        let old = EdgeUsageCard.figure(UsageWindow(name: "weekly", usedPercent: 73, resetsAt: now), now: now)
        #expect(old.left == nil && old.window == "Week")
        #expect(EdgeUsageCard.figure(UsageWindow(name: "5h", usedPercent: 10, resetsAt: nil), now: now).resets == "")
        #expect(EdgeUsageCard.windowName("1h") == "1 hour")
        #expect(EdgeUsageCard.windowName("30m") == "30 minutes")
        #expect(EdgeUsageCard.windowName("sprint") == "sprint")
    }

    /// Copilot's dots go, its face stays; Clawd keeps his laptop.
    @Test func marksFitTheRingInWholePixels() throws {
        for agent in Agent.all {
            let sprite = IconRenderer.shared.sprite(for: agent)
            var widths = Set<CGFloat>()
            for frame in [sprite.restingColor] + sprite.colorFrames {
                let p = try #require(EdgeMark.picture(frame, scale: 2))
                #expect(p.size.width <= EdgeMark.maxWidth)
                let zoom = p.size.width * 2 / CGFloat(p.image.width)
                #expect(zoom == 1 || zoom == 2, "\(agent.id)")
                widths.insert(zoom)
            }
            #expect(widths.count == 1, "\(agent.id) changes size between frames")
        }
        let copilot = try #require(EdgeMark.picture(IconRenderer.shared.sprite(for: Agent.byID("copilot")).restingColor, scale: 2))
        #expect(copilot.size.width < 20)
        let typing = try #require(IconRenderer.shared.sprite(for: Agent.byID("claude")).scenes[.type]?.color.first)
        #expect(EdgeMark.picture(typing, scale: 2)?.size.width == typing.size.width)
    }

    /// Sprites are drawn at the main display's scale. On a 1x one the gap between
    /// Copilot's face and its dots is a smear, and some of the dots came along.
    @Test func aSpriteMadeForA1xDisplayIsCutAtTheFaceToo() throws {
        for png in copilotMascotFramePNGs {
            let source = try #require(IconRenderer.decode(png))
            let size = NSSize(width: (source.size.width * 17 / source.size.height).rounded(), height: 17)
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: 17, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            for scale in [1, 2] as [CGFloat] {
                let width = try #require(EdgeMark.picture(image, scale: scale)).size.width
                #expect(width > 15 && width < 20)
            }
        }
    }
}
